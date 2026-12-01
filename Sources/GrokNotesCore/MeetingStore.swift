import CryptoKit
import Foundation

/// One folder per meeting under ~/Library/Application Support/GrokNotes/Meetings.
/// `meeting.json` is the source of truth, sealed by `Vault` as `meeting.json.enc`. Older folders may still
/// hold a plain `meeting.json` and `notes.md` until the launch sweep seals them.
public struct MeetingStore: Sendable {
    public static let meetingFile = "meeting.json"
    public static let notesFile = "notes.md"
    public static let transcriptFile = "transcript.txt"

    public let root: URL

    public init() {
        self.init(root: AppPaths.support.appendingPathComponent("Meetings", isDirectory: true))
    }

    /// A store over another folder of meeting folders, such as the trash.
    public init(root: URL) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public func directory(for id: UUID) -> URL {
        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func loadAll() -> [Meeting] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { Self.decode(at: $0, key: nil) }.sorted { $0.startedAt > $1.startedAt }
    }

    public func load(_ id: UUID) -> Meeting? {
        Self.decode(at: root.appendingPathComponent(id.uuidString, isDirectory: true), key: nil)
    }

    public func load(_ id: UUID, key: SymmetricKey) -> Meeting? {
        Self.decode(at: root.appendingPathComponent(id.uuidString, isDirectory: true), key: key)
    }

    private static func decode(at dir: URL, key: SymmetricKey? = nil) -> Meeting? {
        let url = dir.appendingPathComponent(meetingFile)
        guard Vault.exists(url) else { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let data = try key.map { try Vault.read(url, key: $0) } ?? Vault.read(url)
            return try decoder.decode(Meeting.self, from: data)
        } catch {
            NSLog("GrokNotes: could not open \(dir.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    public static func encode(_ meeting: Meeting) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(meeting)
    }

    public func save(_ meeting: Meeting) throws {
        let dir = directory(for: meeting.id)
        try Vault.write(Self.encode(meeting), to: dir.appendingPathComponent(Self.meetingFile))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.notesFile))
    }

    public func save(_ meeting: Meeting, key: SymmetricKey) throws {
        let dir = directory(for: meeting.id)
        try Vault.write(Self.encode(meeting), to: dir.appendingPathComponent(Self.meetingFile), key: key)
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.notesFile))
    }

    /// Seals plain files left by older versions or a crash in each meeting folder under `roots`, removes the old
    /// local `notes.md`, and deletes leftover call-window snapshots. Call at launch, before any recording starts.
    /// One folder that fails does not stop the others. `meeting.json` is sealed here, on the caller's actor, so it
    /// cannot race a save; recordings are sealed in the background.
    public static func sealLeftovers(in roots: [URL]) {
        let fm = FileManager.default
        var large: [URL] = []
        let dirs = roots.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        for dir in dirs {
            try? fm.removeItem(at: dir.appendingPathComponent(notesFile))
            let meeting = dir.appendingPathComponent(meetingFile)
            do {
                if fm.fileExists(atPath: Vault.sealedURL(meeting).path) {
                    try? fm.removeItem(at: meeting)
                } else {
                    try Vault.sealFile(at: meeting)
                }
            } catch {
                NSLog("GrokNotes: could not encrypt \(dir.lastPathComponent): \(error.localizedDescription)")
            }
            // Call-window snapshots are only read by the recording that took them, so any left at launch are from
            // a crash. Delete them rather than keep screenshots of the call indefinitely.
            try? fm.removeItem(at: dir.appendingPathComponent("frames", isDirectory: true))
            let files = [dir.appendingPathComponent("mic.wav"), dir.appendingPathComponent("system.wav")]
            for file in files {
                if file.pathExtension == "partial" { try? fm.removeItem(at: file) }
                if ["wav", "jpg"].contains(file.pathExtension), fm.fileExists(atPath: file.path) { large.append(file) }
            }
            try? fm.removeItem(at: Vault.sealedURL(files[0]).appendingPathExtension("partial"))
            try? fm.removeItem(at: Vault.sealedURL(files[1]).appendingPathExtension("partial"))
        }
        guard !large.isEmpty else { return }
        Task.detached(priority: .utility) {
            for file in large {
                do {
                    try Vault.sealFile(at: file)
                } catch {
                    NSLog("GrokNotes: could not encrypt \(file.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }

    public static func folderName(for meeting: Meeting) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        let datePart = formatter.string(from: meeting.startedAt)
        let titlePart = sanitizePathComponent(meeting.title)
        return "\(datePart) \(titlePart)"
    }

    /// One safe folder name: no path separators, no leading dot (leading dots become `_`), at most 120 characters.
    public static func sanitizePathComponent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var name = collapsed.isEmpty ? "Untitled" : String(collapsed)
        let forbidden = CharacterSet(charactersIn: ":/\\")
        name = name.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) }.map(String.init).joined()
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "- "))
        if name.allSatisfy({ $0 == "." }) { name = "" }
        let dots = name.prefix { $0 == "." }.count
        if dots > 0 { name = String(repeating: "_", count: dots) + name.dropFirst(dots) }
        if name.isEmpty { name = "Untitled" }
        if name.count > 120 {
            name = String(name.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: "- "))
        }
        return name.isEmpty ? "Untitled" : name
    }

    /// Writes plain copies of a meeting into a new folder inside `parent`: `notes.md` with the transcript,
    /// `meeting.json`, any kept recordings, and with `includeTranscript`, `transcript.txt`. Returns the folder.
    public func export(_ meeting: Meeting, myName: String, to parent: URL, includeTranscript: Bool = false) throws -> URL {
        let fm = FileManager.default
        let name = Self.folderName(for: meeting)
        var folder = parent.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(name) \(n)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try meeting.markdown(myName: myName).write(to: folder.appendingPathComponent(Self.notesFile), atomically: true, encoding: .utf8)
        try Self.encode(meeting).write(to: folder.appendingPathComponent(Self.meetingFile), options: .atomic)
        if includeTranscript {
            let text = TranscriptText.text(meeting, myName: myName, chapters: meeting.chapters ?? [], scope: .all)
            try text.write(to: folder.appendingPathComponent(Self.transcriptFile), atomically: true, encoding: .utf8)
        }
        let dir = root.appendingPathComponent(meeting.id.uuidString, isDirectory: true)
        for file in ["mic.wav", "system.wav"] where Vault.exists(dir.appendingPathComponent(file)) {
            try Vault.read(dir.appendingPathComponent(file)).write(to: folder.appendingPathComponent(file))
        }
        return folder
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(id.uuidString, isDirectory: true))
    }
}
