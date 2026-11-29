import Foundation

/// The calls L1ne reported to CallKit because a push said "a call is coming", before the SIP INVITE got here (Apple requires the report at once). The INVITE that follows takes over
/// the oldest one; if none comes (the caller hung up first), the placeholder is ended. A person who answered or declined in that gap has their choice applied to the INVITE when it arrives.
struct PushWakeLedger {
    struct Pending: Equatable { var uuid: UUID; var at: Date; var answered = false; var declined = false }
    private(set) var items: [Pending] = []

    mutating func add(now: Date = Date()) -> UUID { let u = UUID(); items.append(Pending(uuid: u, at: now)); return u }
    func contains(_ u: UUID) -> Bool { items.contains { $0.uuid == u } }
    mutating func markAnswered(_ u: UUID) { if let i = items.firstIndex(where: { $0.uuid == u }) { items[i].answered = true } }
    mutating func markDeclined(_ u: UUID) { if let i = items.firstIndex(where: { $0.uuid == u }) { items[i].declined = true } }
    /// The INVITE arrived: it takes the oldest placeholder (nil when none is waiting).
    mutating func adopt() -> Pending? { items.isEmpty ? nil : items.removeFirst() }
    /// Placeholders nobody adopted within `after` seconds: returned so they can be ended.
    mutating func expire(now: Date = Date(), after: TimeInterval = 20) -> [UUID] {
        let gone = items.filter { now.timeIntervalSince($0.at) >= after }; items.removeAll { p in gone.contains { $0.uuid == p.uuid } }; return gone.map(\.uuid)
    }
}
