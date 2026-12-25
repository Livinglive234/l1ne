import Foundation

struct CallRecord: Codable, Identifiable, Equatable {
    enum Direction: String, Codable { case outgoing, incoming, missed }
    var id = UUID()
    var date = Date()
    var peer: String              // user@domain, or what was dialled
    var accountID: UUID?
    var direction: Direction
    var duration: Int             // seconds connected
    var security: String?         // how the call was encrypted: "srtp", "dtls", "zrtp", or "zrtp-verified" (the code was compared with this person); nil when not or unknown
    var callerName: String?       // the name the caller sent (caller ID), kept so the history shows it with the number underneath
    var video: Bool?              // a video call (asked for, or answered with video); nil or false for a voice call
}

extension CallRecord {
    /// "Today | 12:37 PM", "Yesterday | 9:10 PM", "11/13 | 10:41 AM": the day and the time of the call.
    var whenText: String {
        let cal = Calendar.current
        let day = cal.isDateInToday(date) ? "Today" : cal.isDateInYesterday(date) ? "Yesterday" : date.formatted(.dateTime.month(.defaultDigits).day())
        return "\(day) | \(date.formatted(date: .omitted, time: .shortened))"
    }

    /// How the call was encrypted, in words. SRTP and DTLS-SRTP protect the audio between the phone and the PBX (point to point); ZRTP between the two phones (end to end).
    var securityDescription: String? {
        switch security {
        case "zrtp": return "Encrypted end to end (ZRTP)"
        case "zrtp-verified": return "Encrypted end to end (ZRTP), code verified"
        case "srtp": return "Encrypted point to point (SRTP)"
        case "dtls": return "Encrypted point to point (DTLS-SRTP)"
        default: return nil
        }
    }

    /// Whether this call was with the same person as `address`: the same extension or number on the same server (a missing server matches any).
    func isWith(_ address: String) -> Bool { PartyKey(peer).matches(PartyKey(address)) }
}

/// An address (`user@domain`, or just a number) taken apart once, so it can be compared with many calls. This is the one rule for "the same person": the same extension or number, with a
/// server that is the same or missing. Numbers match by their digits, and by their last ten digits when both have that many (so +1 612… finds 612…); contacts use it too.
struct PartyKey {
    let user: String, domain: String, digits: String
    init(_ address: String) {
        let t = address.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "sips:", with: "").replacingOccurrences(of: "sip:", with: "")
        let p = t.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        user = p.first ?? ""; domain = p.count > 1 ? p[1] : ""; digits = user.filter(\.isNumber)
    }
    /// Whether two digit strings are the same number: equal (both at least `minDigits` long), or equal in their last ten digits when both have that many.
    static func sameDigits(_ a: String, _ b: String, minDigits: Int = 1) -> Bool {
        guard a.count >= minDigits, b.count >= minDigits, !a.isEmpty, !b.isEmpty else { return false }
        return a == b || (a.count >= 10 && b.count >= 10 && a.suffix(10) == b.suffix(10))
    }
    func matches(_ other: PartyKey) -> Bool {
        (user == other.user || PartyKey.sameDigits(digits, other.digits)) && (domain.isEmpty || other.domain.isEmpty || domain == other.domain)
    }
}

/// Several calls in a row with the same person, of the same kind (outgoing, answered incoming or missed), each within an hour of the one before: shown as one line.
struct CallGroup: Identifiable {
    let records: [CallRecord]                    // newest first
    var first: CallRecord { records[0] }
    var id: UUID { first.id }
    var count: Int { records.count }

    /// `records` newest first. Voice and video calls are never grouped together. A call of another kind or with someone else in between starts a new group, like the iOS Phone app.
    static func group(_ records: [CallRecord], within seconds: TimeInterval = 3600) -> [CallGroup] {
        var out: [[CallRecord]] = []; var lastKey: PartyKey?
        for r in records {
            let key = PartyKey(r.peer)                                  // each address is taken apart once
            if let last = out.last?.last, last.direction == r.direction, (last.video == true) == (r.video == true), lastKey?.matches(key) == true, last.date.timeIntervalSince(r.date) <= seconds { out[out.count - 1].append(r) }
            else { out.append([r]) }
            lastKey = key
        }
        return out.map { CallGroup(records: $0) }
    }
}

/// Call history, kept only on this phone.
@MainActor
final class CallLogStore: ObservableObject {
    static let shared = CallLogStore()
    @Published private(set) var records: [CallRecord] = []

    private let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("calllog.json")
    }()

    init() {
        if let d = try? Data(contentsOf: url), let r = try? JSONDecoder().decode([CallRecord].self, from: d) { records = r }
    }

    func add(_ r: CallRecord) {
        records.insert(r, at: 0)
        if records.count > 500 { records.removeLast(records.count - 500) }
        save()
    }
    func delete(_ ids: [UUID]) { records.removeAll { ids.contains($0.id) }; save() }
    func removeAll() { records = []; save() }
    func removeAccount(_ id: UUID) { records.removeAll { $0.accountID == id }; save() }

    private func save() {
        guard let d = try? JSONEncoder().encode(records) else { return }
        try? d.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
