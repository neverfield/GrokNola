import Foundation

/// The steps that run after a meeting ends, and where each one is.
public struct ProcessingProgress: Equatable, Sendable {
    public enum Step: String, CaseIterable, Identifiable, Sendable {
        case transcribing
        case naming
        case writing
        case tagging

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .transcribing: return "Transcribing full recording"
            case .naming: return "Naming speakers"
            case .writing: return "Writing notes"
            case .tagging: return "Tagging"
            }
        }

        /// Steps that can run again on their own from the step list. The full-recording pass needs the
        /// recording session, which is gone by then.
        public var isRetryable: Bool { self != .transcribing }
    }

    public enum Status: Equatable, Sendable {
        case pending
        case running
        case done
        /// Not needed for this meeting, for example tagging with auto-tag off. Hidden from the list.
        case skipped
        case failed(String)

        public var isFailure: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    public struct Entry: Equatable, Sendable {
        public var status: Status
        public var startedAt: Date?
        public var endedAt: Date?

        public init(status: Status = .pending, startedAt: Date? = nil, endedAt: Date? = nil) {
            self.status = status
            self.startedAt = startedAt
            self.endedAt = endedAt
        }
    }

    /// The steps this run covers, in order. A notes-only regenerate covers just `.writing`.
    public let steps: [Step]
    public private(set) var entries: [Step: Entry]
    public let startedAt: Date

    public init(steps: [Step] = Step.allCases, startedAt: Date = Date()) {
        self.steps = steps
        self.startedAt = startedAt
        entries = Dictionary(uniqueKeysWithValues: steps.map { ($0, Entry()) })
    }

    public func status(_ step: Step) -> Status { entries[step]?.status ?? .skipped }

    public func entry(_ step: Step) -> Entry? { entries[step] }

    public mutating func set(_ step: Step, _ status: Status, at now: Date = Date()) {
        guard var entry = entries[step] else { return }
        if status == .running {
            entry.startedAt = now
            entry.endedAt = nil
        } else if status != .pending {
            entry.endedAt = now
        }
        entry.status = status
        entries[step] = entry
    }

    public var visibleSteps: [Step] { steps.filter { status($0) != .skipped } }

    public var failures: [(step: Step, message: String)] {
        steps.compactMap { step in
            if case .failed(let message) = status(step) { return (step, message) }
            return nil
        }
    }

    public var hasFailure: Bool { !failures.isEmpty }

    /// Every step finished, successfully or not.
    public var isFinished: Bool {
        steps.allSatisfy { [.done, .skipped].contains(status($0)) || status($0).isFailure }
    }

    public var succeeded: Bool { steps.allSatisfy { [.done, .skipped].contains(status($0)) } }
}

/// A message across the top of the main window.
public struct BannerItem: Identifiable {
    public enum Severity: Sendable {
        case info
        case warning
        case error
    }

    public struct Action {
        public let label: String
        public let perform: @MainActor () -> Void

        public init(label: String, perform: @escaping @MainActor () -> Void) {
            self.label = label
            self.perform = perform
        }
    }

    public let id: UUID
    public let severity: Severity
    public let message: String
    public var action: Action?
    /// Seconds before the banner closes by itself. Nil keeps it until closed.
    public var autoDismiss: TimeInterval?

    public init(
        id: UUID = UUID(),
        severity: Severity,
        message: String,
        action: Action? = nil,
        autoDismiss: TimeInterval? = nil
    ) {
        self.id = id
        self.severity = severity
        self.message = message
        self.action = action
        self.autoDismiss = autoDismiss
    }
}
