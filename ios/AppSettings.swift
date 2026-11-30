import Foundation
import SwiftUI

/// App-wide settings (not tied to one account). Stored in UserDefaults.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var autoRecord: Bool { didSet { d.set(autoRecord, forKey: "set.autoRecord") } }
    /// What you hear while the other phone rings (the PBX usually sends nothing, so L1ne plays it).
    @Published var ringbackTone: RingbackTone { didSet { d.set(ringbackTone.rawValue, forKey: "set.ringback") } }
    @Published var acceptEarlyMedia: Bool { didSet { d.set(acceptEarlyMedia, forKey: "set.acceptEarlyMedia") } }
    @Published var allowOutgoingEarlyMedia: Bool { didSet { d.set(allowOutgoingEarlyMedia, forKey: "set.outEarlyMedia") } }
    @Published var wifiOnly: Bool { didSet { d.set(wifiOnly, forKey: "set.wifiOnly") } }
    @Published var allowIPv6: Bool { didSet { d.set(allowIPv6, forKey: "set.allowIPv6") } }
    @Published var provisioningURL: String { didSet { d.set(provisioningURL, forKey: "set.provisioningURL") } }
    /// Codec ids ("PCMU/8000/1") in the order you want them offered, and the ones switched off.
    @Published var codecOrder: [String] { didSet { d.set(codecOrder, forKey: "set.codecOrder") } }
    @Published var codecsOff: [String] { didSet { d.set(codecsOff, forKey: "set.codecsOff") } }

    /// A Voicemail tab (off by default) and the voicemail button beside the keypad's call button (on by default).
    /// System follows the phone; Light and Dark force one.
    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var style: UIUserInterfaceStyle { self == .system ? .unspecified : (self == .light ? .light : .dark) }
    }
    @Published var appearance: Appearance { didSet { d.set(appearance.rawValue, forKey: "set.appearance"); Self.applyAppearance() } }

    /// Light / Dark / System is set on the app's windows themselves. SwiftUI's own `preferredColorScheme` only reached the screen behind a
    /// sheet, so the Settings sheet (where the choice is made) kept its old look until it was closed and reopened.
    static func applyAppearance() {
        let style = shared.appearance.style
        for scene in UIApplication.shared.connectedScenes {
            for window in (scene as? UIWindowScene)?.windows ?? [] where window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }
    }

    /// Calls also appear in the iPhone Phone app's Recents (through CallKit). On by default.
    @Published var callsInPhoneApp: Bool { didSet { d.set(callsInPhoneApp, forKey: "set.callsInPhone"); CallKitManager.shared.applySettings() } }
    /// Show whether people are free or on a call (as the PBX reports it): for your contacts (on by default) and for the people in Recents (off by default).
    @Published var presenceContacts: Bool { didSet { d.set(presenceContacts, forKey: "set.presenceContacts") } }
    @Published var presenceRecents: Bool { didSet { d.set(presenceRecents, forKey: "set.presenceRecents") } }
    /// Push for the whole app (docs/PUSH.md): on by default. With it off no account registers with the relay (records already made are removed); each account still has its own push switch, off for a new account.
    @Published var pushEnabled: Bool { didSet { d.set(pushEnabled, forKey: "set.pushEnabled"); Task { @MainActor in PushManager.shared.settingsChanged() } } }
    @Published var showVoicemailTab: Bool { didSet { d.set(showVoicemailTab, forKey: "set.vmTab") } }
    @Published var showKeypadVoicemail: Bool { didSet { d.set(showKeypadVoicemail, forKey: "set.vmKeypad") } }
    /// LATER: a notification when a new voicemail arrives. Stored but not acted on yet (it needs push, see docs/ROADMAP.md).
    @Published var voicemailNotify: Bool { didSet { d.set(voicemailNotify, forKey: "set.vmNotify") } }

    init() {
        appearance = Appearance(rawValue: d.string(forKey: "set.appearance") ?? "") ?? .system
        ringbackTone = RingbackTone(rawValue: d.string(forKey: "set.ringback") ?? "") ?? .uk
        callsInPhoneApp = d.object(forKey: "set.callsInPhone") as? Bool ?? true
        presenceContacts = d.object(forKey: "set.presenceContacts") as? Bool ?? true
        presenceRecents = d.bool(forKey: "set.presenceRecents")
        pushEnabled = d.object(forKey: "set.pushEnabled") as? Bool ?? true
        showVoicemailTab = d.bool(forKey: "set.vmTab")
        showKeypadVoicemail = d.object(forKey: "set.vmKeypad") as? Bool ?? true
        voicemailNotify = d.bool(forKey: "set.vmNotify")
        autoRecord = d.bool(forKey: "set.autoRecord")
        acceptEarlyMedia = d.bool(forKey: "set.acceptEarlyMedia")      // off by default: L1ne plays its own ringback tone
        allowOutgoingEarlyMedia = d.bool(forKey: "set.outEarlyMedia")
        wifiOnly = d.bool(forKey: "set.wifiOnly")
        allowIPv6 = d.object(forKey: "set.allowIPv6") as? Bool ?? true
        provisioningURL = d.string(forKey: "set.provisioningURL") ?? ""
        codecOrder = d.stringArray(forKey: "set.codecOrder") ?? []
        codecsOff = d.stringArray(forKey: "set.codecsOff") ?? []
    }
}
