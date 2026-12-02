import GrokNotesCore
import SwiftUI
import UIKit

// MARK: - Spacing & layout

enum GrokSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

enum GrokRadius {
    static let panel: CGFloat = 14
    static let row: CGFloat = 10
    static let control: CGFloat = 8
}

// MARK: - Palette

extension UIColor {
    /// An sRGB color from `0xRRGGBB`.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Resolves per appearance and Increase Contrast trait at draw time.
    static func grok(light: UInt32, dark: UInt32, lightHigh: UInt32? = nil, darkHigh: UInt32? = nil) -> UIColor {
        UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHigh = traits.accessibilityContrast == .high
            switch (isDark, isHigh) {
            case (true, true): return UIColor(hex: darkHigh ?? dark)
            case (true, false): return UIColor(hex: dark)
            case (false, true): return UIColor(hex: lightHigh ?? light)
            case (false, false): return UIColor(hex: light)
            }
        }
    }
}

/// GrokNola's warm paper, graphite ink, and amber palette, matching the macOS app.
enum GrokUIColor {
    static let paper = UIColor.grok(light: 0xFBF8F1, dark: 0x1C1B19)
    static let paper2 = UIColor.grok(light: 0xF4EFE4, dark: 0x252320)
    static let paper3 = UIColor.grok(light: 0xECE5D6, dark: 0x2F2C28)
    static let ink = UIColor.grok(light: 0x1F2124, dark: 0xECE8DF, lightHigh: 0x111214, darkHigh: 0xF8F5EF)
    static let inkMuted = UIColor.grok(light: 0x655F55, dark: 0xABA497, lightHigh: 0x4F4A42, darkHigh: 0xC4BEB2)
    static let inkFaint = UIColor.grok(light: 0x8C8476, dark: 0x7F786D, lightHigh: 0x655F55, darkHigh: 0xABA497)
    static let hairline = UIColor.grok(light: 0xE4DCCB, dark: 0x38342E, lightHigh: 0xBDB29E, darkHigh: 0x5E574D)
    static let accent = UIColor.grok(light: 0xB8741A, dark: 0xC7832A, lightHigh: 0x9A5F12, darkHigh: 0xD9964A)
    static let amberText = UIColor.grok(light: 0x94590E, dark: 0xF0B867, lightHigh: 0x7A4A0B, darkHigh: 0xF6C783)
    static let amber = UIColor.grok(light: 0xE8A33D, dark: 0xEBA94A)
    static let amberSoft = UIColor.grok(light: 0xF5E2BF, dark: 0x45361F, lightHigh: 0xEFD3A0, darkHigh: 0x5A4526)
    static let citationFill = UIColor.grok(light: 0xF6EDDB, dark: 0x33291B, lightHigh: 0xEFD3A0, darkHigh: 0x5A4526)
    static let recording = UIColor.grok(light: 0xBE3F2C, dark: 0xEF6B57)
    static let success = UIColor.grok(light: 0x4C7650, dark: 0x93BF96)
    static let warning = UIColor.grok(light: 0x8F620C, dark: 0xE0B157)
    static let info = UIColor.grok(light: 0x3E6890, dark: 0x8EB2D8)
    static let error = UIColor.grok(light: 0xA63A2B, dark: 0xEC7A68)
}

enum GrokColors {
    static let paper = Color(uiColor: GrokUIColor.paper)
    static let paper2 = Color(uiColor: GrokUIColor.paper2)
    static let paper3 = Color(uiColor: GrokUIColor.paper3)
    static let ink = Color(uiColor: GrokUIColor.ink)
    static let inkMuted = Color(uiColor: GrokUIColor.inkMuted)
    static let inkFaint = Color(uiColor: GrokUIColor.inkFaint)
    static let hairline = Color(uiColor: GrokUIColor.hairline)
    static let accent = Color(uiColor: GrokUIColor.accent)
    static let amberText = Color(uiColor: GrokUIColor.amberText)
    static let amber = Color(uiColor: GrokUIColor.amber)
    static let amberSoft = Color(uiColor: GrokUIColor.amberSoft)
    static let citationFill = Color(uiColor: GrokUIColor.citationFill)
    static let recording = Color(uiColor: GrokUIColor.recording)
    static let recordingSoft = Color(uiColor: GrokUIColor.recording).opacity(0.14)
    static let success = Color(uiColor: GrokUIColor.success)
    static let warning = Color(uiColor: GrokUIColor.warning)
    static let info = Color(uiColor: GrokUIColor.info)
    static let error = Color(uiColor: GrokUIColor.error)
}

// MARK: - Speaker & chapter palettes

enum SpeakerColor {
    static let me = Color(uiColor: .grok(light: 0x4C7650, dark: 0x93BF96))
    static let palette: [Color] = [
        Color(uiColor: .grok(light: 0x3E6890, dark: 0x8EB2D8)), // slate blue
        Color(uiColor: .grok(light: 0xA4503A, dark: 0xE29A80)), // terracotta
        Color(uiColor: .grok(light: 0x7A4D78, dark: 0xC99CC6)), // plum
        Color(uiColor: .grok(light: 0x2D726E, dark: 0x7EC3BC)), // teal
        Color(uiColor: .grok(light: 0x86630F, dark: 0xD8B35C)), // ochre
        Color(uiColor: .grok(light: 0x575C9C, dark: 0xA5A8E2)), // indigo
        Color(uiColor: .grok(light: 0x8A5B3D, dark: 0xD4A27F)), // clay
    ]

    static func index(for key: String, among keys: [String]) -> Int? {
        guard key != Meeting.meKey else { return nil }
        let remote = keys.filter { $0 != Meeting.meKey }
        return remote.firstIndex(of: key).map { $0 % palette.count }
    }

    static func color(for key: String, among keys: [String]) -> Color {
        if key == Meeting.meKey { return me }
        return index(for: key, among: keys).map { palette[$0] } ?? color(for: key)
    }

    static func color(for key: String) -> Color {
        if key == Meeting.meKey { return me }
        let hash = key.utf8.reduce(5381) { ($0 &* 33) &+ Int($1) }
        return palette[abs(hash) % palette.count]
    }
}

enum ChapterColor {
    private static let palette: [Color] = [
        Color(uiColor: .grok(light: 0x7C97B2, dark: 0x7E98B3)),
        Color(uiColor: .grok(light: 0xC8A65A, dark: 0xC4A45C)),
        Color(uiColor: .grok(light: 0x8FAA88, dark: 0x8DA987)),
        Color(uiColor: .grok(light: 0xC99075, dark: 0xC48F76)),
        Color(uiColor: .grok(light: 0x6FA6A1, dark: 0x6EA49F)),
        Color(uiColor: .grok(light: 0xA889A6, dark: 0xA68AA4)),
        Color(uiColor: .grok(light: 0x8E91BF, dark: 0x8C90BC)),
        Color(uiColor: .grok(light: 0xB39176, dark: 0xB09078)),
    ]

    static func color(_ index: Int) -> Color { palette[index % palette.count] }
}

// MARK: - Typography

enum GrokTypography {
    static let display: Font = .system(size: 28, weight: .semibold, design: .serif)
    static let title: Font = .system(size: 22, weight: .semibold, design: .serif)
    static let meetingTitle: Font = .system(size: 18, weight: .semibold, design: .serif)
    static let readingHeading: Font = .system(size: 17, weight: .semibold, design: .serif)
    static let wordmark: Font = .system(size: 20, weight: .semibold, design: .serif)
    static let heading: Font = .headline
    static let body: Font = .body
    static let secondary: Font = .callout
    static let meta: Font = .caption
    static let timer: Font = .system(size: 20, weight: .semibold).monospacedDigit()
    static let citation: Font = .caption.weight(.medium).monospacedDigit()
}

// MARK: - Speaker display helper for room meetings

enum SpeakerLabel {
    /// Human-friendly label for mobile chips: shows the speaker's name, "Me" / `myName` for `meKey`,
    /// or "Speaker N" for unidentified speakers in a room recording.
    static func chipTitle(
        for key: String,
        in meeting: Meeting,
        liveSpeakers: [String: SpeakerInfo] = [:],
        myName: String
    ) -> String {
        if let live = liveSpeakers[key], let name = live.name, !name.isEmpty {
            return name
        }
        if let stored = meeting.speakers[key], let name = stored.name, !name.isEmpty {
            return name
        }
        if key == Meeting.meKey {
            return myName.isEmpty ? "Me" : myName
        }
        let unnamed = meeting.speakerKeys.filter { k in
            guard k != Meeting.meKey else { return false }
            let liveName = liveSpeakers[k]?.name ?? ""
            let storedName = meeting.speakers[k]?.name ?? ""
            return liveName.isEmpty && storedName.isEmpty
        }
        if let idx = unnamed.firstIndex(of: key) {
            return "Speaker \(idx + 1)"
        }
        return "Speaker"
    }

    static func isProvisional(
        for key: String,
        in meeting: Meeting,
        liveSpeakers: [String: SpeakerInfo] = [:]
    ) -> Bool {
        if let stored = meeting.speakers[key], stored.attribution == .manual {
            return false
        }
        if let live = liveSpeakers[key] {
            return live.isProvisional
        }
        return meeting.speakers[key]?.isProvisional ?? false
    }
}

// MARK: - Recording pulse

struct RecordingPulse: View {
    var paused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let period: Double = 1.2
    private static let dotSize: CGFloat = 9
    private static let containerSize: CGFloat = 18

    var body: some View {
        if paused {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(GrokColors.inkMuted)
                .frame(width: Self.containerSize, height: Self.containerSize)
                .accessibilityLabel("Recording paused")
        } else {
            ZStack {
                if !reduceMotion {
                    TimelineView(.animation) { context in
                        let progress = Self.progress(at: context.date)
                        Circle()
                            .stroke(GrokColors.recording.opacity(0.45), lineWidth: 2)
                            .frame(width: Self.dotSize, height: Self.dotSize)
                            .scaleEffect(1 + 0.85 * progress)
                            .opacity(0.9 * (1 - progress))
                    }
                }
                Circle()
                    .fill(GrokColors.recording)
                    .frame(width: Self.dotSize, height: Self.dotSize)
            }
            .frame(width: Self.containerSize, height: Self.containerSize)
            .transaction { $0.animation = nil }
            .accessibilityElement()
            .accessibilityLabel("Recording")
        }
    }

    private static func progress(at date: Date) -> Double {
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return 1 - (1 - t) * (1 - t)
    }
}
