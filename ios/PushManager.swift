import Foundation
import Combine
import PushKit
import UserNotifications
import UIKit

/// Push for incoming calls (docs/PUSH.md). The phone gets an APNs VoIP token from PushKit; every account whose push mode is on is registered with its relay under that token and gets a
/// wake-up address and a secret for the PBX webhook or your own proxy. When a wake-up arrives, the call is shown to CallKit at once and L1ne registers again; the INVITE that follows
/// takes over the call (CallKitManager, PushWakeLedger).
///
/// PushKit only hands out a token when the app has the aps-environment entitlement, which needs the paid Apple team: see "When the Apple account exists" in docs/PUSH.md. Until then this
/// does nothing on a device, and everything above the token (relay registration, wake-up handling) is tested with a token that is fed in.
@MainActor
final class PushManager: NSObject, PKPushRegistryDelegate, ObservableObject {
    static let shared = PushManager()

    /// Per account: what the Push section of the account editor says.
    @Published private(set) var status: [UUID: String] = [:]
    /// Wake-ups handled since L1ne started (tests read this).
    @Published private(set) var wakeups = 0

    private var registry: PKPushRegistry?
    private var cancel: AnyCancellable?
    private let defaults = UserDefaults.standard

    /// This phone's VoIP push token (hex), or "" until Apple has given one.
    var token: String { defaults.string(forKey: "push.token") ?? "" }
    /// Development builds (run from Xcode, or signed with a development profile) use Apple's sandbox; App Store and TestFlight builds use production.
    static var isSandbox: Bool {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let d = try? Data(contentsOf: url) else { return false }       // App Store and TestFlight builds carry no profile
        return String(decoding: d, as: UTF8.self).range(of: #"aps-environment</key>\s*<string>development"#, options: .regularExpression) != nil
    }
    var sandbox: Bool = PushManager.isSandbox

    func start() {
        cancel = AccountStore.shared.$accounts.sink { [weak self] _ in DispatchQueue.main.async { self?.accountsChanged() } }
    }
    private var wanted: Bool { AppSettings.shared.pushEnabled && AccountStore.shared.accounts.contains { $0.pushMode != .none } }
    func settingsChanged() { accountsChanged() }
    private func accountsChanged() {
        if wanted, registry == nil { let r = PKPushRegistry(queue: .main); r.delegate = self; r.desiredPushTypes = [.voIP]; registry = r; requestAlerts() }
        else if !wanted, let r = registry { r.desiredPushTypes = []; registry = nil }
        sync()
    }

    // MARK: PushKit -> app
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated { onToken(hex) }
    }
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) { MainActor.assumeIsolated { onToken("") } }
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        MainActor.assumeIsolated { handleWake(completion: completion) }
    }

    /// The token changed (or went): every account is registered or updated with it.
    func onToken(_ hex: String) { if hex != token { defaults.set(hex, forKey: "push.token") }; sync() }

    /// The iPhone's ordinary push token, for alerts that are not calls (a message, voicemail, a missed call): Apple allows a VoIP push only for a call, so these are plain alerts with fixed
    /// generic words ("New message"), sent by the relay to this second token. Empty until the iPhone has been allowed to show notifications and Apple has answered.
    var alertToken: String { defaults.string(forKey: "push.alertToken") ?? "" }
    func onAlertToken(_ hex: String) { if hex != alertToken { defaults.set(hex, forKey: "push.alertToken") }; sync() }
    /// Asks to show alerts (the system asks the person once) and for the token. Without the aps-environment entitlement Apple answers with an error and nothing else happens.
    private func requestAlerts() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    // MARK: a wake-up
    /// A wake-up arrived. The call is reported to CallKit before anything else (a rule of iOS, or it stops delivering pushes), then L1ne registers again; the call follows as a SIP INVITE.
    func handleWake(completion: @escaping () -> Void) {
        wakeups += 1
        SipLog.shared.add("[push] wake-up")
        CallKitManager.shared.reportPushWake(completion: completion)
        SIPEngine.shared.refreshRegistrations()
    }

    // MARK: the relay
    private var inFlight = false, again = false
    /// Brings every account in line with its push mode: registered with its relay when on (and the phone has a token), removed from it when off.
    func sync() {
        if inFlight { again = true; return }
        inFlight = true
        Task { @MainActor in
            repeat { again = false; for a in AccountStore.shared.accounts { await syncOne(a) } } while again
            inFlight = false
        }
    }
    private func say(_ id: UUID, _ text: String) { status[id] = text }
    private func syncOne(_ a: Account) async {
        let store = AccountStore.shared, relay = RelayURL.relay(for: a)
        let secret = Keychain.get(a.id.uuidString + ".push") ?? ""
        if a.pushMode == .none || !AppSettings.shared.pushEnabled {          // off for this account, or for the whole app
            if !a.pushId.isEmpty { if let relay, !secret.isEmpty { try? await RelayClient.delete(relay: relay, pushId: a.pushId, secret: secret) }; forget(a) }
            say(a.id, a.pushMode == .on && !AppSettings.shared.pushEnabled ? "Push is switched off for the whole app (Settings, Push)." : ""); return
        }
        guard let relay else { say(a.id, "That is not a usable relay address."); return }
        guard !token.isEmpty else { say(a.id, "Waiting for Apple to give this iPhone a push token."); return }
        let sent = defaults.string(forKey: "push.sent." + a.id.uuidString) ?? ""
        let sentKey = token + ":" + alertToken
        let key = (Keychain.get(a.id.uuidString + ".pushkey") ?? "").trimmingCharacters(in: .whitespaces)
        if !key.isEmpty {                                                       // a PBX push key: the id and the secret are worked out from it
            guard PushKey.usable(key) else { say(a.id, "The PBX push key is too short (at least \(PushKey.minLength) characters)."); return }
            await syncDerived(a, key: key, relay: relay, secret: secret, sent: sent); return
        }
        if defaults.bool(forKey: "push.derived." + a.id.uuidString), !a.pushId.isEmpty {          // the key was taken away: the record made from it goes, and the account gets its own
            if !secret.isEmpty { try? await RelayClient.delete(relay: relay, pushId: a.pushId, secret: secret) }
            forget(a); defaults.removeObject(forKey: "push.derived." + a.id.uuidString)
            if let cur = store.account(a.id) { await syncOne(cur) }; return
        }
        do {
            if a.pushId.isEmpty || secret.isEmpty {
                let r = try await RelayClient.register(relay: relay, platform: "apns", token: token, sandbox: sandbox, alertToken: alertToken)
                Keychain.set(r.secret, for: a.id.uuidString + ".push"); defaults.set(sentKey, forKey: "push.sent." + a.id.uuidString)
                if var cur = store.account(a.id) { cur.pushId = r.pushId; store.save(cur, secret: nil) }
            } else if sent != sentKey {
                do { try await RelayClient.update(relay: relay, pushId: a.pushId, secret: secret, platform: "apns", token: token, sandbox: sandbox, alertToken: alertToken); defaults.set(sentKey, forKey: "push.sent." + a.id.uuidString) }
                catch let f as RelayClient.Failure where f.gone { forget(a); if let cur = store.account(a.id) { await syncOne(cur) }; return }      // the relay lost it (purged after 60 days): a new record
            }
            say(a.id, "Registered. A call can wake this iPhone.")
        } catch let f as RelayClient.Failure { say(a.id, f.text) } catch { say(a.id, "The relay could not be reached.") }
    }
    /// The PBX-key mode: the id and the secret come from the key and the extension, not from the relay. The PBX computes the same two values, so its one hook reaches every extension.
    private func syncDerived(_ a: Account, key: String, relay: String, secret stored: String, sent: String) async {
        let id = PushKey.pushId(key, extension: a.username), sec = PushKey.secret(key, extension: a.username), sentKey = token + ":" + alertToken
        do {
            if !a.pushId.isEmpty, a.pushId != id, !stored.isEmpty { try? await RelayClient.delete(relay: relay, pushId: a.pushId, secret: stored) }          // the key or the extension changed: the old record goes
            if a.pushId != id || stored != sec || sent != sentKey {
                try await RelayClient.registerChosen(relay: relay, platform: "apns", token: token, sandbox: sandbox, id: id, secret: sec, alertToken: alertToken)
                Keychain.set(sec, for: a.id.uuidString + ".push"); defaults.set(sentKey, forKey: "push.sent." + a.id.uuidString); defaults.set(true, forKey: "push.derived." + a.id.uuidString)
                if var cur = AccountStore.shared.account(a.id) { cur.pushId = id; AccountStore.shared.save(cur, secret: nil) }
            }
            say(a.id, "Registered. The PBX's push hook can wake this iPhone.")
        } catch let f as RelayClient.Failure { say(a.id, f.text) } catch { say(a.id, "The relay could not be reached.") }
    }
    private func forget(_ a: Account) {
        Keychain.delete(a.id.uuidString + ".push"); defaults.removeObject(forKey: "push.sent." + a.id.uuidString); defaults.removeObject(forKey: "push.derived." + a.id.uuidString)
        if var cur = AccountStore.shared.account(a.id) { cur.pushId = ""; AccountStore.shared.save(cur, secret: nil) }
    }
    /// The account is being removed: the relay forgets its record too.
    func removeAccount(_ a: Account) {
        defaults.removeObject(forKey: "push.sent." + a.id.uuidString); defaults.removeObject(forKey: "push.derived." + a.id.uuidString)
        guard !a.pushId.isEmpty, let relay = RelayURL.relay(for: a), let secret = Keychain.get(a.id.uuidString + ".push"), !secret.isEmpty else { return }
        Task { try? await RelayClient.delete(relay: relay, pushId: a.pushId, secret: secret) }
    }
    /// For the account editor: the wake-up address and the secret to put in the PBX webhook or your own proxy; nil until the account is registered.
    func wakeInfo(_ a: Account) -> (url: String, secret: String)? {
        guard let relay = RelayURL.relay(for: a), !a.pushId.isEmpty, let s = Keychain.get(a.id.uuidString + ".push"), !s.isEmpty else { return nil }
        return (RelayURL.wake(relay, a.pushId), s)
    }
}
