import XCTest
@testable import CameraCore

final class CameraCoreTests: XCTestCase {
    private func packet(type: UInt8, payload: [UInt8], padding: Int = 0, seq: UInt8 = 7) -> [UInt8] {
        var h = [UInt8](repeating: 0, count: 136)
        h[0] = 0xFF; h[1] = type; h[3] = seq
        h[4] = 0x01; h[7] = 0x02 // timestamp 0x01000002
        h[8] = 0x24; h[9] = 0x35; h[10] = 0x68; h[11] = 0x79
        h[13] = UInt8(payload.count >> 8); h[14] = UInt8(payload.count & 255); h[15] = UInt8(padding)
        if type == 2 { h[19] = 1; h[21] = 16 }
        return h + payload + [UInt8](repeating: 0, count: padding)
    }

    func testParserHandlesAnyChunkingGarbageAndPadding() {
        let jpeg: [UInt8] = [0xFF, 0xD8] + [UInt8](repeating: 0x55, count: 700) + [0xFF, 0xD9]
        let focus: [UInt8] = [0x0F, 0xA0, 0x0D, 0xAC, 0x17, 0x70, 0x19, 0x64, 1, 4] + [UInt8](repeating: 0, count: 6)
        let bytes = [0xFF, 0x01, 0x33] + packet(type: 1, payload: jpeg, padding: 3)
            + packet(type: 2, payload: focus) + packet(type: 1, payload: jpeg, seq: 8)
        for chunk in [1, 7, 135, 137, bytes.count] {
            let parser = LiveviewParser()
            var images: [LiveviewFrame] = [], boxes: [FocusFrame] = []
            for start in stride(from: 0, to: bytes.count, by: chunk) {
                for p in parser.append(Data(bytes[start..<min(start + chunk, bytes.count)])) {
                    switch p {
                    case .image(let f): images.append(f)
                    case .frameInfo(let f): boxes += f
                    }
                }
            }
            XCTAssertEqual(images.map(\.sequence), [7, 8], "chunk \(chunk)")
            XCTAssertEqual(images.first?.jpeg, Data(jpeg))
            XCTAssertEqual(images.first?.timestampMs, 0x0100_0002)
            XCTAssertEqual(boxes, [FocusFrame(left: 0.4, top: 0.35, right: 0.6, bottom: 0.65, category: 1, status: 4)])
        }
    }

    func testLagMeter() {
        var meter = LagMeter()
        XCTAssertEqual(meter.add(cameraMs: 1000, arrivalMs: 5000), 0)
        XCTAssertEqual(meter.add(cameraMs: 1066, arrivalMs: 5066), 0)
        XCTAssertEqual(meter.add(cameraMs: 1133, arrivalMs: 5633), 500)
        // A camera with a frozen clock must never look like it is lagging.
        XCTAssertEqual(meter.add(cameraMs: 1133, arrivalMs: 9000), 0)
    }

    func testRpcErrors() {
        XCTAssertThrowsError(try SonyClient.parse(Data(#"{"error":[12,"No Such Method"],"id":1}"#.utf8)))
        XCTAssertThrowsError(try SonyClient.parse(Data("<html>".utf8)))
    }

    /// Runs against tools/mock-camera.mjs when MOCK_HOST is set.
    func testFullSessionAgainstSimulatedCamera() async throws {
        guard let host = ProcessInfo.processInfo.environment["MOCK_HOST"] else { throw XCTSkip("MOCK_HOST not set") }
        let client = try await SonyClient.discover(host: host)
        let name = await client.device.name
        XCTAssertEqual(name, "ILCE-7M3 (simulator)")
        let apis = try await client.availableApis()

        try await client.call("setIsoSpeedRate", ["800"])
        try await client.call("startMovieRec")
        var state = CameraState()
        state.apply(event: try await client.call("getEvent", [false]))
        XCTAssertTrue(state.isRecording)
        XCTAssertEqual(state.iso.current, "800")
        XCTAssertEqual(state.batteryPercent, 75)
        XCTAssertEqual(state.recordableMinutes, 87)
        try await client.call("stopMovieRec")

        let url = try await client.startLiveview(apis: apis, size: "M")
        XCTAssertEqual(url.port, 60152)
        #if !canImport(FoundationNetworking) // URLSession.bytes does not exist on Linux
        let parser = LiveviewParser()
        var images = 0
        var chunk = Data()
        let (bytes, _) = try await URLSession.shared.bytes(from: url)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count == 1000 {
                for case .image in parser.append(chunk) { images += 1 }
                chunk.removeAll()
            }
            if images >= 10 { break }
        }
        XCTAssertGreaterThanOrEqual(images, 10)
        #endif
        await client.close()
    }
}
