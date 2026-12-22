import Foundation

/// Measures how far the stream has fallen behind its own best case.
/// The clocks of camera and phone are not synchronised, so this is the *added*
/// (queueing) delay, not the total glass-to-glass latency.
struct LagMeter {
    private var best: Double?
    private var previousBest: Double?
    private var windowStart = 0.0
    private var lastCameraMs: UInt32?
    private let window = 30_000.0

    mutating func add(cameraMs: UInt32, arrivalMs: Double) -> Double {
        // A camera which does not advance its timestamp cannot be measured.
        if let last = lastCameraMs, cameraMs <= last {
            self = LagMeter()
            lastCameraMs = cameraMs
            return 0
        }
        lastCameraMs = cameraMs
        let offset = arrivalMs - Double(cameraMs)
        if best == nil { windowStart = arrivalMs }
        // Two rolling windows, so slow clock drift is not mistaken for lag.
        if arrivalMs - windowStart > window {
            previousBest = best
            best = nil
            windowStart = arrivalMs
        }
        best = min(best ?? offset, offset)
        return offset - min(best ?? offset, previousBest ?? .infinity)
    }
}
