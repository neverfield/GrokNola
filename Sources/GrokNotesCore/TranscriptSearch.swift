import Foundation

/// Find in the Transcript tab: every occurrence of a query, in reading order.
public enum TranscriptSearch {
    public struct Match: Equatable, Sendable {
        public var blockID: UUID
        public var lineID: UUID
        /// Which occurrence within the line, from 0.
        public var occurrence: Int

        public init(blockID: UUID, lineID: UUID, occurrence: Int) {
            self.blockID = blockID
            self.lineID = lineID
            self.occurrence = occurrence
        }
    }

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex, let r = text.range(of: q, options: options, range: from..<text.endIndex) {
            out.append(r)
            from = r.upperBound
        }
        return out
    }

    public static func matches(_ query: String, in blocks: [TranscriptBlock]) -> [Match] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return blocks.flatMap { block in
            block.lines.flatMap { line in
                ranges(of: query, in: line.text).indices.map { Match(blockID: block.id, lineID: line.id, occurrence: $0) }
            }
        }
    }
}
