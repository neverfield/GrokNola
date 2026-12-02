import Foundation

/// Thread-safe "was a remote participant talking just now?" flag, set from the audio thread.
public final class SpeechActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast

    public init() {}

    public func mark() { lock.withLock { last = Date() } }
    public func isRecent(_ seconds: TimeInterval) -> Bool { lock.withLock { Date().timeIntervalSince(last) < seconds } }

    /// Root-mean-square level of 16-bit PCM, from 0 to 32767.
    public static func level(_ pcm: Data) -> Double {
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return 0 }
            var sum = 0.0
            var count = 0
            for i in stride(from: 0, to: samples.count, by: 4) {
                let v = Double(samples[i])
                sum += v * v
                count += 1
            }
            return (sum / Double(count)).squareRoot()
        }
    }
}
