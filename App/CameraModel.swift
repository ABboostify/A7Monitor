import Foundation
import SwiftUI

@MainActor
final class CameraModel: ObservableObject {
    @Published private(set) var isStreaming = false
    @Published private(set) var status = "Барам камера…"
    @Published private(set) var cameraName = ""
    @Published private(set) var camera = CameraState()
    @Published private(set) var fps = 0
    @Published private(set) var lagMs = 0
    @Published private(set) var focusFrames: [FocusFrame] = []
    @Published private(set) var aspect: CGFloat = 16.0 / 9.0
    @Published var notice: String?

    @AppStorage("host") var host = "192.168.122.1"
    @AppStorage("liveviewSize") var size = "M"

    let renderer = MonitorRenderer()
    let bluetooth = BluetoothRemote()

    private var pipeline: FramePipeline?
    private var client: SonyClient?
    private var runTask: Task<Void, Never>?
    private var stream: LiveStream?
    private var meter = LagMeter()
    private var frameCount = 0
    private var fpsStart = 0.0
    private var laggingSince: Double?
    private var lastResync = 0.0
    private var resyncs = 0

    init() {
        guard let renderer else {
            status = "Metal не е достапен на овој уред."
            return
        }
        pipeline = FramePipeline(device: renderer.device) { [weak renderer] in renderer?.show($0) }
        renderer.onAspect = { [weak self] in self?.aspect = $0 }
    }

    func start() {
        guard runTask == nil, renderer != nil else { return }
        runTask = Task { await run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
        isStreaming = false
    }

    func restart() {
        stop()
        start()
    }

    // MARK: Connection

    private func run() async {
        while !Task.isCancelled {
            do {
                try await connectAndStream()
            } catch {
                if Task.isCancelled { return }
                status = (error as? CameraError)?.errorDescription ?? "Врската е прекината."
            }
            isStreaming = false
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func connectAndStream() async throws {
        let client = try await SonyClient.discover(host: host.trimmingCharacters(in: .whitespaces))
        self.client = client
        defer {
            // After a restart a newer connection may already own these.
            if self.client === client {
                stream = nil
                self.client = nil
                focusFrames = []
                renderer?.show(nil)
            }
            Task { await client.close() }
        }
        cameraName = client.device.name
        status = "Се поврзувам со \(cameraName)…"

        var apis = try await client.availableApis()
        if apis.contains("startRecMode") {
            _ = try? await client.call("startRecMode")
            try await Task.sleep(nanoseconds: 500_000_000)
            apis = try await client.availableApis()
        }
        if apis.contains("setLiveviewFrameInfo") {
            _ = try? await client.call("setLiveviewFrameInfo", [["frameInfo": true]])
        }
        camera = CameraState()
        camera.apis = apis

        let events = Task { await pollEvents(client) }
        defer { events.cancel() }

        resyncs = 0
        while !Task.isCancelled {
            let url = try await client.startLiveview(apis: camera.apis ?? apis, size: size)
            resetMeters()
            let pipeline = self.pipeline
            let stream = LiveStream(onFrame: { frame, arrival in
                pipeline?.submit(frame.jpeg)
                DispatchQueue.main.async { self.measure(frame.timestampMs, arrival) }
            }, onFocus: { frames in
                DispatchQueue.main.async { self.focusFrames = frames }
            })
            self.stream = stream
            if case .closed(let error) = await stream.run(url: url) {
                throw error ?? CameraError.noLiveview
            }
        }
    }

    private func resetMeters() {
        meter = LagMeter()
        frameCount = 0
        fpsStart = 0
        laggingSince = nil
    }

    private func measure(_ cameraMs: UInt32, _ arrival: Double) {
        guard runTask != nil, stream != nil else { return }
        if !isStreaming { isStreaming = true }
        let lag = meter.add(cameraMs: cameraMs, arrivalMs: arrival)

        frameCount += 1
        if fpsStart == 0 {
            fpsStart = arrival
            frameCount = 0
        } else if arrival - fpsStart >= 1000 {
            fps = Int((Double(frameCount) * 1000 / (arrival - fpsStart)).rounded())
            lagMs = Int(lag)
            fpsStart = arrival
            frameCount = 0
        }

        // Old frames are stuck in the network buffers: reconnecting throws them away.
        if arrival - lastResync > 60_000 { resyncs = 0 }
        if lag < 400 {
            laggingSince = nil
        } else if let since = laggingSince {
            if arrival - since > 1000, arrival - lastResync > 10_000, resyncs < 3 {
                lastResync = arrival
                resyncs += 1
                laggingSince = nil
                stream?.resync()
            }
        } else {
            laggingSince = arrival
        }
    }

    private func pollEvents(_ client: SonyClient) async {
        if camera.apis?.contains("getEvent") == true {
            var longPoll = false
            while !Task.isCancelled {
                do {
                    let event = try await client.call("getEvent", [longPoll], timeout: 60)
                    camera.apply(event: event)
                    if !longPoll { await readMissingSettings(client) }
                    longPoll = true
                } catch {
                    longPoll = false
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        } else {
            while !Task.isCancelled {
                await readMissingSettings(client, all: true)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func readMissingSettings(_ client: SonyClient, all: Bool = false) async {
        for (name, path) in Self.settings {
            guard camera.apis?.contains("getAvailable\(name)") == true,
                  all || camera[keyPath: path].choices.isEmpty,
                  let value = await client.setting(name) else { continue }
            camera[keyPath: path] = value
        }
    }

    // MARK: Control

    static let settings: [(String, WritableKeyPath<CameraState, ExposureSetting>)] = [
        ("IsoSpeedRate", \.iso), ("ShutterSpeed", \.shutter), ("FNumber", \.aperture),
    ]

    func has(_ api: String) -> Bool { camera.apis?.contains(api) == true }

    var isRecording: Bool { camera.isRecording || bluetooth.isRecording }

    func set(_ name: String, _ path: WritableKeyPath<CameraState, ExposureSetting>, to value: String) {
        perform {
            try await $0.call("set\(name)", [value])
            self.camera[keyPath: path].current = value
        }
    }

    func toggleRecording() {
        if camera.isRecording, has("stopMovieRec") {
            perform { try await $0.call("stopMovieRec") }
        } else if !isRecording, has("startMovieRec") {
            perform { try await $0.call("startMovieRec") }
        } else if bluetooth.status == .ready {
            bluetooth.toggleRecording()
        } else {
            notice = "Камерата не дозволува REC преку Wi‑Fi. Заврти го тркалцето на Movie или вклучи Bluetooth."
        }
    }

    func takePhoto() {
        if has("actTakePicture") {
            let halfPress = has("actHalfPressShutter")
            perform { client in
                // In AF modes this body can refuse to shoot without a half press first.
                if halfPress {
                    _ = try? await client.call("actHalfPressShutter")
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                do {
                    try await client.call("actTakePicture", timeout: 30)
                } catch {
                    if halfPress { _ = try? await client.call("cancelHalfPressShutter") }
                    throw error
                }
                if halfPress { _ = try? await client.call("cancelHalfPressShutter") }
            }
        } else if bluetooth.status == .ready {
            bluetooth.takePhoto()
        } else {
            notice = "Фотографирањето не е достапно во овој режим."
        }
    }

    /// x and y are 0...1 inside the picture.
    func focus(x: Double, y: Double) {
        perform { try await $0.call("setTouchAFPosition", [x * 100, y * 100]) }
    }

    private func perform(_ action: @escaping (SonyClient) async throws -> Void) {
        guard let client else { return }
        Task {
            do { try await action(client) } catch { notice = error.localizedDescription }
        }
    }
}
