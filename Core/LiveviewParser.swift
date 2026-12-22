import Foundation

struct LiveviewFrame {
    let jpeg: Data
    let sequence: UInt16
    let timestampMs: UInt32
}

/// Focus / face frame. Coordinates are normalised to 0...1.
struct FocusFrame: Equatable {
    let left: Double, top: Double, right: Double, bottom: Double
    let category: UInt8
    let status: UInt8
}

enum LiveviewPacket {
    case image(LiveviewFrame)
    case frameInfo([FocusFrame])
}

/// Incremental parser for Sony's live view stream:
/// 8-byte common header + 128-byte payload header + payload + padding, big-endian.
final class LiveviewParser {
    private static let headerSize = 136
    private static let maxPayload = 4 * 1024 * 1024

    private var buffer: [UInt8] = []
    private var read = 0

    func reset() {
        buffer.removeAll(keepingCapacity: true)
        read = 0
    }

    func append(_ data: Data) -> [LiveviewPacket] {
        buffer.append(contentsOf: data)
        var packets: [LiveviewPacket] = []

        while buffer.count - read >= Self.headerSize {
            guard isHeader(at: read) else {
                read += 1 // out of sync: slide forward to the next valid header
                continue
            }
            let size = Int(buffer[read + 12]) << 16 | Int(buffer[read + 13]) << 8 | Int(buffer[read + 14])
            let padding = Int(buffer[read + 15])
            guard size <= Self.maxPayload else {
                read += 1
                continue
            }
            let total = Self.headerSize + size + padding
            guard buffer.count - read >= total else { break }

            let start = read + Self.headerSize
            switch buffer[read + 1] {
            case 0x01:
                if size > 2, buffer[start] == 0xFF, buffer[start + 1] == 0xD8 {
                    packets.append(.image(LiveviewFrame(
                        jpeg: Data(buffer[start..<(start + size)]),
                        sequence: UInt16(u16(read + 2)),
                        timestampMs: UInt32(u16(read + 4)) << 16 | UInt32(u16(read + 6)))))
                }
            case 0x02:
                packets.append(.frameInfo(focusFrames(header: read, start: start, size: size)))
            default:
                break
            }
            read += total
        }

        if read > 0 {
            buffer.removeSubrange(0..<read)
            read = 0
        }
        return packets
    }

    private func isHeader(at i: Int) -> Bool {
        buffer[i] == 0xFF && buffer[i + 8] == 0x24 && buffer[i + 9] == 0x35
            && buffer[i + 10] == 0x68 && buffer[i + 11] == 0x79
    }

    private func u16(_ i: Int) -> Int { Int(buffer[i]) << 8 | Int(buffer[i + 1]) }

    private func focusFrames(header: Int, start: Int, size: Int) -> [FocusFrame] {
        let count = u16(header + 18)
        let stride = u16(header + 20)
        guard stride >= 11 else { return [] }
        return (0..<count).compactMap { n in
            let i = start + n * stride
            guard i + stride <= start + size else { return nil }
            return FocusFrame(left: Double(u16(i)) / 10000, top: Double(u16(i + 2)) / 10000,
                              right: Double(u16(i + 4)) / 10000, bottom: Double(u16(i + 6)) / 10000,
                              category: buffer[i + 8], status: buffer[i + 9])
        }
    }
}
