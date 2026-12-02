import Foundation

// MARK: - Relative dates

public enum GrokFormat {
    public static func relativeDay(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    public static func meetingSubtitle(date: Date, appName: String?) -> String {
        let day = relativeDay(date)
        if let appName, !appName.isEmpty { return "\(day) · \(appName)" }
        return day
    }
}

// MARK: - App icon helper

public enum MeetingAppIcon {
    public static func symbol(for appName: String?) -> String {
        guard let name = appName?.lowercased() else { return "video.fill" }
        if name.contains("zoom") { return "video.fill" }
        if name.contains("teams") { return "person.3.fill" }
        if name.contains("slack") { return "number" }
        if name.contains("meet") { return "video.badge.checkmark" }
        if name.contains("webex") { return "phone.fill" }
        if name.contains("person") { return "person.2.wave.2" }
        if name.contains("iphone") { return "iphone" }
        return "video.fill"
    }
}
