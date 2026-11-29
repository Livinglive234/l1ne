import SwiftUI

/// What the PBX says someone is doing (the raw values are the L1NE_PRES_* numbers of the shared native layer).
enum Presence: Int {
    case unknown = 0, available, busy, ringing, away, offline
    var label: String {
        switch self { case .available: return "Available"; case .busy: return "On a call"; case .ringing: return "Ringing"; case .away: return "Away"; case .offline: return "Offline"; case .unknown: return "" }
    }
    var color: Color {
        switch self { case .available: return Theme.brand; case .busy, .ringing: return Theme.danger; case .away: return .orange; case .offline, .unknown: return Theme.muted }
    }
}

/// The small coloured dot for a person's status.
struct PresenceDot: View {
    let state: Presence
    var body: some View { Circle().fill(state.color).frame(width: 10, height: 10).accessibilityLabel(state.label) }
}
