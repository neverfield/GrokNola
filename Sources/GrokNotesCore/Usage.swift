import Combine
import Foundation

public enum UsageKind: String, Codable, CaseIterable, Sendable {
    case liveTranscription
    case batchTranscription
    case notes
    case topics
    case speakerNames
    case vision
    case ask
    case library
    case help
    case tags
    /// Live answers were removed. Kept so ledger entries written before that still decode.
    case liveAnswers
    case other

    public var label: String {
        switch self {
        case .liveTranscription: return "Live transcription"
        case .batchTranscription: return "Full-recording transcription"
        case .notes: return "Notes"
        case .topics: return "Topics"
        case .speakerNames: return "Speaker names (transcript)"
        case .vision: return "Speaker names (snapshots)"
        case .ask: return "Ask Grok (one meeting)"
        case .library: return "Ask across notes"
        case .help: return "Help questions"
        case .tags: return "Tags"
        case .liveAnswers: return "Live answers"
        case .other: return "Other"
        }
    }
}

/// One request in the ledger. It names the meeting only by id; Usage & Cost looks the title up when it shows it,
/// so the plain ledger holds no meeting content. Older lines also had a `meetingTitle`, dropped on load.
public struct UsageEntry: Codable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var meetingID: UUID?
    public var kind: UsageKind
    public var model: String
    public var audioSeconds: Double?
    public var inputTokens: Int?
    public var cachedTokens: Int?
    public var outputTokens: Int?
    public var costUSD: Double
    /// True when xAI reported the billed cost. False for estimates from audio duration or token counts.
    public var exact: Bool

    public init(
        id: UUID = UUID(),
        date: Date,
        meetingID: UUID? = nil,
        kind: UsageKind,
        model: String,
        audioSeconds: Double? = nil,
        inputTokens: Int? = nil,
        cachedTokens: Int? = nil,
        outputTokens: Int? = nil,
        costUSD: Double,
        exact: Bool
    ) {
        self.id = id
        self.date = date
        self.meetingID = meetingID
        self.kind = kind
        self.model = model
        self.audioSeconds = audioSeconds
        self.inputTokens = inputTokens
        self.cachedTokens = cachedTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
        self.exact = exact
    }
}

public struct UsageContext: Sendable {
    public var kind: UsageKind
    public var meetingID: UUID?

    public init(kind: UsageKind, meetingID: UUID? = nil) {
        self.kind = kind
        self.meetingID = meetingID
    }
}

/// `XAIClient` reports each request here with the context it was given, and the ledger stores it.
public enum UsageRecorder {
    nonisolated(unsafe) public static var sink: ((UsageEntry) -> Void)?

    /// List prices from docs.x.ai, used only when a response has no `cost_in_usd_ticks`.
    public static let streamingSTTPerHour = 0.20
    public static let batchSTTPerHour = 0.10
    private static let fallbackTokenPrices: [String: (input: Double, cached: Double, output: Double)] = [
        "grok-4.7": (2.00, 0.50, 6.00),
        "grok-4.20-non-reasoning": (1.25, 0.20, 2.50),
        "grok-4.20-0309-non-reasoning": (1.25, 0.20, 2.50),
        "grok-4.3": (1.25, 0.20, 2.50),
    ]

    public static func recordChat(model: String, inputTokens: Int?, cachedTokens: Int?, outputTokens: Int?, costTicks: Int64?, context: UsageContext?) {
        let cost: Double
        let exact: Bool
        if let costTicks {
            cost = Double(costTicks) / 10_000_000_000
            exact = true
        } else {
            let prices = fallbackTokenPrices[model] ?? fallbackTokenPrices["grok-4.7"]!
            let cached = cachedTokens ?? 0
            let uncached = max(0, (inputTokens ?? 0) - cached)
            cost = (Double(uncached) * prices.input + Double(cached) * prices.cached + Double(outputTokens ?? 0) * prices.output) / 1_000_000
            exact = false
        }
        emit(kind: context?.kind ?? .other, model: model, audioSeconds: nil, inputTokens: inputTokens, cachedTokens: cachedTokens,
             outputTokens: outputTokens, cost: cost, exact: exact, context: context)
    }

    public static func recordTranscription(kind: UsageKind, seconds: Double, context: UsageContext?) {
        guard seconds > 0 else { return }
        let perHour = kind == .liveTranscription ? streamingSTTPerHour : batchSTTPerHour
        emit(kind: kind, model: XAIClient.transcribeModel, audioSeconds: seconds, inputTokens: nil, cachedTokens: nil, outputTokens: nil,
             cost: seconds / 3600 * perHour, exact: false, context: context)
    }

    private static func emit(kind: UsageKind, model: String, audioSeconds: Double?, inputTokens: Int?, cachedTokens: Int?,
                             outputTokens: Int?, cost: Double, exact: Bool, context: UsageContext?) {
        let entry = UsageEntry(
            date: Date(),
            meetingID: context?.meetingID,
            kind: kind,
            model: model,
            audioSeconds: audioSeconds,
            inputTokens: inputTokens,
            cachedTokens: cachedTokens,
            outputTokens: outputTokens,
            costUSD: cost,
            exact: exact
        )
        sink?(entry)
    }
}

/// Append-only log at ~/Library/Application Support/GrokNotes/usage.jsonl.
@MainActor
public final class UsageLedger: ObservableObject {
    @Published public private(set) var entries: [UsageEntry] = []
    private let url: URL

    public init() {
        let dir = AppPaths.support
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("usage.jsonl")
        entries = Self.load(url)
        Self.dropTitles(url, entries: entries)
        UsageRecorder.sink = { [weak self] entry in
            Task { @MainActor in self?.append(entry) }
        }
    }

    public func append(_ entry: UsageEntry) {
        entries.append(entry)
        guard let line = Self.lines([entry]) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: url)
        }
    }

    public func total(since start: Date? = nil) -> Double {
        entries.filter { start == nil || $0.date >= start! }.reduce(0) { $0 + $1.costUSD }
    }

    public func total(for meetingID: UUID) -> Double {
        entries.filter { $0.meetingID == meetingID }.reduce(0) { $0 + $1.costUSD }
    }

    public func byKind(since start: Date?) -> [(kind: UsageKind, cost: Double)] {
        let filtered = entries.filter { start == nil || $0.date >= start! }
        return UsageKind.allCases.compactMap { kind in
            let cost = filtered.filter { $0.kind == kind }.reduce(0) { $0 + $1.costUSD }
            return cost > 0 ? (kind, cost) : nil
        }
    }

    public func byMeeting(since start: Date?) -> [(id: UUID, date: Date, cost: Double)] {
        let filtered = entries.filter { $0.meetingID != nil && (start == nil || $0.date >= start!) }
        let groups = Dictionary(grouping: filtered) { $0.meetingID! }
        return groups.map { id, items in
            (id, items.map(\.date).min() ?? Date(), items.reduce(0) { $0 + $1.costUSD })
        }
        .sorted { $0.date > $1.date }
    }

    public nonisolated static func decode(_ text: String) -> [UsageEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return text.split(separator: "\n").compactMap { try? decoder.decode(UsageEntry.self, from: Data($0.utf8)) }
    }

    /// JSON Lines for `entries`, each line ending in a newline.
    public nonisolated static func lines(_ entries: [UsageEntry]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        var out = Data()
        for entry in entries {
            guard let line = try? encoder.encode(entry) else { return nil }
            out += line
            out.append(0x0A)
        }
        return out
    }

    private static func load(_ url: URL) -> [UsageEntry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return decode(text)
    }

    /// Rewrites a ledger from an older build, whose lines carried meeting titles, without them.
    private static func dropTitles(_ url: URL, entries: [UsageEntry]) {
        guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains("\"meetingTitle\""),
              let data = lines(entries) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("GrokNotes: could not rewrite the usage log without titles: \(error.localizedDescription)")
        }
    }
}

public extension Double {
    var usd: String {
        if self == 0 { return "$0.00" }
        if self < 0.01 { return String(format: "$%.4f", self) }
        return String(format: "$%.2f", self)
    }
}
