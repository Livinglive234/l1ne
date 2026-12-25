import SwiftUI
import AVFoundation

/// New account: the short form (username, password, domain, display name, transport, advanced). Existing account:
/// "Manage account" with everything.
struct AccountEditor: View {
    @EnvironmentObject var engine: SIPEngine
    @EnvironmentObject var store: AccountStore
    @ObservedObject private var push = PushManager.shared
    @State private var pushKey = ""
    @State private var savedPushKey = false
    private var hasPushKey: Bool { savedPushKey || !pushKey.trimmingCharacters(in: .whitespaces).isEmpty }
    @Environment(\.dismiss) private var dismiss
    @State var account: Account
    /// For a new account: hand it to the welcome screen's login check instead of saving it directly (an account the PBX won't register is never kept).
    var onSubmit: ((Account, String) -> Void)? = nil
    @State private var secret = ""
    @State private var turnSecret = ""
    @State private var confirmRemove = false
    @State private var pendingAuto: String?            // "on" or "mic": a warning to accept before the switch changes
    @State private var copied = false

    private var isNew: Bool { store.account(account.id) == nil }

    @ViewBuilder private var messagingStatus: some View {
        switch engine.messagingCheck[account.id] ?? .unknown {
        case .working: Label("Delivers texts", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.brand)
        case .notDelivered: Label("Doesn't deliver", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .checking: Text("Checking…").foregroundStyle(Theme.muted)
        case .unknown: Text(engine.messagingNote[account.id] != nil ? "Not supported" : "Not checked").foregroundStyle(Theme.muted)
        }
    }

    private func text(_ title: String, _ binding: Binding<String>, keyboard: UIKeyboardType = .default) -> some View {
        TextField(title, text: binding).plainInput(keyboard)
    }
    private var transport: Binding<Account.Transport> {
        Binding(get: { account.transport }, set: { account.changeTransport(to: $0) })
    }
    private var canLogin: Bool { !account.username.isEmpty && !secret.isEmpty && !account.domain.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        AppNavStack {
            Group { if isNew { newAccountForm } else { editForm } }
                .sheetPage(isNew ? "Use a SIP account" : (account.title.isEmpty ? "Account" : account.title))
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if !isNew { Button("Save") { save() }.disabled(account.domain.isEmpty || account.username.isEmpty) }
                    }
                }
                .confirmationDialog("Remove \(account.title)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                    Button("Remove account", role: .destructive) {
                        store.removeCompletely(account.id, engine: engine); dismiss()
                    }
                } message: { Text("Its chats and call history on this phone are deleted too.") }
                .onAppear { secret = ""; turnSecret = ""; savedPushKey = Keychain.get(account.id.uuidString + ".pushkey") != nil }
                .alert("Turn on auto answer?", isPresented: Binding(get: { pendingAuto == "on" }, set: { if !$0 && pendingAuto == "on" { pendingAuto = nil } })) {
                    Button("Turn on", role: .destructive) { account.autoAnswer = true; pendingAuto = nil }
                    Button("Cancel", role: .cancel) { pendingAuto = nil }
                } message: { Text(AutoAnswerWarning.enable) }
                .alert("Turn the microphone on for auto-answered calls?", isPresented: Binding(get: { pendingAuto == "mic" }, set: { if !$0 && pendingAuto == "mic" { pendingAuto = nil } })) {
                    Button("Turn the microphone on", role: .destructive) { account.autoAnswerMic = true; pendingAuto = nil }
                    Button("Cancel", role: .cancel) { pendingAuto = nil }
                } message: { Text(AutoAnswerWarning.microphone) }
        }
    }

    // MARK: new account: only what is needed to sign in

    private var newAccountForm: some View {
        Form {
            Section {
                text("Username / extension", $account.username)
                SecureField("Password", text: $secret)
                text("Domain (e.g. pbx.example.com)", $account.domain, keyboard: .URL)
                TextField("Display name", text: $account.displayName)
                Picker("Transport", selection: transport) {
                    ForEach(Account.Transport.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
            } footer: {
                Text("Add a port after the domain if your server doesn't use the standard one (5061 for TLS, 5060 for UDP and TCP), like pbx.example.com:5080.")
            }
            .listRowBackground(Theme.surface)
            Section("Advanced options") {
                text("Authentication ID (if different)", $account.authUser)
                text("Registrar URI", $account.registrarURI, keyboard: .URL)
                text("Outbound SIP proxy URI", $account.outboundProxy, keyboard: .URL)
            }
            .listRowBackground(Theme.surface)
            Section {
                Button { save() } label: { Text("Sign in").fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Theme.brand).foregroundStyle(Theme.onBrand)
                    .controlSize(.large).disabled(!canLogin)
            }
            .listRowBackground(Color.clear)
        }
    }

    // MARK: existing account: everything

    private var editForm: some View {
        Form {
            Section("Details") {
                if !account.username.isEmpty && !account.domain.isEmpty {
                    HStack {
                        Text("SIP address").foregroundStyle(Theme.muted)
                        Text(account.sipAddress).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer()
                        Button { UIPasteboard.general.string = account.sipAddress; copied = true } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc").foregroundStyle(Theme.brand)
                        }.buttonStyle(.plain)
                    }
                }
                TextField("Label", text: $account.label)
                TextField("Display name (shown to people you call)", text: $account.displayName)
                Picker("International prefix", selection: $account.intlPrefix) {
                    Text("No country code").tag("")
                    ForEach(Countries.all, id: \.code) { Text("\($0.name) (+\($0.code))").tag($0.code) }
                    if !account.intlPrefix.isEmpty && Countries.name(for: account.intlPrefix) == nil {
                        Text("+\(account.intlPrefix)").tag(account.intlPrefix)
                    }
                }
            }
            .listRowBackground(Theme.surface)

            Section {
                Toggle("Connected", isOn: $account.enabled)
            } footer: {
                Text(account.enabled ? "This account is online, everybody can call you." : "This account is off. Calls to it won't ring here.")
            }
            .listRowBackground(Theme.surface)

            Section("Server") {
                text("Server (e.g. pbx.example.com)", $account.domain, keyboard: .URL)
                Picker("Transport", selection: transport) {
                    ForEach(Account.Transport.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                TextField("Port", value: $account.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                text("Registrar URI (optional)", $account.registrarURI, keyboard: .URL)
                text("Outbound SIP proxy URI (optional)", $account.outboundProxy, keyboard: .URL)
                HStack {
                    Text("Expire (seconds)")
                    Spacer()
                    TextField("3600", value: $account.expires, format: .number.grouping(.never))
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                }
            }
            .listRowBackground(Theme.surface)

            Section("Sign in") {
                text("Username / extension", $account.username)
                SecureField("Secret (leave empty to keep)", text: $secret)
                text("Authentication ID (if different)", $account.authUser)
            }
            .listRowBackground(Theme.surface)

            Section {
                text("Strip prefix", $account.dialStripPrefix)
                text("Add prefix", $account.dialAddPrefix)
                text("Outside-line prefix (for example 9)", $account.outboundPrefix)
                Toggle("Format phone numbers using international prefix", isOn: $account.formatWithPrefix)
                Toggle("Replace + by 00 when formatting phone numbers", isOn: $account.plusTo00)
            } header: { Text("Dialling") } footer: {
                Text("Extensions and codes like *97 are never changed; only long phone numbers get the country code. The outside-line prefix is put in front of numbers with 10 digits (or 1 and 10 digits) only, so extensions like 7001 still dial as they are. The call history keeps the number without it.")
            }
            .listRowBackground(Theme.surface)

            Section {
                HStack {
                    Text("Server")
                    Spacer()
                    messagingStatus
                }
                Button("Check messaging") { engine.messagingNote[account.id] = nil; engine.messagingCheck[account.id] = .unknown; engine.checkMessaging(account.id) }
                    .disabled(engine.registration[account.id] != "Registered" || engine.messagingCheck[account.id] == .checking)
            } header: { Text("Messaging") } footer: {
                Text("Sends one hidden test text to this line itself and sees whether the server delivers it back. Nothing goes to anyone else and it isn't shown as a message. Some servers treat a text to an extension as a call to it, so this line may ring once.")
            }
            .listRowBackground(Theme.surface)

            Section {
                text("Voicemail number or address", $account.voicemailURI)
                Toggle("Message waiting indicator (MWI)", isOn: $account.mwiEnabled)
            } header: { Text("Voicemail") } footer: {
                Text("What to dial to reach your voicemail. PBXes differ: *97 on FreePBX, 8500 or *86 on others, or a full address like sip:voicemail@example.com. Leave it empty to hide the voicemail button. The indicator shows how many new messages the server reports.")
            }
            .listRowBackground(Theme.surface)

            Section {
                Toggle("Answer intercom calls automatically", isOn: Binding(get: { account.autoAnswer }, set: { on in
                    if on { pendingAuto = "on" } else { account.autoAnswer = false; account.autoAnswerMic = false } }))
                if account.autoAnswer {
                    Toggle("Turn my microphone on", isOn: Binding(get: { account.autoAnswerMic }, set: { on in
                        if on { pendingAuto = "mic" } else { account.autoAnswerMic = false } }))
                    TextField("Only from (extensions or numbers, separated by commas)", text: $account.autoAnswerFrom).plainInput()
                }
            } header: { Text("Auto answer") } footer: { Text(AutoAnswerWarning.footer) }
            .listRowBackground(Theme.surface)

            Section {
                Picker("Media encryption", selection: $account.media) {
                    Text("None").tag(Account.Media.none)
                    Text("SRTP").tag(Account.Media.srtpSDES)
                    Text("DTLS-SRTP").tag(Account.Media.srtpDTLS)
                    Text("ZRTP").tag(Account.Media.zrtp)
                }
                Toggle("Media encryption mandatory", isOn: $account.mediaMandatory).disabled(account.media == .none)
                if account.media == .zrtp {
                    Toggle("Allow switching a call to unencrypted", isOn: $account.zrtpAllowClear).disabled(account.mediaMandatory)
                    Toggle("Prefer the strongest algorithms", isOn: $account.zrtpStrongest)
                    Toggle("Show the code as two words", isOn: $account.zrtpWords)
                }
            } header: { Text("Media") } footer: {
                Text(account.media == .srtpSDES && account.transport != .tls
                     ? "SRTP sends its keys inside the call setup, so it only works over TLS. With UDP or TCP choose DTLS-SRTP or None."
                     : "SRTP sends its keys inside the call setup, so it needs TLS. DTLS-SRTP and ZRTP agree keys in the media path, so they also work over UDP and TCP. ZRTP needs no certificates: you compare a four-character code with the other person (or two words, with the last switch). \"Prefer the strongest algorithms\" uses X448, SHA-512 and AES-256 when the other side has them; calls are just as private without it.")
                    .foregroundStyle(account.media == .srtpSDES && account.transport != .tls ? Theme.danger : Theme.muted)
            }
            .listRowBackground(Theme.surface)

            Section {
                Toggle("Video calls", isOn: Binding(get: { account.videoEnabled && account.media != .zrtp }, set: { on in
                    account.videoEnabled = on
                    if on { AVCaptureDevice.requestAccess(for: .video) { ok in if !ok { Task { @MainActor in account.videoEnabled = false } } } } }))
                    .disabled(account.media == .zrtp)
            } header: { Text("Video") } footer: {
                Text(account.media == .zrtp ? "ZRTP protects only the sound of a call, so video is not offered on this account."
                     : "Start a video call with the video button on a person's page; other calls you place are voice only. A call you answer has video when the caller offers it. A call answered automatically never turns your camera on. If camera access is refused, turn it on in the iPhone's Settings.")
            }
            .listRowBackground(Theme.surface)

            Section {
                text("STUN / TURN server (host:port)", $account.stunServer)
                Toggle("Enable ICE", isOn: $account.iceEnabled)
                Toggle("Enable TURN", isOn: $account.turnEnabled)
                if account.turnEnabled {
                    text("TURN username", $account.turnUser)
                    SecureField("TURN password", text: $turnSecret)
                }
            } header: { Text("NAT policy") } footer: {
                Text("L1ne uses one STUN server for all accounts: the first account that sets one.")
            }
            .listRowBackground(Theme.surface)

            Section {
                Toggle("Wake this iPhone for calls", isOn: Binding(get: { account.pushMode == .on }, set: { account.pushMode = $0 ? .on : .none }))
                if account.pushMode == .on && !AppSettings.shared.pushEnabled { Text("Push is switched off for the whole app (Settings, Push), so this does nothing for now.").font(.footnote).foregroundStyle(Theme.muted) }
                if account.pushMode == .on {
                    SecureField(savedPushKey ? "PBX push key (saved: type to change)" : "PBX push key (from your PBX; may come with the setup link)", text: $pushKey)
                    if savedPushKey { Button("Remove the saved PBX push key", role: .destructive) { Keychain.delete(account.id.uuidString + ".pushkey"); pushKey = ""; savedPushKey = false; push.sync() } }
                    if let st = push.status[account.id], !st.isEmpty { Text(st).font(.footnote).foregroundStyle(st.hasPrefix("Registered") ? Theme.brand : Theme.muted) }
                    if !hasPushKey, let w = push.wakeInfo(store.account(account.id) ?? account) {
                        Button("Copy the wake-up address") { UIPasteboard.general.string = w.url }
                        Button("Copy the secret") { UIPasteboard.general.string = w.secret }
                    }
                }
            } header: { Text("Push") } footer: {
                Text(account.pushMode == .none
                     ? "Off. Calls only arrive while L1ne is open. With push, a locked iPhone is woken for a call."
                     : (hasPushKey ? "Your PBX has one push key and one hook for every extension (docs/PUSH.md). This iPhone's wake-up address and secret are worked out from the key and the extension number, so nothing is copied per extension. "
                                   : "With a PBX push key (from the person who runs your PBX; a setup link can carry it) nothing else is needed. Without one, copy the wake-up address and the secret into a hook on your PBX or your own proxy. ")
                     + "Calls wake this iPhone through \(RelayURL.defaultRelay.replacingOccurrences(of: "https://", with: "")), the only server that can push to this app. It only ever sees a push token and a random call id: no caller, no number, no server name. Turning push off removes this account from the relay at once.")
            }
            .listRowBackground(Theme.surface)

            Section {
                Button("Remove account", role: .destructive) { confirmRemove = true }
            }
            .listRowBackground(Theme.surface)
        }
    }

    private func save() {
        if isNew { account.finishNewAccount() }
        if let cur = store.account(account.id) { account.pushId = cur.pushId }         // the relay's id for this account is not the editor's to change (it was set after the editor opened)
        if isNew, let onSubmit { onSubmit(account, secret); dismiss(); return }
        if !pushKey.trimmingCharacters(in: .whitespaces).isEmpty { Keychain.set(pushKey.trimmingCharacters(in: .whitespaces), for: account.id.uuidString + ".pushkey") }         // before the save: the save starts the registration, which reads it
        store.save(account, secret: secret.isEmpty ? nil : secret, turnSecret: turnSecret.isEmpty ? nil : turnSecret)
        engine.register(account, secret: store.secret(account.id))
        dismiss()
    }
}
