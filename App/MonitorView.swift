import SwiftUI

enum Guide: String, CaseIterable, Identifiable {
    case none = "Без", scope = "2.39:1", vertical = "9:16", square = "1:1", classic = "4:3"
    var id: String { rawValue }
    var ratio: CGFloat? {
        switch self {
        case .none: return nil
        case .scope: return 2.39
        case .vertical: return 9.0 / 16.0
        case .square: return 1
        case .classic: return 4.0 / 3.0
        }
    }
}

struct MonitorView: View {
    @ObservedObject var model: CameraModel
    @ObservedObject var bluetooth: BluetoothRemote

    // Not private: private properties would hide the synthesized initializer from other files.
    @State var assist = ViewAssist()
    @State var showHUD = true
    @State var showSettings = false
    @AppStorage("grid") var grid = true
    @AppStorage("guide") var guide = Guide.none
    @AppStorage("useBluetooth") var useBluetooth = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let renderer = model.renderer {
                MonitorSurface(renderer: renderer).ignoresSafeArea()
            }
            if model.isStreaming {
                overlay.ignoresSafeArea()
                if showHUD { hud }
            } else {
                ConnectView(model: model)
            }
            if model.isRecording {
                Rectangle().strokeBorder(.red, lineWidth: 4).ignoresSafeArea().allowsHitTesting(false)
            }
            if let notice = model.notice { noticeView(notice) }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(model: model, bluetooth: bluetooth, assist: $assist, useBluetooth: $useBluetooth)
        }
        .onChange(of: assist) { model.renderer?.assist = $0 }
        .onChange(of: useBluetooth) { $0 ? bluetooth.start() : bluetooth.stop() }
        .onAppear {
            model.start()
            if useBluetooth { bluetooth.start() }
        }
    }

    private func noticeView(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text).font(.callout).multilineTextAlignment(.center).padding(12)
                .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                .padding(.bottom, 60)
        }
        .allowsHitTesting(false)
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { model.notice = nil }
        }
    }

    // MARK: Picture overlay

    private var overlay: some View {
        GeometryReader { geo in
            let rect = fit(model.aspect, in: CGRect(origin: .zero, size: geo.size))
            ZStack {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2) { assist.punchIn.toggle() }
                    .onTapGesture { tap($0, in: rect) }
                Canvas { context, _ in draw(context, rect) }.allowsHitTesting(false)
            }
        }
    }

    private func fit(_ aspect: CGFloat, in r: CGRect) -> CGRect {
        let width = min(r.width, r.height * aspect), height = width / aspect
        return CGRect(x: r.midX - width / 2, y: r.midY - height / 2, width: width, height: height)
    }

    private func draw(_ context: GraphicsContext, _ rect: CGRect) {
        if grid {
            var path = Path()
            for n in 1...2 {
                let x = rect.minX + rect.width * CGFloat(n) / 3, y = rect.minY + rect.height * CGFloat(n) / 3
                path.move(to: CGPoint(x: x, y: rect.minY)); path.addLine(to: CGPoint(x: x, y: rect.maxY))
                path.move(to: CGPoint(x: rect.minX, y: y)); path.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.35)), lineWidth: 1)
        }
        if let ratio = guide.ratio {
            let inner = fit(ratio, in: rect)
            var mask = Path(rect)
            mask.addRect(inner)
            context.fill(mask, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
            context.stroke(Path(inner), with: .color(.white.opacity(0.7)), lineWidth: 1)
        }
        if !assist.punchIn {
            for f in model.focusFrames {
                let left = assist.mirror ? 1 - f.right : f.left
                let box = CGRect(x: rect.minX + rect.width * left, y: rect.minY + rect.height * f.top,
                                 width: rect.width * (f.right - f.left), height: rect.height * (f.bottom - f.top))
                context.stroke(Path(box), with: .color(.green), lineWidth: 1.5)
            }
        }
    }

    private func tap(_ point: CGPoint, in rect: CGRect) {
        guard showHUD, model.has("setTouchAFPosition"), rect.contains(point) else {
            showHUD.toggle()
            return
        }
        var x = (point.x - rect.minX) / rect.width, y = (point.y - rect.minY) / rect.height
        if assist.mirror { x = 1 - x }
        if assist.punchIn { x = (x - 0.5) / 2 + 0.5; y = (y - 0.5) / 2 + 0.5 }
        model.focus(x: x, y: y)
    }

    // MARK: HUD

    private var hud: some View {
        VStack {
            HStack(spacing: 14) {
                if model.isRecording { Text("● REC").bold().foregroundColor(.red) }
                Text("\(model.fps) fps")
                Text("+\(model.lagMs) ms").foregroundColor(model.lagMs > 200 ? .orange : .white)
                Spacer()
                if let minutes = model.camera.recordableMinutes { Text("SD \(minutes) мин") }
                if let battery = model.camera.batteryPercent {
                    Text("\(battery)%").foregroundColor(battery <= 20 ? .red : .white)
                }
            }
            .font(.system(size: 14, weight: .medium, design: .monospaced))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.45), in: Capsule())

            HStack {
                VStack(spacing: 8) {
                    tool("Peak", $assist.peaking)
                    tool("Zebra", $assist.zebra)
                    tool("False", $assist.falseColor)
                    tool("LUT", $assist.slog3)
                }
                Spacer()
                VStack(spacing: 14) {
                    icon("gearshape.fill") { showSettings = true }
                    Button { model.toggleRecording() } label: {
                        ZStack {
                            Circle().strokeBorder(.white, lineWidth: 3).frame(width: 62, height: 62)
                            RoundedRectangle(cornerRadius: model.isRecording ? 5 : 24).fill(.red)
                                .frame(width: model.isRecording ? 26 : 48, height: model.isRecording ? 26 : 48)
                        }
                    }
                    .accessibilityLabel(model.isRecording ? "Запри снимање" : "Снимај")
                    icon("camera.fill") { model.takePhoto() }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 10) {
                exposure("ISO", "IsoSpeedRate", \.iso)
                exposure("S", "ShutterSpeed", \.shutter)
                exposure("F", "FNumber", \.aperture)
                Spacer()
                tool("Grid", $grid)
                Menu {
                    Picker("Рамка", selection: $guide) {
                        ForEach(Guide.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: { chip(guide == .none ? "Рамка" : guide.rawValue, active: guide != .none) }
                tool("2×", $assist.punchIn)
            }
        }
        .padding(8)
    }

    private func chip(_ text: String, active: Bool = false) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold))
            .foregroundColor(active ? .black : .white)
            .frame(minWidth: 50, minHeight: 38).padding(.horizontal, 4)
            .background(active ? Color.yellow : Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func tool(_ name: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { chip(name, active: on.wrappedValue) }
    }

    private func icon(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 19)).foregroundColor(.white)
                .frame(width: 46, height: 46).background(.black.opacity(0.5), in: Circle())
        }
    }

    @ViewBuilder
    private func exposure(_ label: String, _ name: String,
                          _ path: WritableKeyPath<CameraState, ExposureSetting>) -> some View {
        let setting = model.camera[keyPath: path]
        if !setting.current.isEmpty {
            if setting.choices.isEmpty || !model.has("set\(name)") {
                chip("\(label) \(setting.current)")
            } else {
                Menu {
                    Picker(label, selection: Binding(get: { setting.current },
                                                     set: { model.set(name, path, to: $0) })) {
                        ForEach(setting.choices, id: \.self) { Text($0).tag($0) }
                    }
                } label: { chip("\(label) \(setting.current) ▾") }
            }
        }
    }
}

struct ConnectView: View {
    @ObservedObject var model: CameraModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("A7 Monitor").font(.title.bold())
            Text("1. Камера: MENU → Network → Ctrl w/ Smartphone → On, па Connection")
            Text("2. iPhone: Settings → Wi‑Fi → избери ја мрежата DIRECT‑… од камерата")
            Text("3. Врати се тука. Сликата се појавува сама.")
            HStack(spacing: 10) {
                ProgressView()
                Text(model.status).foregroundColor(.yellow)
            }
            .padding(.top, 6)
            HStack {
                Text("Адреса").foregroundColor(.secondary)
                TextField("192.168.122.1", text: model.$host)
                    .textFieldStyle(.roundedBorder).frame(width: 180)
                    .keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                    .onSubmit { model.restart() }
                Button("Поврзи") { model.restart() }.buttonStyle(.borderedProminent)
            }
        }
        .font(.callout)
        .padding(24)
        .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }
}

struct SettingsView: View {
    @ObservedObject var model: CameraModel
    @ObservedObject var bluetooth: BluetoothRemote
    @Binding var assist: ViewAssist
    @Binding var useBluetooth: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Слика") {
                    if model.has("startLiveviewWithSize") {
                        Picker("Приоритет", selection: model.$size) {
                            Text("Помало доцнење").tag("M")
                            Text("Поостра слика").tag("L")
                        }
                        .onChange(of: model.size) { _ in model.restart() }
                    }
                    Toggle("Огледало", isOn: $assist.mirror)
                    VStack(alignment: .leading) {
                        Text("Zebra од \(Int(assist.zebraLevel))%")
                        Slider(value: $assist.zebraLevel, in: 60...100, step: 5)
                    }
                }
                Section {
                    Toggle("Bluetooth команди", isOn: $useBluetooth)
                    if useBluetooth { Text(bluetoothStatus).foregroundColor(.secondary) }
                } header: { Text("Bluetooth") } footer: {
                    Text("Само REC и окинувач. На камерата: Bluetooth Function → On, Bluetooth Rmt Ctrl → On, потоа Pairing. Исклучи го ако сликата почне да запнува.")
                }
                Section("Што дозволува камерата (\(model.cameraName))") {
                    Text((model.camera.apis ?? []).sorted().joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            .navigationTitle("Поставки")
            .toolbar { Button("Готово") { dismiss() } }
        }
    }

    private var bluetoothStatus: String {
        switch bluetooth.status {
        case .off: return "Исклучен"
        case .searching: return "Барам камера…"
        case .connecting: return "Се поврзувам…"
        case .ready: return "Поврзан"
        case .failed(let reason): return reason
        }
    }
}
