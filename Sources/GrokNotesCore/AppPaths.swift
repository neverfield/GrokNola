import Foundation

public enum AppPaths {
    public static let demoDataRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("groknola-demo", isDirectory: true)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var customSupport: URL?

    /// Sets a custom storage root (for example an App Group container on iOS/watchOS).
    /// Must be called before first accessing `support` if overriding defaults.
    public static func configure(supportRoot: URL?) {
        lock.withLock { customSupport = supportRoot }
    }

    /// ~/Library/Application Support/GrokNotes (or custom root on iOS/watchOS). Demo builds use a throwaway folder instead.
    public static var support: URL {
        if let override = lock.withLock({ customSupport }) {
            return override
        }
        #if GROKNOLA_DEMO
        return demoDataRoot
        #else
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GrokNotes", isDirectory: true)
        #endif
    }
}
