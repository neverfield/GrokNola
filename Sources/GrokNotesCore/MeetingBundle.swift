import CryptoKit
import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Self-contained `.groknola` meeting bundle for AirDrop / Share Sheet transfer between iOS and macOS.
///
/// Binary layout (`GNB1`):
/// - 4 bytes: ASCII magic `"GNB1"`
/// - 4 bytes: big-endian `UInt32` byte length `N` of the UTF-8 JSON `Manifest`
/// - `N` bytes: UTF-8 JSON `Manifest` (ISO 8601 dates, sorted keys)
/// - Remaining bytes: raw audio payloads concatenated in `manifest.audioFiles` order
///
/// Readers also accept a directory package containing `meeting.json` (plus optional `mic.wav` / `system.wav`)
/// or a standalone `meeting.json` file.
public enum MeetingBundle {
    public static let fileExtension = "groknola"
    public static let utTypeIdentifier = "com.neverfield.groknola.bundle"
    public static let formatVersion = 1
    public static let allowedAudioFileNames = ["mic.wav", "system.wav"]

    private static let magic = Data("GNB1".utf8)
    private static let maxManifestBytes = 64 << 20
    private static let copyChunkSize = 1 << 20

    public struct AudioEntry: Codable, Equatable, Sendable {
        public var name: String
        public var byteCount: UInt64

        public init(name: String, byteCount: UInt64) {
            self.name = name
            self.byteCount = byteCount
        }
    }

    public struct Manifest: Codable, Sendable {
        public var version: Int
        public var exportedAt: Date
        public var meeting: Meeting
        public var audioFiles: [AudioEntry]

        public init(version: Int = MeetingBundle.formatVersion, exportedAt: Date = Date(), meeting: Meeting, audioFiles: [AudioEntry] = []) {
            self.version = version
            self.exportedAt = exportedAt
            self.meeting = meeting
            self.audioFiles = audioFiles
        }
    }

    public enum ConflictPolicy: Sendable {
        /// Overwrite an existing meeting with the same UUID (keeping existing local audio if the bundle omits it).
        case replace
        /// Import under a freshly generated UUID when the meeting ID already exists.
        case keepCopy
        /// Leave the existing meeting untouched and report `skipped == true`.
        case skip
    }

    public struct ImportResult: Sendable {
        public var meeting: Meeting
        public var replacedExisting: Bool
        public var skipped: Bool
        public var importedAudioFiles: [String]

        public init(meeting: Meeting, replacedExisting: Bool, skipped: Bool, importedAudioFiles: [String]) {
            self.meeting = meeting
            self.replacedExisting = replacedExisting
            self.skipped = skipped
            self.importedAudioFiles = importedAudioFiles
        }
    }

    public enum BundleError: LocalizedError, Equatable, Sendable {
        case invalidFormat
        case unsupportedVersion(Int)
        case unsafeAudioFileName(String)
        case truncatedAudio(String)
        case missingMeetingJSON

        public var errorDescription: String? {
            switch self {
            case .invalidFormat:
                return "This file is not a valid GrokNola (.groknola) bundle."
            case .unsupportedVersion(let v):
                return "This GrokNola bundle uses a newer format (version \(v)) that this version of GrokNola cannot read."
            case .unsafeAudioFileName(let name):
                return "This GrokNola bundle contains an unexpected audio attachment (\(name))."
            case .truncatedAudio(let name):
                return "The audio attachment (\(name)) in this GrokNola bundle is incomplete."
            case .missingMeetingJSON:
                return "This GrokNola package is missing its meeting.json file."
            }
        }
    }

    #if canImport(UniformTypeIdentifiers)
    public static var utType: UTType {
        UTType(utTypeIdentifier) ?? UTType(filenameExtension: fileExtension, conformingTo: .data) ?? .data
    }
    #endif

    public static func suggestedFilename(for meeting: Meeting) -> String {
        "\(MeetingStore.folderName(for: meeting)).\(fileExtension)"
    }

    /// Writes a self-contained `GNB1` `.groknola` file with in-memory audio buffers.
    public static func write(
        meeting: Meeting,
        audioData: [String: Data] = [:],
        to destinationURL: URL,
        exportedAt: Date = Date()
    ) throws {
        let orderedNames = try validatedAudioNames(Array(audioData.keys))
        let entries = orderedNames.map { AudioEntry(name: $0, byteCount: UInt64(audioData[$0]?.count ?? 0)) }
        let manifest = Manifest(version: formatVersion, exportedAt: exportedAt, meeting: meeting, audioFiles: entries)
        let manifestData = try encodeManifest(manifest)
        guard manifestData.count <= maxManifestBytes else { throw BundleError.invalidFormat }

        let tempURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).partial")
        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        do {
            let out = try FileHandle(forWritingTo: tempURL)
            defer { try? out.close() }
            try out.write(contentsOf: magic)
            var length = UInt32(manifestData.count).bigEndian
            try out.write(contentsOf: withUnsafeBytes(of: &length) { Data($0) })
            try out.write(contentsOf: manifestData)
            for name in orderedNames {
                if let bytes = audioData[name], !bytes.isEmpty {
                    try out.write(contentsOf: bytes)
                }
            }
            try out.synchronize()
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tempURL, to: destinationURL)
    }

    /// Reads only the bundle manifest (meeting metadata + audio entry list) without loading audio bytes into memory.
    public static func readManifest(from sourceURL: URL) throws -> Manifest {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        if isDirectory.boolValue {
            let meetingURL = sourceURL.appendingPathComponent(MeetingStore.meetingFile)
            guard fm.fileExists(atPath: meetingURL.path) else { throw BundleError.missingMeetingJSON }
            let meeting = try decodeMeeting(Data(contentsOf: meetingURL))
            return Manifest(meeting: meeting)
        }
        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: magic.count), !head.isEmpty else {
            throw BundleError.invalidFormat
        }
        if head != magic {
            let meeting = try decodeMeeting(Data(contentsOf: sourceURL))
            return Manifest(meeting: meeting)
        }
        guard let lenBytes = try handle.read(upToCount: 4), lenBytes.count == 4 else {
            throw BundleError.invalidFormat
        }
        let manifestLength = Int(lenBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
        guard manifestLength > 0, manifestLength <= maxManifestBytes else {
            throw BundleError.invalidFormat
        }
        let manifest = try decodeManifest(try readExact(manifestLength, from: handle))
        guard manifest.version == formatVersion else {
            throw BundleError.unsupportedVersion(manifest.version)
        }
        return manifest
    }

    /// Reads a `.groknola` file, a directory package containing `meeting.json`, or a standalone `meeting.json`.
    public static func read(from sourceURL: URL) throws -> (manifest: Manifest, audio: [String: Data]) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        if isDirectory.boolValue {
            return try readDirectoryPackage(at: sourceURL)
        }

        let handle = try FileHandle(forReadingFrom: sourceURL)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: magic.count), !head.isEmpty else {
            throw BundleError.invalidFormat
        }
        if head != magic {
            // Fall back to plain meeting.json so exported JSON files remain importable.
            let full = try Data(contentsOf: sourceURL)
            let meeting = try decodeMeeting(full)
            return (Manifest(meeting: meeting), [:])
        }

        guard let lenBytes = try handle.read(upToCount: 4), lenBytes.count == 4 else {
            throw BundleError.invalidFormat
        }
        let manifestLength = Int(lenBytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
        guard manifestLength > 0, manifestLength <= maxManifestBytes else {
            throw BundleError.invalidFormat
        }
        let manifestData = try readExact(manifestLength, from: handle)
        let manifest = try decodeManifest(manifestData)
        guard manifest.version == formatVersion else {
            throw BundleError.unsupportedVersion(manifest.version)
        }
        _ = try validatedAudioNames(manifest.audioFiles.map(\.name))

        var audio: [String: Data] = [:]
        for entry in manifest.audioFiles {
            guard entry.byteCount <= UInt64(Int.max) else { throw BundleError.truncatedAudio(entry.name) }
            let expected = Int(entry.byteCount)
            do {
                audio[entry.name] = try readExact(expected, from: handle)
            } catch {
                throw BundleError.truncatedAudio(entry.name)
            }
        }
        return (manifest, audio)
    }

    private static func readDirectoryPackage(at dir: URL) throws -> (manifest: Manifest, audio: [String: Data]) {
        let meetingURL = dir.appendingPathComponent(MeetingStore.meetingFile)
        guard FileManager.default.fileExists(atPath: meetingURL.path) else {
            throw BundleError.missingMeetingJSON
        }
        let meeting = try decodeMeeting(Data(contentsOf: meetingURL))
        var audio: [String: Data] = [:]
        var entries: [AudioEntry] = []
        for name in allowedAudioFileNames {
            let fileURL = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                audio[name] = data
                entries.append(AudioEntry(name: name, byteCount: UInt64(data.count)))
            }
        }
        return (Manifest(meeting: meeting, audioFiles: entries), audio)
    }

    private static func validatedAudioNames(_ names: [String]) throws -> [String] {
        var seen = Set<String>()
        for name in names {
            guard allowedAudioFileNames.contains(name), seen.insert(name).inserted else {
                throw BundleError.unsafeAudioFileName(name)
            }
        }
        return allowedAudioFileNames.filter { seen.contains($0) }
    }

    private static func readExact(_ count: Int, from handle: FileHandle) throws -> Data {
        if count == 0 { return Data() }
        var buffer = Data()
        buffer.reserveCapacity(min(count, copyChunkSize))
        while buffer.count < count {
            let remaining = count - buffer.count
            guard let chunk = try handle.read(upToCount: min(remaining, copyChunkSize)), !chunk.isEmpty else {
                throw BundleError.invalidFormat
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private static func encodeManifest(_ manifest: Manifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(manifest)
    }

    private static func decodeManifest(_ data: Data) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Manifest.self, from: data)
        } catch {
            throw BundleError.invalidFormat
        }
    }

    private static func decodeMeeting(_ data: Data) throws -> Meeting {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(Meeting.self, from: data)
        } catch {
            throw BundleError.invalidFormat
        }
    }
}

public extension MeetingStore {
    /// Writes a self-contained `.groknola` bundle into `parent` (choosing a unique filename) and returns its URL.
    /// Audio files kept in the store are decrypted from `Vault` into the bundle when `includeAudio` is true.
    func exportBundle(_ meeting: Meeting, to parent: URL, includeAudio: Bool = true, key: SymmetricKey? = nil) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let baseName = Self.folderName(for: meeting)
        var target = parent.appendingPathComponent("\(baseName).\(MeetingBundle.fileExtension)")
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("\(baseName) \(n).\(MeetingBundle.fileExtension)")
            n += 1
        }
        var audio: [String: Data] = [:]
        if includeAudio {
            let dir = root.appendingPathComponent(meeting.id.uuidString, isDirectory: true)
            for name in MeetingBundle.allowedAudioFileNames {
                let fileURL = dir.appendingPathComponent(name)
                if Vault.exists(fileURL) {
                    audio[name] = try key.map { try Vault.read(fileURL, key: $0) } ?? Vault.read(fileURL)
                }
            }
        }
        try MeetingBundle.write(meeting: meeting, audioData: audio, to: target)
        return target
    }

    /// Imports a `.groknola` bundle into this store, sealing `meeting.json` and any included audio with `Vault`.
    @discardableResult
    func importBundle(
        from url: URL,
        conflict: MeetingBundle.ConflictPolicy = .replace,
        key: SymmetricKey? = nil
    ) throws -> MeetingBundle.ImportResult {
        let (manifest, audio) = try MeetingBundle.read(from: url)
        var meeting = manifest.meeting
        let existing = key.map { load(meeting.id, key: $0) } ?? load(meeting.id)
        var replaced = false

        if let existing {
            switch conflict {
            case .skip:
                return MeetingBundle.ImportResult(
                    meeting: existing,
                    replacedExisting: false,
                    skipped: true,
                    importedAudioFiles: []
                )
            case .keepCopy:
                meeting.id = UUID()
            case .replace:
                replaced = true
            }
        }

        if let key {
            try save(meeting, key: key)
        } else {
            try save(meeting)
        }
        let dir = directory(for: meeting.id)
        var importedAudio: [String] = []
        for name in MeetingBundle.allowedAudioFileNames {
            guard let bytes = audio[name], !bytes.isEmpty else { continue }
            let target = dir.appendingPathComponent(name)
            if let key {
                try Vault.write(bytes, to: target, key: key)
            } else {
                try Vault.write(bytes, to: target)
            }
            importedAudio.append(name)
        }
        return MeetingBundle.ImportResult(
            meeting: meeting,
            replacedExisting: replaced,
            skipped: false,
            importedAudioFiles: importedAudio
        )
    }
}
