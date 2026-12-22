import CoreGraphics
import Foundation
import ImageIO
import Metal

/// Decodes only the newest frame. If a newer one arrives while decoding, the older
/// waiting frame is thrown away, so delay can never build up inside the app.
final class FramePipeline: @unchecked Sendable {
    private let queue = DispatchQueue(label: "decode", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: Data?
    private var busy = false
    private let device: MTLDevice
    private let output: @Sendable (MTLTexture) -> Void

    init(device: MTLDevice, output: @escaping @Sendable (MTLTexture) -> Void) {
        self.device = device
        self.output = output
    }

    func submit(_ jpeg: Data) {
        lock.lock()
        pending = jpeg
        let start = !busy
        busy = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let jpeg = pending else {
                busy = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            autoreleasepool {
                if let texture = decode(jpeg) { output(texture) }
            }
        }
    }

    private func decode(_ jpeg: Data) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        // Draw in the image's own colour space so that no values are changed.
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { return nil }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: context.bytesPerRow)
        return texture
    }
}
