import Foundation

/// The calendar source chosen in Settings.
public enum CalendarChoice: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case google
    case apple
    case none

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .google: return "Google Calendar"
        case .apple: return "Apple Calendar"
        case .none: return "None"
        }
    }
}

public struct CalendarAttendee: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String?
    public var isSelf: Bool?
    public var response: String?

    public init(name: String? = nil, email: String? = nil, isSelf: Bool? = nil, response: String? = nil) {
        self.name = name
        self.email = email
        self.isSelf = isSelf
        self.response = response
    }

    enum CodingKeys: String, CodingKey {
        case name, email, response
        case isSelf = "self"
    }

    /// The name if it is a real name, else a name built from the email's local part.
    public var displayName: String? {
        if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !name.contains("@") { return name }
        let address = (name?.contains("@") == true ? name : nil) ?? email ?? ""
        guard let local = address.split(separator: "@").first, !local.isEmpty else { return nil }
        return local
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

public struct CalendarPerson: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String?

    public init(name: String? = nil, email: String? = nil) {
        self.name = name
        self.email = email
    }
}

/// One calendar event from any source.
public struct CalendarEvent: Identifiable, Hashable, Sendable {
    /// Event descriptions are cut to this many characters.
    public static let maxDescription = 2000

    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var attendees: [CalendarAttendee]
    public var organizer: CalendarPerson?
    public var conferenceURL: URL?
    public var location: String?
    public var notes: String?

    public init(
        id: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        attendees: [CalendarAttendee] = [],
        organizer: CalendarPerson? = nil,
        conferenceURL: URL? = nil,
        location: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.attendees = attendees
        self.organizer = organizer
        self.conferenceURL = conferenceURL
        self.location = location
        self.notes = notes
    }

    /// Invitees other than the current user.
    public var others: [CalendarAttendee] { attendees.filter { $0.isSelf != true } }
    public var attendeeNames: [String] { uniqueNames(others.compactMap(\.displayName)) }
    public var attendeeEmails: [String] {
        var seen = Set<String>()
        return others.compactMap { $0.email?.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The meeting app implied by the conference link, used when no running app was detected.
    public var meetingAppName: String? { conferenceURL.flatMap(Self.meetingApp(for:)) }

    public static func meetingApp(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if matches("meet.google.com") { return "Google Meet" }
        if matches("zoom.us") { return "Zoom" }
        if matches("teams.microsoft.com") || matches("teams.live.com") { return "Microsoft Teams" }
        return nil
    }

    /// The first meeting link found in free text, for sources without a conference field.
    public static func conferenceLink(in text: String?) -> URL? {
        guard let text, !text.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).compactMap(\.url).first { meetingApp(for: $0) != nil }
    }
}

/// A source of calendar events: Apple Calendar or Google Calendar.
public protocol CalendarSource {
    func events(from start: Date, to end: Date) -> [CalendarEvent]
}

public extension CalendarSource {
    /// The event happening now (or starting within 10 minutes), preferring events with invitees.
    func currentEvent(at now: Date = Date()) -> CalendarEvent? {
        CalendarMatch.current(in: events(from: now.addingTimeInterval(-6 * 3600), to: now.addingTimeInterval(3600)), at: now)
    }

    /// Events that have not ended yet and start within the interval, in start order.
    func upcoming(within interval: TimeInterval, from now: Date = Date()) -> [CalendarEvent] {
        CalendarMatch.remaining(in: events(from: now, to: now.addingTimeInterval(interval)), at: now, until: now.addingTimeInterval(interval))
    }
}

public enum CalendarMatch {
    /// How early an event counts as current.
    public static let lead: TimeInterval = 600

    public static func current(in events: [CalendarEvent], at now: Date) -> CalendarEvent? {
        let live = events.filter { !$0.allDay && $0.start <= now.addingTimeInterval(lead) && $0.end >= now }
        return live.max { a, b in
            let aHas = !a.others.isEmpty, bHas = !b.others.isEmpty
            if aHas != bHas { return !aHas }
            return abs(a.start.timeIntervalSince(now)) > abs(b.start.timeIntervalSince(now))
        }
    }

    public static func remaining(in events: [CalendarEvent], at now: Date, until end: Date) -> [CalendarEvent] {
        events
            .filter { $0.end > now && $0.start < end }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }
}

public enum CalendarDates {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = format
        return f
    }

    /// ISO 8601 with or without fractional seconds, a local date-time, or a date (all-day).
    public static func parse(_ string: String, in zone: TimeZone) -> (date: Date, dateOnly: Bool)? {
        let s = string.trimmingCharacters(in: .whitespaces)
        if let d = withFraction.date(from: s) ?? plain.date(from: s) { return (d, false) }
        if let d = formatter("yyyy-MM-dd'T'HH:mm:ss", zone).date(from: s) ?? formatter("yyyy-MM-dd'T'HH:mm", zone).date(from: s) {
            return (d, false)
        }
        if s.count == 10, let d = formatter("yyyy-MM-dd", zone).date(from: s) { return (d, true) }
        return nil
    }
}

public struct Lossy<T: Decodable>: Decodable {
    public let value: T?
    public init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A time as a string, or Google's `{ "dateTime": …, "date": … }` object.
public struct FlexibleTime: Decodable, Sendable {
    public var text: String
    public var zone: String?

    public init(text: String, zone: String? = nil) {
        self.text = text
        self.zone = zone
    }

    private struct Object: Decodable {
        var dateTime: String?
        var date: String?
        var timeZone: String?
    }

    public init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            text = s
            return
        }
        let o = try Object(from: decoder)
        guard let t = o.dateTime ?? o.date else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No dateTime or date"))
        }
        text = t
        zone = o.timeZone
    }

    public func date(in fallback: TimeZone) -> (date: Date, dateOnly: Bool)? {
        CalendarDates.parse(text, in: zone.flatMap(TimeZone.init(identifier:)) ?? fallback)
    }
}
