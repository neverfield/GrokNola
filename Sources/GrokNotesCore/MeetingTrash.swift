import Combine
import Foundation

/// Deleted meetings wait in ~/Library/Application Support/GrokNotes/Trash for 30 days so a delete can be undone.
/// Each folder keeps its notes, transcript, and audio, plus a `.trashed-at` date for the purge at launch.
/// Under legal hold nothing is purged, so trashed meetings stay until the hold is lifted.
@MainActor
public final class MeetingTrash: ObservableObject {
    public struct Notice: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var meetingID: UUID
        public var title: String
        public var error: String?

        public init(id: UUID = UUID(), meetingID: UUID, title: String, error: String? = nil) {
            self.id = id
            self.meetingID = meetingID
            self.title = title
            self.error = error
        }
    }

    public static let retentionDays = 30
    private static let marker = ".trashed-at"

    /// The latest delete, offered for Undo for a few seconds.
    @Published public private(set) var notice: Notice?
    public let root: URL
    /// Optional hook for platform accessibility announcements when a notice appears.
    public var onShowNotice: ((Notice) -> Void)?
    private var dismissTask: Task<Void, Never>?

    public init(root: URL = AppPaths.support.appendingPathComponent("Trash", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        purge()
    }

    private func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func move(_ id: UUID, from meetingsRoot: URL) throws {
        let fm = FileManager.default
        let source = meetingsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let target = folder(for: id)
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: source, to: target)
        try? ISO8601DateFormatter().string(from: Date()).write(to: target.appendingPathComponent(Self.marker), atomically: true, encoding: .utf8)
    }

    public func restore(_ id: UUID, to meetingsRoot: URL) throws {
        let fm = FileManager.default
        let source = folder(for: id)
        try? fm.removeItem(at: source.appendingPathComponent(Self.marker))
        try fm.moveItem(at: source, to: meetingsRoot.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    /// Removes meetings deleted more than `retentionDays` ago. Does nothing under legal hold.
    public func purge(now: Date = Date(), legalHold: Bool = Prefs.legalHold) {
        guard !legalHold else { return }
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for dir in dirs {
            let stamp = (try? String(contentsOf: dir.appendingPathComponent(Self.marker), encoding: .utf8))
                .flatMap { ISO8601DateFormatter().date(from: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                ?? (try? dir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            if let stamp, stamp < cutoff { try? fm.removeItem(at: dir) }
        }
    }

    public func show(_ notice: Notice) {
        self.notice = notice
        onShowNotice?(notice)
        dismissTask?.cancel()
        let id = notice.id
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self?.notice?.id == id else { return }
            self?.notice = nil
        }
    }

    public func dismiss() {
        dismissTask?.cancel()
        notice = nil
    }
}
