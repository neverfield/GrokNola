import GrokNotesCore
import SwiftUI

extension TranscriptSearch {
    /// The line with every match tinted and `current`, an occurrence index, tinted strongest.
    static func highlighted(_ text: String, query: String, current: Int?) -> AttributedString {
        var out = AttributedString(text)
        for (i, r) in ranges(of: query, in: text).enumerated() {
            guard let range = Range(r, in: out) else { continue }
            out[range].backgroundColor = i == current ? GrokColors.amber : GrokColors.amberSoft
            if i == current { out[range].foregroundColor = Color(nsColor: NSColor(hex: 0x1F2124)) }
        }
        return out
    }
}
