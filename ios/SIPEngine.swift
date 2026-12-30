import Foundation
import Combine
import AVFoundation
import CPJSIP

/// Thin Swift wrapper over the pjsua C API. All calls happen on the main thread (the thread that created pjsua,
/// so it is already registered with pjlib); pjsua's own threads only hop to main inside the callbacks below.
@MainActor
final class SIPEngine: ObservableObject {
    static let shared = SIPEngine()

    struct CallInfo: Identifiable, Equatable {
        let id: Int32
        var remote: String
        var state: String
        var incoming: Bool
        var connected: Bool
        var since: Date?
        var accountID: UUID?
        var address = ""              // user@domain of the other side
        var waiting = false           // an outgoing call that has been placed and not answered yet: dialling or ringing
        var video = false
    }

    enum CallSecurity { case srtp, dtls, zrtp, none, unknown }

    /// ZRTP of a call: state 0 negotiating, 1 secure, 2 failed; the code to read out loud; whether it differs from earlier calls with this person.
    struct ZrtpState: Equatable { var state: Int; var code: String; var cacheMismatch: Bool; var knownBefore: Bool; var verified: Bool; var canGoClear = false; var clearState = 0; var clearedByUs = false; var failure = 0 }
    @Published var zrtp: [Int32: ZrtpState] = [:]
    /// A one-off message to show over whatever screen is up (a call that ended, and why). Clears itself.
    @Published var notice: String?
    func showNotice(_ text: String) {
        notice = text
        Task { @MainActor [weak self] in try? await Task.sleep(nanoseconds: 9_000_000_000); if self?.notice == text { self?.notice = nil } }
    }

    struct Codec: Identifiable, Equatable {
        var id: String            // "PCMU/8000/1"
        var name: String          // "PCMU"
        var rate: Int
        var channels: Int
        var detail: String { "\(rate) Hz (\(channels == 2 ? "Stereo" : "Mono"))" }
    }

    @Published var registration: [UUID: String] = [:]   // account id -> "Registered" / "Failed 403 ..."
    @Published var calls: [CallInfo] = []
    @Published var cameraOff: Set<Int32> = []          // video calls whose own camera you turned off
    private var videoCalls: Set<Int32> = []             // calls that had video, for the call history
    @Published var cameraFlips = 0                      // the preview view is made again after a camera switch
    func addVideo(_ id: Int32) {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else { showNotice("Allow L1ne to use the camera in Settings"); return }
            l1ne_video_add(id)
        }
    }
    func flipCamera(_ id: Int32) { l1ne_video_flip(id); cameraFlips += 1 }
    /// Whether this call may get video added: its account has video on, and it has none yet.
    func canAddVideo(_ c: CallInfo) -> Bool {
        var ci = pjsua_call_info()
        return c.connected && !c.video && !held.contains(c.id) && !conference.contains(c.id) && pjsua_call_get_info(c.id, &ci) == 0 && l1ne_video_allowed(ci.acc_id) != 0
    }
    func toggleCamera(_ id: Int32) {
        let off = !cameraOff.contains(id)
        l1ne_video_camera(id, off ? 0 : 1)
        if off { cameraOff.insert(id) } else { cameraOff.remove(id) }
    }
    /// Per account: why texting isn't available on that server (set when it refuses a MESSAGE).
    /// What the hidden self-text showed about an account's server.
    enum MessagingCheck: Equatable {
        case unknown, checking
        case working                      // the test text came back to us: the server routes texts
        case notDelivered                 // the server took it but never delivered it back
    }
    /// Accounts that have received a text from someone at some point: texts do reach them, whatever the self-test says. Remembered across launches.
    private var receivedTexts: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "messaging.received") ?? [])
    @Published var messagingCheck: [UUID: MessagingCheck] = {
        let received = Set(UserDefaults.standard.stringArray(forKey: "messaging.received") ?? [])
        return Dictionary(uniqueKeysWithValues: received.compactMap { UUID(uuidString: $0) }.map { ($0, MessagingCheck.working) })
    }()
    private var probeTags: [Int: UUID] = [:]                 // pjsua send tag -> account, for the test text
    private var probeTokens: [UUID: String] = [:]            // account -> the tag carried in the test text
    private static let probePrefix = "L1NE-CHECK:"

    /// Accounts whose server answered a text with "not supported" (405/501/415). Remembered across launches, and cleared
    /// as soon as a text goes through.
    @Published var messagingNote: [UUID: String] = {
        let d = UserDefaults.standard.dictionary(forKey: "messaging.unsupported") as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: d.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }() {
        didSet { UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: messagingNote.map { ($0.key.uuidString, $0.value) }), forKey: "messaging.unsupported") }
    }
    /// New voicemail messages per account (from the message-waiting indicator).
    @Published var voicemail: [UUID: Int] = [:]
    @Published var recording: Set<Int32> = []
    @Published var transferNote: [Int32: String] = [:]          // what the call screen says about a transfer in progress, or one that failed
    /// Attended transfers: the call placed to ask the new person (key) and the call it was placed from, which is on hold (value).
    @Published var consults: [Int32: Int32] = [:]
    @Published var muted: Set<Int32> = []
    @Published var held: Set<Int32> = []
    @Published var speaker = false

    /// Where the call's audio goes right now, and which Bluetooth devices (AirPods, a car, a headset) are connected, for the call screen.
    struct AudioRoute: Equatable {
        enum Kind { case phone, speaker, bluetooth, headphones, other }
        var kind = Kind.phone
        var output = ""                    // the name of the device in use
        var bluetooth: [String] = []       // names of the connected Bluetooth devices that can carry a call
    }
    @Published var route = AudioRoute()

    func refreshAudioRoute() {
        let s = AVAudioSession.sharedInstance()
        let out = s.currentRoute.outputs.first
        var r = AudioRoute(); r.output = out?.portName ?? ""
        switch out?.portType {
        case .some(.builtInSpeaker): r.kind = .speaker
        case .some(.bluetoothHFP), .some(.bluetoothA2DP), .some(.bluetoothLE): r.kind = .bluetooth
        case .some(.headphones), .some(.usbAudio): r.kind = .headphones
        case .some(.builtInReceiver), .none: r.kind = .phone
        default: r.kind = .other
        }
        r.bluetooth = (s.availableInputs ?? []).filter { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }.map(\.portName)
        if route != r { route = r }
    }

    /// Moves the call to one named Bluetooth device.
    func selectBluetooth(_ name: String) {
        let s = AVAudioSession.sharedInstance()
        speaker = false
        try? s.overrideOutputAudioPort(.none)
        if let p = (s.availableInputs ?? []).first(where: { $0.portName == name }) { try? s.setPreferredInput(p) }
        refreshAudioRoute()
    }

    /// Back to the phone's own earpiece and microphone.
    func selectPhone() {
        let s = AVAudioSession.sharedInstance()
        speaker = false
        try? s.overrideOutputAudioPort(.none)
        try? s.setPreferredInput((s.availableInputs ?? []).first { $0.portType == .builtInMic })
        refreshAudioRoute()
    }

    func selectSpeaker() {
        speaker = true
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker)
        refreshAudioRoute()
    }
    /// The call shown on the call screen (others are on hold or ringing).
    @Published var currentCallID: Int32?
    @Published var encryption: [Int32: CallSecurity] = [:]
    @Published var quality: [Int32: Int] = [:]          // 1 (poor) ... 5 (excellent), from RTCP loss, jitter and delay
    @Published var qualityNumbers: [Int32: QualityNumbers] = [:]   // the raw figures behind that score, shown when you tap the indicator
    struct QualityNumbers: Equatable { var lossPercent: Double; var jitterMs: Double; var roundTripMs: Double }
    private var statsTask: Task<Void, Never>?
    // Calls that were still ringing when the network changed are redialled once: the request they were waiting on went out
    // over the old connection, which is gone after the switch.
    private var outgoingTargets: [Int32: (number: String, account: UUID, attempt: Int, video: Bool)] = [:]
    private var userEnded: Set<Int32> = []
    private var unansweredAtNetworkChange: Set<Int32> = []

    var currentCall: CallInfo? { calls.first { $0.id == currentCallID } ?? calls.first }

    private var sendTags: [Int: (ThreadTarget, UUID)] = [:]
    private var nextTag = 1

    private var started = false
    private var tlsTransport: pjsua_transport_id = -1
    private var pjAccounts: [UUID: pjsua_acc_id] = [:]
    private var accountForPJ: [pjsua_acc_id: UUID] = [:]
    private var recorders: [Int32: pjsua_recorder_id] = [:]
    private var caPath: UnsafeMutablePointer<CChar>?
    private var cfgPool: UnsafeMutablePointer<pj_pool_t>?

    // MARK: lifecycle

    func start() {
        guard !started else { return }
        guard pjsua_create() == 0 else { return }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var cacheURL = support.appendingPathComponent("zrtp.cache")
        l1ne_zrtp_init(cacheURL.path, { _, call, info in                       // the secrets kept from earlier calls: never backed up
            guard let i = info?.pointee else { return }
            let code = withUnsafePointer(to: i.sas) { $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: i.sas)) { String(cString: $0) } }
            let z = ZrtpState(state: Int(i.state), code: code, cacheMismatch: i.cache_mismatch != 0, knownBefore: i.known_before != 0, verified: i.verified != 0, canGoClear: i.can_go_clear != 0, clearState: Int(i.clear_state), clearedByUs: i.cleared_by_us != 0, failure: Int(i.failure))
            Task { @MainActor in SIPEngine.shared.zrtpChanged(call: Int32(call), z) }
        }, nil)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try? cacheURL.setResourceValues(values)

        var cfg = pjsua_config()
        pjsua_config_default(&cfg)
        cfg.max_calls = 4
        cfg.cb.on_incoming_call = { acc, call, rdata in
            let auto = l1ne_invite_auto_answer(rdata) != 0 && l1ne_invite_from_registrar(acc, rdata) != 0   // asks to be answered by itself, and came from this account's own server (caller ID can be faked)
            Task { @MainActor in SIPEngine.shared.incoming(call: call, autoAnswerAsked: auto) }
        }
        cfg.cb.on_call_state = { call, _ in
            // The call id is invalid once this callback returns, so read the info now.
            var ci = pjsua_call_info()
            guard pjsua_call_get_info(call, &ci) == 0 else { return }
            Task { @MainActor in SIPEngine.shared.refresh(call: call, incoming: nil, info: ci) }
        }
        cfg.cb.on_call_media_state = { call in
            l1ne_zrtp_check_media(call)
            Task { @MainActor in SIPEngine.shared.mediaChanged(call: call) }
        }
        cfg.cb.on_buddy_state = l1ne_presence_on_buddy_state
        cfg.cb.on_reg_state2 = l1ne_autoanswer_on_reg_state2
        cfg.cb.on_reg_state = { acc in
            Task { @MainActor in SIPEngine.shared.regChanged(acc: acc) }
        }
        cfg.cb.on_mwi_info = { acc, info in
            guard let info, let n = mwiNewCount(info.pointee.rdata) else { return }
            Task { @MainActor in SIPEngine.shared.mwiChanged(acc: acc, new: n) }
        }
        cfg.cb.on_pager2 = { _, from, _, _, mime, body, _, acc in
            guard let from, let mime, let body, str(mime.pointee).lowercased().hasPrefix("text/plain") else { return }
            let f = str(from.pointee), text = str(body.pointee)
            Task { @MainActor in SIPEngine.shared.received(from: f, text: text, acc: acc) }
        }
        cfg.cb.on_create_media_transport = l1ne_zrtp_on_create_media_transport
        cfg.cb.on_call_rx_offer = l1ne_video_on_rx_offer
        cfg.cb.on_call_transfer_status = { call, status, text, final, _ in       // how a transfer you asked for is going: the other side reports it as it goes
            let code = Int(status), why = text.map { str($0.pointee) } ?? "", done = final != 0
            Task { @MainActor in SIPEngine.shared.transferProgress(call: call, code: code, reason: why, final: done) }
        }
        cfg.cb.on_pager_status2 = { _, _, _, userData, status, reason, _, _, acc in
            let tag = Int(bitPattern: userData), code = Int(status.rawValue), why = reason.map { str($0.pointee) } ?? ""
            Task { @MainActor in SIPEngine.shared.sendResult(tag: tag, code: code, reason: why, acc: acc) }
        }

        var log = pjsua_logging_config()
        pjsua_logging_config_default(&log)
        log.level = 5                      // includes every SIP message sent and received
        log.console_level = 5              // PJSIP hands the callback only what is at or below this
        log.cb = { level, data, len in     // the in-app SIP log (Settings, Help); replaces PJSIP's own console output
            guard let data, len > 0 else { return }
            let line = String(decoding: UnsafeRawBufferPointer(start: data, count: Int(len)), as: UTF8.self)
            SipLog.shared.add(line)
            if level <= 3 { print(line, terminator: "") }          // what the Xcode console showed before
        }
        var media = pjsua_media_config()
        pjsua_media_config_default(&media)
        media.snd_auto_close_time = 5

        guard pjsua_init(&cfg, &log, &media) == 0 else { return }
        _ = l1ne_inbound_filter_register()          // requests outside a call only from a registered account's server
        l1ne_opus_setup()                                  // Opus: wideband and mono, like the audio path
        l1ne_presence_set_listener { uri, state in
            guard let uri else { return }
            let u = String(cString: uri), s = Int(state)
            Task { @MainActor in SIPEngine.shared.presenceChanged(uri: u, state: s) }
        }
        applyDNS()                                         // the phone's DNS servers, so SIP names are looked up with SRV records

        // Transports. TLS verifies the server against the CA bundle shipped in the app (OpenSSL has no access to the
        // iPhone's own trust store). UDP and TCP exist so accounts can use them; IPv6 only if allowed.
        var t = pjsua_transport_config()
        pjsua_transport_config_default(&t)
        t.tls_setting.verify_server = 1
        var caFile = Bundle.main.path(forResource: "cacert", ofType: "pem")
        #if DEBUG
        if let extra = ProcessInfo.processInfo.environment["L1NE_CA_FILE"] { caFile = extra }   // tests/mock uses its own CA
        #endif
        if let path = caFile {
            caPath = strdup(path)
            t.tls_setting.ca_list_file = pj_str_t(ptr: caPath, slen: pj_ssize_t(strlen(path)))
        }
        guard pjsua_transport_create(PJSIP_TRANSPORT_TLS, &t, &tlsTransport) == 0 else { return }
        var other = pjsua_transport_config(); pjsua_transport_config_default(&other)
        var id: pjsua_transport_id = -1
        _ = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &other, &id)
        _ = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &other, &id)
        if AppSettings.shared.allowIPv6 {
            _ = pjsua_transport_create(PJSIP_TRANSPORT_TLS6, &t, &id)
            _ = pjsua_transport_create(PJSIP_TRANSPORT_UDP6, &other, &id)
            _ = pjsua_transport_create(PJSIP_TRANSPORT_TCP6, &other, &id)
        }

        cfgPool = pjsua_pool_create("l1ne-cfg", 2048, 2048)
        guard pjsua_start() == 0 else { return }
        contactsWatcher = Publishers.MergeMany(ContactsStore.shared.$contacts.map { _ in () }.eraseToAnyPublisher(), CallLogStore.shared.$records.map { _ in () }.eraseToAnyPublisher(),
                                               AppSettings.shared.$presenceContacts.map { _ in () }.eraseToAnyPublisher(), AppSettings.shared.$presenceRecents.map { _ in () }.eraseToAnyPublisher())
            .sink { [weak self] in DispatchQueue.main.async { self?.syncPresence() } }          // follows the contacts, the recent calls and the two switches
        _ = pjsua_set_no_snd_dev()      // the sound device opens only once CallKit has activated the audio session
        started = true
        applyCodecs()
        NetworkMonitor.shared.onChange = { SIPEngine.shared.networkChanged() }
    }

    static var version: String { String(cString: pj_get_version()) }

    // MARK: accounts

    func register(_ account: Account, secret: String) {
        start()
        guard started else { return }
        unregister(account.id)

        guard account.enabled else { registration[account.id] = "Off"; return }
        if AppSettings.shared.wifiOnly && !NetworkMonitor.shared.onWiFi {
            registration[account.id] = "Waiting for Wi-Fi"
            return
        }

        let cs = CStrings()
        var ac = pjsua_acc_config()
        pjsua_acc_config_default(&ac)

        let name = account.displayName.replacingOccurrences(of: "\"", with: "")
        ac.id = cs.make(name.isEmpty ? "sip:\(account.username)@\(account.domain)" : "\"\(name)\" <sip:\(account.username)@\(account.domain)>")
        let registrar = account.registrarURI.isEmpty ? account.serverURI : account.registrarURI
        ac.reg_uri = cs.make(registrar)
        // Send everything (calls, texts, the voicemail subscription) through the server over the account's own
        // transport. Without a route PJSIP would resolve the domain and use plain UDP 5060, which a TLS-only PBX never sees.
        var route = account.outboundProxy.isEmpty ? registrar : account.outboundProxy
        if !route.contains(";lr") { route += ";lr" }
        ac.proxy_cnt = 1
        ac.proxy.0 = cs.make(route)
        ac.reg_timeout = UInt32(max(60, account.expires))
        ac.reg_retry_interval = 30
        ac.mwi_enabled = account.mwiEnabled ? 1 : 0
        ac.rtp_cfg.port = 0

        ac.cred_count = 1
        ac.cred_info.0.realm = cs.make("*")
        ac.cred_info.0.scheme = cs.make("digest")
        ac.cred_info.0.username = cs.make(account.authUser.isEmpty ? account.username : account.authUser)
        ac.cred_info.0.data_type = Int32(PJSIP_CRED_DATA_PLAIN_PASSWD.rawValue)
        ac.cred_info.0.data = cs.make(secret)

        // Media encryption: none, SDES (keys in SDP, so only over TLS) or DTLS-SRTP (keys negotiated in the media path)
        switch account.media {
        case .none, .zrtp:
            ac.use_srtp = PJMEDIA_SRTP_DISABLED          // ZRTP keys the media itself (native/zrtp); PJSIP's SRTP stays off
        case .srtpSDES:
            ac.use_srtp = account.mediaMandatory ? PJMEDIA_SRTP_MANDATORY : PJMEDIA_SRTP_OPTIONAL
            ac.srtp_secure_signaling = account.transport == .tls ? 1 : 0
            ac.srtp_opt.keying_count = 1
            ac.srtp_opt.keying.0 = PJMEDIA_SRTP_KEYING_SDES
        case .srtpDTLS:
            ac.use_srtp = account.mediaMandatory ? PJMEDIA_SRTP_MANDATORY : PJMEDIA_SRTP_OPTIONAL
            ac.srtp_secure_signaling = 0
            ac.srtp_opt.keying_count = 1
            ac.srtp_opt.keying.0 = PJMEDIA_SRTP_KEYING_DTLS_SRTP
        }

        // IPv6
        let v6: pjsua_ipv6_use = AppSettings.shared.allowIPv6 ? PJSUA_IPV6_ENABLED_PREFER_IPV4 : PJSUA_IPV6_DISABLED
        ac.ipv6_sip_use = v6
        ac.ipv6_media_use = v6

        // NAT traversal. pjsua has one list of STUN servers for the whole app: the first account that sets one wins. An account that
        // doesn't use STUN must say so itself, or it would use the other account's server for the addresses in its calls.
        if !account.stunServer.isEmpty && (account.iceEnabled || account.turnEnabled) {
            var srv = cs.make(account.stunServer)
            _ = pjsua_update_stun_servers(1, &srv, 0)
        } else {
            ac.media_stun_use = PJSUA_STUN_USE_DISABLED
        }
        var mc = pjsua_media_config(); pjsua_media_config_default(&mc)
        if account.iceEnabled {
            ac.ice_cfg_use = PJSUA_ICE_CONFIG_USE_CUSTOM
            pjsua_ice_config_from_media_config(cfgPool, &ac.ice_cfg, &mc)
            ac.ice_cfg.enable_ice = 1
        }
        if account.turnEnabled, !account.stunServer.isEmpty {
            ac.turn_cfg_use = PJSUA_TURN_CONFIG_USE_CUSTOM
            pjsua_turn_config_from_media_config(cfgPool, &ac.turn_cfg, &mc)
            ac.turn_cfg.enable_turn = 1
            ac.turn_cfg.turn_server = cs.make(account.stunServer)
            ac.turn_cfg.turn_auth_cred.type = PJ_STUN_AUTH_CRED_STATIC
            ac.turn_cfg.turn_auth_cred.data.static_cred.realm = cs.make("*")
            ac.turn_cfg.turn_auth_cred.data.static_cred.username = cs.make(account.turnUser)
            ac.turn_cfg.turn_auth_cred.data.static_cred.data_type = PJ_STUN_PASSWD_PLAIN
            ac.turn_cfg.turn_auth_cred.data.static_cred.data = cs.make(AccountStore.shared.turnSecret(account.id))
        }

        let video = account.videoEnabled && account.media != .zrtp && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        l1ne_video_account_config(&ac, video ? 1 : 0)
        var accID: pjsua_acc_id = -1
        let status = pjsua_acc_add(&ac, 1, &accID)
        if status != 0 { registration[account.id] = "Could not add account: \(Self.errorText(status))"; return }
        pjAccounts[account.id] = accID
        l1ne_video_set_account(accID, video ? 1 : 0)
        accountForPJ[accID] = account.id
        l1ne_zrtp_set_account_mode(accID, account.media == .zrtp ? (account.mediaMandatory ? 2 : 1) : 0)
        let zrtp = account.media == .zrtp
        l1ne_zrtp_set_account_options(accID, Int32((account.zrtpAllowClear && zrtp && !account.mediaMandatory ? 2 : 0) | (account.zrtpStrongest && zrtp ? 4 : 0) | (account.zrtpWords && zrtp ? 8 : 0)))
        registration[account.id] = "Registering…"
    }

    fileprivate func zrtpChanged(call: Int32, _ z: ZrtpState) {
        zrtp[call] = z
        if z.state == 3 { encryption[call] = CallSecurity.none }          // switched to unencrypted: the screen says so at once, not at the next statistics round
        let account = calls.first { $0.id == call }?.accountID.flatMap { AccountStore.shared.account($0) }
        if z.state == 2, account?.media == .zrtp, account?.mediaMandatory == true {
            showNotice("The call was ended: the other side doesn't support ZRTP, or the PBX in between doesn't pass it on, and this account requires it.")
            hangup(call)
        }          // required, and the other side has none (or it was refused): nothing was sent in the clear
    }

    /// Switch a ZRTP call to unencrypted on purpose (only when the other side has said it accepts that).
    @discardableResult func goUnencrypted(_ call: Int32) -> Bool { l1ne_zrtp_call_go_clear(call) != 0 }
    /// The other side switched the call to unencrypted: carry on without encryption. (Hanging up is the other choice.)
    func continueUnencrypted(_ call: Int32) { l1ne_zrtp_call_resume_clear(call); if var z = zrtp[call] { z.clearState = 2; zrtp[call] = z } }

    /// The user compared the code with the other person: it matched, or it did not (then this person's saved secret is dropped).
    func zrtpVerified(_ call: Int32, matched: Bool) {
        l1ne_zrtp_call_verified(call, matched ? 1 : 0)
        if var z = zrtp[call] { z.verified = matched; z.cacheMismatch = false; zrtp[call] = z }
    }

    func unregister(_ id: UUID) {
        guard let pj = pjAccounts.removeValue(forKey: id) else { return }
        // PJSIP can crash if an account is deleted while one of its calls is still setting up its media (ICE). Those calls are hung up first and the
        // account is deleted the moment the last of them is gone (see callEnded), or after three seconds at the latest. Calls already answered do not wait.
        let connecting = Set(calls.filter { $0.accountID == id && !$0.connected }.map(\.id))
        accountForPJ[pj] = nil
        registration[id] = nil
        voicemail[id] = nil
        guard !connecting.isEmpty else { pjsua_acc_del(pj); return }
        pendingDeletes.append((pj, connecting))
        for c in connecting { hangup(c) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, let i = self.pendingDeletes.firstIndex(where: { $0.pj == pj }) else { return }
            self.pendingDeletes.remove(at: i); pjsua_acc_del(pj)
        }
    }

    private var pendingDeletes: [(pj: pjsua_acc_id, waiting: Set<Int32>)] = []

    /// A call is gone: accounts waiting for it can be deleted now.
    private func callEnded(_ call: Int32) {
        for i in pendingDeletes.indices.reversed() {
            pendingDeletes[i].waiting.remove(call)
            if pendingDeletes[i].waiting.isEmpty { let pj = pendingDeletes.remove(at: i).pj; pjsua_acc_del(pj) }
        }
    }

    /// Re-applies every account (after the Wi-Fi rule, IPv6 or a settings change).
    func reregisterAll() {
        let store = AccountStore.shared
        for a in store.accounts { register(a, secret: store.secret(a.id)) }
    }

    /// Pull to refresh on the accounts screen: asks every switched-on account's server to register again, without touching calls in progress; an account that never got into PJSIP is added now.
    func refreshRegistrations() {
        guard started else { return }
        let store = AccountStore.shared
        for a in store.accounts where a.enabled {
            if let pj = pjAccounts[a.id] { registration[a.id] = "Registering…"; _ = pjsua_acc_set_registration(pj, 1) }
            else { register(a, secret: store.secret(a.id)) }
        }
    }

    /// DNS servers for SIP name lookups (A, AAAA and SRV): the phone's own.
    func applyDNS() {
        var buf = [CChar](repeating: 0, count: 256)
        _ = l1ne_dns_system(&buf, buf.count)
        _ = l1ne_dns_set(String(cString: buf))
    }

    func networkChanged() {
        guard started else { return }
        applyDNS()
        l1ne_presence_resubscribe()
        unansweredAtNetworkChange = Set(calls.filter { !$0.connected && !$0.incoming }.map(\.id))
        if AppSettings.shared.wifiOnly { reregisterAll(); return }
        var p = pjsua_ip_change_param()
        pjsua_ip_change_param_default(&p)
        _ = pjsua_handle_ip_change(&p)
    }

    private func regChanged(acc: pjsua_acc_id) {
        guard let id = accountForPJ[acc] else { return }
        var info = pjsua_acc_info()
        guard pjsua_acc_get_info(acc, &info) == 0 else { return }
        let code = Int(info.status.rawValue)
        let text = str(info.status_text)
        registration[id] = (code >= 200 && code < 300 && info.expires > 0) ? "Registered" : "\(code) \(text)"
        if registration[id] == "Registered" { l1ne_presence_resubscribe() }          // the PBX can be asked for statuses now
    }

    // MARK: presence (the status of the contacts you chose to watch, as the PBX reports it)

    /// "user@domain" (lowercase) -> what they are doing.
    @Published var presence: [String: Presence] = [:]
    private var watching: Set<String> = []
    private var contactsWatcher: AnyCancellable?
    /// Watches the people the two Presence switches cover (contacts, and the people in Recents), and stops for the others.
    func syncPresence() {
        guard started else { return }
        let s = AppSettings.shared
        var addresses: [String] = []
        if s.presenceContacts { addresses += ContactsStore.shared.contacts.map(\.address) }
        if s.presenceRecents { addresses += CallLogStore.shared.records.prefix(100).map(\.peer) }       // the newest hundred calls: each person watched is one subscription on the PBX
        let want = Set(addresses.filter { $0.contains("@") }.map { $0.lowercased() })
        for a in want.subtracting(watching) { _ = l1ne_presence_watch("sip:" + a) }
        for a in watching.subtracting(want) { l1ne_presence_unwatch("sip:" + a); presence[a] = nil }
        watching = want
    }
    fileprivate func presenceChanged(uri: String, state: Int) {
        let key = uri.lowercased().replacingOccurrences(of: "sip:", with: "")
        if watching.contains(key) { presence[key] = Presence(rawValue: state) ?? .unknown }
    }

    /// Only when you ask (Check messaging on the account page): sends one hidden text to the account's own address. A server
    /// that routes texts hands it back to this registration; one that takes it and drops it does not. The test text never shows
    /// up in any conversation. It is never sent automatically: some servers treat a text to an extension as a call to it, which
    /// rings that line.
    func checkMessaging(_ id: UUID) {
        guard let acc = pjAccounts[id], let a = AccountStore.shared.account(id), registration[id] == "Registered" else { return }
        if messagingCheck[id] == .checking { return }
        let token = UUID().uuidString
        probeTokens[id] = token
        messagingCheck[id] = .checking
        let tag = nextTag; nextTag += 1
        probeTags[tag] = id
        let cs = CStrings()
        var to = cs.make("sip:\(a.username)@\(a.domain)"), mime = cs.make("text/plain"), content = cs.make(Self.probePrefix + token)
        let st = pjsua_im_send(acc, &to, &mime, &content, nil, UnsafeMutableRawPointer(bitPattern: tag))
        if st != 0 {
            probeTags[tag] = nil; messagingCheck[id] = .unknown; return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, self.probeTokens[id] == token, self.messagingCheck[id] == .checking else { return }
            self.messagingCheck[id] = self.receivedTexts.contains(id.uuidString) ? .working : .notDelivered
        }
    }

    private func mwiChanged(acc: pjsua_acc_id, new: Int) {
        guard let id = accountForPJ[acc] else { return }
        let old = voicemail[id] ?? 0
        voicemail[id] = new
    }

    // MARK: codecs

    /// The codecs this build offers, in your order, with the ones you switched off at the end of the list.
    func availableCodecs() -> [Codec] {
        start()
        var infos = [pjsua_codec_info](repeating: pjsua_codec_info(), count: 32)
        var count = UInt32(infos.count)
        guard pjsua_enum_codecs(&infos, &count) == 0 else { return [] }
        var all: [Codec] = infos.prefix(Int(count)).compactMap { i in
            let id = str(i.codec_id)
            let p = id.split(separator: "/").map(String.init)
            guard p.count >= 1 else { return nil }
            return Codec(id: id, name: p[0], rate: Int(p.count > 1 ? p[1] : "") ?? 8000, channels: Int(p.count > 2 ? p[2] : "") ?? 1)
        }
        let order = AppSettings.shared.codecOrder
        // a codec you have not placed yet goes after the ones you have, except Opus (HD voice), which comes first until you move it
        func rank(_ c: Codec) -> Int { order.firstIndex(of: c.id) ?? (c.name.lowercased() == "opus" ? -1 : Int.max) }
        all.sort { rank($0) < rank($1) }
        return all
    }

    /// Pushes your codec order and on/off choices into pjsua (priority 0 = off).
    func applyCodecs() {
        guard started else { return }
        let off = Set(AppSettings.shared.codecsOff)
        var priority = 250
        for c in availableCodecs() {
            let cs = CStrings()
            var id = cs.make(c.id)
            if off.contains(c.id) { _ = pjsua_codec_set_priority(&id, 0) } else { _ = pjsua_codec_set_priority(&id, pj_uint8_t(max(1, priority))); priority -= 5 }
        }
    }

    // MARK: calls

    @discardableResult
    func call(_ number: String, from account: UUID, attempt: Int = 0, video: Bool = false) -> Bool {
        guard let acc = pjAccounts[account], let a = AccountStore.shared.account(account) else { return false }
        let digits = number.trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty else { return false }
        configureAudioSession()
        let uri = a.dialURI(digits)
        var callID: pjsua_call_id = -1
        let cs = CStrings()
        var u = cs.make(uri)
        var setting = pjsua_call_setting()
        pjsua_call_setting_default(&setting)
        setting.txt_cnt = 0                       // audio only: no real-time-text stream in the offer
        l1ne_video_call_setting(acc, &setting, video ? 1 : 0)
        holdOthers()                              // a new call puts the active one on hold
        let st = pjsua_call_make_call(acc, &u, &setting, nil, nil, &callID)
        let ok = st == 0
        if !ok { SipLog.shared.add("[call] could not place a \(video ? "video" : "voice") call: \(Self.errorText(st))"); showNotice("Could not place the call: \(Self.errorText(st))") }
        if ok {
            currentCallID = callID
            outgoingTargets[callID] = (number, account, attempt, video)
            let bare = VCard.sipAddress(uri) ?? digits
            CallKitManager.shared.reportOutgoing(callID, name: Self.callerName(from: uri), address: bare)
        }
        return ok
    }

    @discardableResult
    func callVoicemail(_ account: UUID) -> Bool {
        guard let a = AccountStore.shared.account(account), let target = a.voicemailTarget else { return false }
        return call(target, from: account)
    }

    /// A call id can be stale (the call just ended). PJSIP checks ids with an assertion, so everything that takes one asks first and does nothing for an id that is not a live call.
    private func live(_ id: Int32) -> Bool { l1ne_call_live(id) != 0 }

    func answer(_ id: Int32) {
        guard live(id) else { return }
        guard calls.first(where: { $0.id == id })?.connected != true else { return }
        configureAudioSession()
        holdOthers(except: id)
        currentCallID = id
        l1ne_video_answer(id, 200, autoAnswered[id] == nil ? 1 : 0)
    }

    /// Puts every connected call on hold, except `id` (none excepted for a call that does not exist yet).
    private func holdOthers(except id: Int32? = nil) {
        for c in calls where c.id != id && c.connected && !held.contains(c.id) { toggleHold(c.id) }
    }

    /// Makes one call the live one and puts the others on hold. A conference is one unit: switching to a member brings the whole conference back.
    func switchTo(_ id: Int32) {
        if conference.contains(id) {
            for c in calls where c.connected && !conference.contains(c.id) && !held.contains(c.id) { toggleHold(c.id) }
            for m in conference where held.contains(m) { setHold(m, on: false) }
            l1ne_conf_apply()
        } else {
            holdOthers(except: id)
            if held.contains(id) { toggleHold(id) }
        }
        currentCallID = id
    }

    // MARK: conference calls and call waiting

    /// The calls that are merged: they hear each other, and you hear and speak to all of them. Empty when there is no conference.
    @Published private(set) var conference: [Int32] = []
    private func syncConference() {
        var out = [Int32](repeating: 0, count: Int(L1NE_CONF_MAX))
        let n = Int(l1ne_conf_members(&out))
        conference = Array(out.prefix(n))
    }
    /// Whether "merge" does something: two or more connected calls that are not already all in one conference.
    var canMerge: Bool {
        let connected = calls.filter { $0.connected }
        return connected.count >= 2 && !connected.allSatisfy { conference.contains($0.id) }
    }
    /// Merges every connected call into one conference (calls on hold are resumed). Their audio is joined as soon as each one's media is up.
    func mergeCalls() {
        let ids = calls.filter { $0.connected && live($0.id) }.map(\.id)
        guard ids.count >= 2 else { return }
        for id in ids where held.contains(id) { setHold(id, on: false) }
        let arr = ids.map { Int32($0) }
        arr.withUnsafeBufferPointer { l1ne_conf_set($0.baseAddress, Int32(arr.count)) }
        syncConference()
        l1ne_conf_apply()
        if let cur = currentCallID, ids.contains(cur) {} else { currentCallID = ids.first }
    }
    /// An incoming call while another call is going on: the person can hold the current call and accept, end it and accept, or decline.
    var waitingCall: CallInfo? { calls.contains(where: { $0.connected }) ? calls.first(where: { $0.incoming && !$0.connected }) : nil }
    /// "Private": talk to one member of a conference alone. It leaves the conference and stays live; the others are put on hold (merge brings it back).
    func splitPrivate(_ id: Int32) {
        guard conference.contains(id) else { return }
        let others = conference.filter { $0 != id }
        _ = l1ne_conf_leave(id); syncConference()
        for o in others { setHold(o, on: true) }
        if held.contains(id) { setHold(id, on: false) }
        currentCallID = id
    }

    /// The call-waiting beep, now and every ten seconds while a call is waiting. (`waitingBeepCount` is for the tests.)
    private(set) var waitingBeepCount = 0
    private var beepTask: Task<Void, Never>?
    private func updateWaitingBeep() {
        if waitingCall == nil { beepTask?.cancel(); beepTask = nil; return }
        guard beepTask == nil else { return }
        beepTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.waitingCall != nil {
                l1ne_waiting_beep(); self?.waitingBeepCount += 1
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
            self?.beepTask = nil
        }
    }

    /// "End & accept": the live call ends, the waiting one is answered.
    func answerEndingCurrent(_ id: Int32) {
        if let cur = calls.first(where: { $0.connected && $0.id != id }) { hangup(cur.id) }
        answer(id)
    }

    func hangup(_ id: Int32) {
        userEnded.insert(id)
        guard live(id) else { return }
        pjsua_call_hangup(id, 0, nil, nil)
    }

    func sendDTMF(_ id: Int32, _ digits: String) {
        guard live(id) else { return }
        let cs = CStrings()
        var d = cs.make(digits)
        pjsua_call_dial_dtmf(id, &d)
    }

    func hangupAll() { for c in calls { userEnded.insert(c.id) }; pjsua_call_hangup_all() }

    /// Mute is kept by the shared native layer (it holds across hold and resume, and covers a whole conference); `muted` mirrors it for the screens.
    func toggleMute(_ id: Int32) {
        guard live(id) else { return }
        l1ne_mute_set(id, l1ne_mute_get(id) != 0 ? 0 : 1)
        syncMuted()
    }
    private func syncMuted() { muted = Set(calls.map(\.id).filter { l1ne_mute_get($0) != 0 }) }

    private var holdWanted: [Int32: Bool] = [:]          // what the last tap on hold / resume asked for, until PJSIP has done it

    func toggleHold(_ id: Int32) {
        let on = !(holdWanted[id] ?? held.contains(id))
        if conference.contains(id) { for m in conference { setHold(m, on: on) } }          // a conference is held and resumed as one
        else { setHold(id, on: on) }
    }

    /// PJSIP refuses a hold or resume while the previous one is still being negotiated (two quick taps), so this tries again shortly
    /// until it goes through, and `held` only changes once it has. Otherwise the button would say "resumed" with the call still on hold.
    private func setHold(_ id: Int32, on: Bool, attempt: Int = 0) {
        holdWanted[id] = on
        guard calls.contains(where: { $0.id == id }), live(id) else { holdWanted[id] = nil; return }
        let status = on ? pjsua_call_set_hold(id, nil) : pjsua_call_reinvite(id, UInt32(PJSUA_CALL_UNHOLD.rawValue), nil)
        if status == 0 {
            if on { held.insert(id) } else { held.remove(id) }
            holdWanted[id] = nil
        } else if attempt < 20 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.holdWanted[id] == on else { return }          // the person tapped again meanwhile: that tap decides
                self.setHold(id, on: on, attempt: attempt + 1)
            }
        } else { holdWanted[id] = nil }
    }

    func toggleSpeaker() {
        if speaker { selectPhone() } else { selectSpeaker() }
    }

    /// Blind transfer of a call to another number on the same account.
    @discardableResult
    func transfer(_ id: Int32, to number: String, account: UUID) -> Bool {
        guard let a = AccountStore.shared.account(account) else { return false }
        let n = number.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return false }
        let cs = CStrings()
        var dest = cs.make(a.dialURI(n))
        guard live(id) else { return false }
        guard pjsua_call_xfer(id, &dest, nil) == 0 else { return false }
        transferNote[id] = "Transferring to \(ContactsStore.shared.displayName(forPeer: VCard.sipAddress(n) ?? n))…"
        return true
    }

    /// Starts an attended transfer: puts `original` on hold and calls the new person. Once they answer and agree, `completeTransfer` connects the two.
    @discardableResult
    func startConsult(from original: Int32, to number: String, account: UUID) -> Bool {
        guard calls.contains(where: { $0.id == original && $0.connected }), call(number, from: account), let consult = currentCallID, consult != original else { return false }
        consults[consult] = original
        return true
    }

    /// Connects the person on hold to the one you have just asked, and drops out. Needs the consult call to be answered.
    @discardableResult
    func completeTransfer(consult: Int32) -> Bool {
        guard let original = consults[consult], calls.contains(where: { $0.id == consult && $0.connected }) else { return false }
        guard live(original), live(consult) else { transferNote[consult] = "Could not start the transfer"; return false }
        guard pjsua_call_xfer_replaces(original, consult, 0, nil) == 0 else { transferNote[consult] = "Could not start the transfer"; return false }
        transferNote[original] = "Transferring…"; transferNote[consult] = "Transferring…"
        return true
    }

    /// Gives up on an attended transfer: ends the call to the new person and goes back to the one on hold.
    func cancelConsult(_ consult: Int32) {
        guard let original = consults.removeValue(forKey: consult) else { return }
        hangup(consult)
        setHold(original, on: false)
    }

    /// A consult call that ends by itself (nobody answered, busy) puts you back with the person who was on hold, unless the transfer went through.
    private func consultEnded(_ call: Int32) {
        consults = consults.filter { $0.value != call }                          // the person on hold hung up: nothing to go back to
        guard let original = consults.removeValue(forKey: call) else { return }
        if transferNote[call] == "Transferred" { return }
        transferNote[original] = "That call ended: you are back with this caller"
        setHold(original, on: false)
        Task { @MainActor [weak self] in try? await Task.sleep(nanoseconds: 6_000_000_000); self?.transferNote[original] = nil }
    }

    /// The other side's progress reports for a transfer: 1xx while it works on it, a final 2xx when it has taken over, a final error if it could not.
    fileprivate func transferProgress(call: pjsua_call_id, code: Int, reason: String, final: Bool) {
        guard calls.contains(where: { $0.id == call }) else { return }
        if (200..<300).contains(code) {
            let consult = consults.first(where: { $0.value == call })?.key
            transferNote[call] = "Transferred"
            hangup(call)                                      // the other party is connected to the new person: this leg is done (the PBX usually ends it too)
            if let consult { transferNote[consult] = "Transferred"; hangup(consult) }       // attended: the call to the new person too
        } else if final || code >= 300 {
            let failure = "Transfer failed: \(code) \(reason)"
            transferNote[call] = failure
            let consult = consults.first(where: { $0.value == call })?.key
            if let consult { transferNote[consult] = failure }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                self?.transferNote[call] = nil; if let consult { self?.transferNote[consult] = nil }
            }
        } else {
            transferNote[call] = reason.isEmpty ? "Transferring…" : "Transferring… \(reason)"
        }
    }

    // MARK: recording

    static var recordingsFolder: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Recordings")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func toggleRecording(_ id: Int32) {
        if let rec = recorders.removeValue(forKey: id) { pjsua_recorder_destroy(rec); recording.remove(id); return }
        startRecording(id)
    }

    private func startRecording(_ id: Int32) {
        var ci = pjsua_call_info()
        guard live(id), recorders[id] == nil, pjsua_call_get_info(id, &ci) == 0, ci.conf_slot >= 0 else { return }
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let who = Self.callerName(from: str(ci.remote_info)).filter { $0.isLetter || $0.isNumber }
        let path = Self.recordingsFolder.appendingPathComponent("\(f.string(from: Date()))-\(who).wav").path
        let cs = CStrings()
        var file = cs.make(path)
        var rec: pjsua_recorder_id = -1
        guard pjsua_recorder_create(&file, 0, nil, 0, 0, &rec) == 0 else { return }
        let port = pjsua_recorder_get_conf_port(rec)
        pjsua_conf_connect(ci.conf_slot, port)      // what they say
        pjsua_conf_connect(0, port)                 // what you say
        recorders[id] = rec
        recording.insert(id)
    }

    private func incoming(call: pjsua_call_id, autoAnswerAsked: Bool = false) {
        // Tell the caller we are ringing (180), or send early media (183) if that is switched on.
        l1ne_video_answer(call, AppSettings.shared.allowOutgoingEarlyMedia ? 183 : 180, 0)
        refresh(call: call, incoming: true)
        if let c = calls.first(where: { $0.id == call }) { CallKitManager.shared.reportIncoming(call, name: c.remote, address: c.address) }
        if autoAnswerAsked { maybeAutoAnswer(call) }
    }

    /// Calls this phone answered by itself (an intercom or page), and whether its microphone was turned on for them. See Account.autoAnswer.
    @Published var autoAnswered: [Int32: Bool] = [:]

    /// The INVITE asks to be answered automatically. Only when the account allows it for this caller, and never over another call (answering would put it on hold).
    private func maybeAutoAnswer(_ id: Int32) {
        guard let c = calls.first(where: { $0.id == id }), let acc = c.accountID.flatMap({ AccountStore.shared.account($0) }) else { return }
        let who = VCard.sipAddress(Self.uriPart(c.remote)).map { String($0.split(separator: "@").first ?? "") } ?? Self.displayName(from: c.remote)
        guard acc.mayAutoAnswer(callerUser: who) else { SipLog.shared.add("[auto-answer] \(who) asks for it, not allowed on \(acc.title): ringing as usual"); return }
        guard calls.count == 1 else { SipLog.shared.add("[auto-answer] not while another call is going on: ringing as usual"); return }
        SipLog.shared.add("[auto-answer] answering \(who) on \(acc.title), microphone \(acc.autoAnswerMic ? "on" : "off")")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, let c = self.calls.first(where: { $0.id == id }), !c.connected else { return }
            self.autoAnswered[id] = acc.autoAnswerMic
            if !acc.autoAnswerMic { l1ne_mute_set(id, 1); self.syncMuted() }          // remembered by the native layer, so it is already muted when the media comes up
            CallKitManager.shared.answerFromApp(id)
            self.showNotice("Auto-answered a call from \(c.remote). Your microphone is \(acc.autoAnswerMic ? "ON: they can hear you" : "off: you can hear them, they cannot hear you").")
        }
    }

    private func refresh(call: pjsua_call_id, incoming: Bool?, info: pjsua_call_info? = nil) {
        var ci = info ?? pjsua_call_info()
        if info == nil { guard pjsua_call_get_info(call, &ci) == 0 else { return } }
        if ci.state == PJSIP_INV_STATE_DISCONNECTED {
            let secs = Int(ci.connect_duration.sec)
            let outgoing = ci.role == PJSIP_ROLE_UAC
            let remote = str(ci.remote_info)
            let inner = Self.uriPart(remote)
            // a call that was still ringing when the network changed and wasn't ended by you: try it once more, quietly
            let target = outgoingTargets.removeValue(forKey: call)
            let byYou = userEnded.remove(call) != nil
            let networkCut = unansweredAtNetworkChange.remove(call) != nil          // only calls that were ringing when it changed
            if outgoing, secs == 0, !byYou, networkCut, let t = target, t.attempt == 0 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)           // let the registration move to the new network
                    self?.call(t.number, from: t.account, attempt: 1, video: t.video)
                }
            } else {
            CallLogStore.shared.add(CallRecord(
                peer: { let p = VCard.sipAddress(inner) ?? Self.displayName(from: remote)
                        return outgoing ? (accountForPJ[ci.acc_id].flatMap { AccountStore.shared.account($0) }?.withoutOutboundPrefix(p) ?? p) : p }(),
                accountID: accountForPJ[ci.acc_id],
                direction: outgoing ? .outgoing : (secs > 0 || byYou ? .incoming : .missed),          // declined by you is not a missed call
                duration: secs,
                security: secs == 0 ? nil : { switch encryption[call] { case .some(.zrtp): return zrtp[call]?.verified == true ? "zrtp-verified" : "zrtp"; case .some(.dtls): return "dtls"; case .some(.srtp): return "srtp"; default: return nil } }(),
                callerName: outgoing ? nil : PhoneFormat.callerIDName(remote: remote),
                video: videoCalls.contains(call) || target?.video == true ? true : nil))
            }
            if let rec = recorders.removeValue(forKey: call) { pjsua_recorder_destroy(rec) }
            recording.remove(call); held.remove(call)
            l1ne_video_call_ended(call)
            videoCalls.remove(call); cameraOff.remove(call)
            _ = l1ne_call_gone(Int32(call)); syncConference()              // a member left: the others carry on, and with one left it is no longer a conference
            calls.removeAll { $0.id == call }
            syncMuted()
            callEnded(call)
            CallKitManager.shared.reportEnded(call)
            encryption[call] = nil; quality[call] = nil; zrtp[call] = nil; autoAnswered[call] = nil
            consultEnded(call); transferNote[call] = nil
            if currentCallID == call { currentCallID = calls.first?.id }
            if calls.isEmpty { speaker = false; statsTask?.cancel(); statsTask = nil }
            updateRingback()
            return
        }
        let connected = ci.state == PJSIP_INV_STATE_CONFIRMED
        let old = calls.first { $0.id == call }
        let remote = str(ci.remote_info)
        var remoteWindow: Int32 = -1, ownWindow: Int32 = -1
        let hasVideo = l1ne_video_windows(call, &remoteWindow, &ownWindow) != 0
        let entry = CallInfo(
            id: call,
            remote: Self.callerName(from: remote),
            state: Self.friendlyState(ci),
            incoming: incoming ?? (old?.incoming ?? false),
            connected: connected,
            since: connected ? (old?.since ?? Date()) : nil,
            accountID: accountForPJ[ci.acc_id],
            address: VCard.sipAddress(Self.uriPart(remote)) ?? "",
            waiting: ci.state == PJSIP_INV_STATE_CALLING || ci.state == PJSIP_INV_STATE_EARLY,
            video: hasVideo)
        if hasVideo { videoCalls.insert(call) }
        if let i = calls.firstIndex(where: { $0.id == call }) { if calls[i] != entry { calls[i] = entry } } else { calls.append(entry) }      // no redraw when nothing changed
        if currentCallID == nil || !calls.contains(where: { $0.id == currentCallID }) { currentCallID = call }
        if connected { startStats(); CallKitManager.shared.reportConnected(call, outgoing: !(entry.incoming)) }
        updateRingback()
    }

    /// The tone you hear while a call you placed is going through and ringing: L1ne's own, unless you let the PBX's early media through instead.
    private func updateRingback() {
        updateWaitingBeep()
        let early = AppSettings.shared.acceptEarlyMedia
        let tone = calls.contains { RingbackRule.wanted(outgoing: !$0.incoming, answered: $0.connected, waiting: $0.waiting, acceptEarlyMedia: early) }
        if tone { RingbackPlayer.shared.start(AppSettings.shared.ringbackTone) } else { RingbackPlayer.shared.stop() }
    }

    // MARK: call quality and encryption (read from the media stream every two seconds)

    private func startStats() {
        guard statsTask == nil else { return }
        statsTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                self?.updateStats()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func updateStats() {
        for c in calls where c.connected && live(c.id) {
            var si = pjsua_stream_info()
            let audio = l1ne_call_audio_index(c.id)
            if audio >= 0, pjsua_call_get_stream_info(c.id, UInt32(audio), &si) == 0, si.type == PJMEDIA_TYPE_AUDIO {
                let p = si.info.aud.proto.rawValue
                let srtp = p & PJMEDIA_TP_PROFILE_SRTP.rawValue != 0
                let dtls = p & PJMEDIA_TP_PROTO_DTLS.rawValue != 0
                let account = c.accountID.flatMap { AccountStore.shared.account($0) }
                // "none" is only certain when the account asked for no encryption; otherwise leave it unknown
                var zi = l1ne_zrtp_info()
                let zrtpOn = l1ne_zrtp_call_info(c.id, &zi) != 0 && zi.state == 1
                let zrtpCleared = zrtp[c.id]?.state == 3
                let zrtpFailed = account?.media == .zrtp && zrtp[c.id]?.state == 2
                encryption[c.id] = zrtpCleared ? .none : zrtpOn ? .zrtp : srtp ? (dtls ? .dtls : .srtp) : (account?.media == Account.Media.none || zrtpFailed ? CallSecurity.none : .unknown)
            }
            var st = pjsua_stream_stat()
            if audio >= 0, pjsua_call_get_stream_stat(c.id, UInt32(audio), &st) == 0 {
                let r = st.rtcp
                let total = Double(r.rx.pkt) + Double(r.rx.loss)
                let loss = total > 20 ? Double(r.rx.loss) * 100 / total : 0
                let jitterMs = Double(r.rx.jitter.mean) / 1000, rttMs = Double(r.rtt.last) / 1000
                // Forgiving on purpose: ordinary internet jitter and a distant server shouldn't cost a call its bars.
                var score = 5
                if loss > 3 { score -= 1 }; if loss > 8 { score -= 1 }; if loss > 15 { score -= 1 }
                if jitterMs > 60 { score -= 1 }; if jitterMs > 150 { score -= 1 }
                if rttMs > 350 { score -= 1 }; if rttMs > 700 { score -= 1 }
                quality[c.id] = max(1, score)
                qualityNumbers[c.id] = QualityNumbers(lossPercent: loss, jitterMs: jitterMs, roundTripMs: rttMs)
            }
        }
    }

    private func mediaChanged(call: pjsua_call_id) {
        var ci = pjsua_call_info()
        guard pjsua_call_get_info(call, &ci) == 0, ci.media_status == PJSUA_CALL_MEDIA_ACTIVE else { return }
        // Early media (audio the other side sends before it answers) only plays if you allow it. That only exists on calls we
        // placed: when we answer an incoming call, pjsua starts the media while the call still reads "early".
        if ci.role == PJSIP_ROLE_UAC && ci.state == PJSIP_INV_STATE_EARLY && !AppSettings.shared.acceptEarlyMedia { return }
        refreshVideo(call)
        l1ne_media_up(call)                                                                  // speaker, microphone (unless muted) and, for a merged call, the other members
        if ci.state == PJSIP_INV_STATE_CONFIRMED && AppSettings.shared.autoRecord { startRecording(call) }
    }

    private func refreshVideo(_ call: pjsua_call_id) {
        guard let i = calls.firstIndex(where: { $0.id == call }) else { return }
        var remote: Int32 = -1, preview: Int32 = -1
        calls[i].video = l1ne_video_windows(call, &remote, &preview) != 0
        if calls[i].video { videoCalls.insert(call) }
        l1ne_video_media_updated(call)
        if calls[i].video { if l1ne_video_camera_on(call) == 0 { cameraOff.insert(call) } else { cameraOff.remove(call) } }
    }

    private func configureAudioSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in SIPEngine.shared.refreshAudioRoute() }
        }
        refreshAudioRoute()
        // CallKit activates the session (see audioSessionActivated); activating it here would fight with it.
    }

    /// CallKit has switched the audio session on: (re)open the sound device so audio flows on the lock screen too.
    func audioSessionDeactivated() { _ = pjsua_set_no_snd_dev() }

    func audioSessionActivated() {
        pjsua_set_snd_dev(PJMEDIA_AUD_DEFAULT_CAPTURE_DEV, PJMEDIA_AUD_DEFAULT_PLAYBACK_DEV)
        if speaker { try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker) }
        Task { @MainActor in SIPEngine.shared.refreshAudioRoute() }
    }

    // MARK: text messages (SIP MESSAGE)

    /// Sends a text and records it in the thread. The result arrives in `sendResult`.
    @discardableResult
    func sendMessage(_ text: String, to target: ThreadTarget, retrying existing: UUID? = nil) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let acc = pjAccounts[target.accountID] else { return false }
        let id: UUID
        if let existing { id = existing; MessageStore.shared.update(existing, status: .sending) }
        else { id = MessageStore.shared.add(Message(outgoing: true, text: body, status: .sending), to: target) }

        let tag = nextTag; nextTag += 1
        sendTags[tag] = (target, id)
        let cs = CStrings()
        var to = cs.make("sip:" + target.peer), mime = cs.make("text/plain"), content = cs.make(body)
        let status = pjsua_im_send(acc, &to, &mime, &content, nil, UnsafeMutableRawPointer(bitPattern: tag))
        if status != 0 {
            sendTags[tag] = nil
            MessageStore.shared.update(id, status: .failed, failure: "Couldn't send: \(Self.errorText(status))")
            return false
        }
        return true
    }

    private static func unsupportedNote(_ code: Int) -> String { "This server doesn't support text messages (\(code))." }

    private func sendResult(tag: Int, code: Int, reason: String, acc: pjsua_acc_id) {
        if let account = probeTags.removeValue(forKey: tag) {              // the hidden test text
            switch code {
            case 405, 501, 415:
                messagingNote[account] = Self.unsupportedNote(code)
                messagingCheck[account] = .unknown
            case 200..<300: break                                        // accepted: now wait to see whether it comes back
            default: messagingCheck[account] = receivedTexts.contains(account.uuidString) ? .working : .notDelivered             // refused (404, 403, ...): not routed (unless texts have reached this account before)
            }
            return
        }
        guard let (target, id) = sendTags.removeValue(forKey: tag) else { return }
        if (200..<300).contains(code) {
            MessageStore.shared.update(id, status: .sent)
            messagingNote[target.accountID] = nil
            return
        }
        let note: String
        switch code {
        case 405, 501, 415: // the server has no text routing: say so for the whole account
            note = Self.unsupportedNote(code)
            messagingNote[target.accountID] = note
        case 404, 480, 408, 503, 604: note = "Not delivered: they aren't reachable right now (\(code))."
        default: note = "Not delivered (\(code) \(reason))."
        }
        MessageStore.shared.update(id, status: .failed, failure: note)
    }

    private func received(from: String, text: String, acc: pjsua_acc_id) {
        guard let account = accountForPJ[acc] else { return }
        if text.hasPrefix(Self.probePrefix) {                              // our own test text came back: texting works here
            if probeTokens[account] == String(text.dropFirst(Self.probePrefix.count)) {
                messagingCheck[account] = .working
                messagingNote[account] = nil
            }
            return                                                       // never shown as a message
        }
        let inner = Self.uriPart(from)
        guard let peer = VCard.sipAddress(inner.components(separatedBy: ">").first ?? inner) else { return }
        MessageStore.shared.add(Message(outgoing: false, text: text, status: .sent, read: false), to: ThreadTarget(accountID: account, peer: peer))
        // a text reached this account: messaging works for it, whatever the self-test said or has not yet said (only this account)
        if receivedTexts.insert(account.uuidString).inserted { UserDefaults.standard.set(Array(receivedTexts), forKey: "messaging.received") }
        messagingCheck[account] = .working; messagingNote[account] = nil
    }

    // MARK: helpers

    /// PJSIP's own plain-language text for a status code ("Unable to resolve host…").
    static func errorText(_ status: pj_status_t) -> String {
        var buf = [CChar](repeating: 0, count: 160)
        _ = pj_strerror(status, &buf, pj_size_t(buf.count))
        let text = String(cString: buf)
        return text.isEmpty ? "error \(status)" : text
    }

    /// The address part of `"Name" <sip:user@host>`: what follows the first "<", without the brackets (the whole text when there is none).
    static func uriPart(_ remote: String) -> String {
        remote.firstIndex(of: "<").map { String(remote[$0...]).trimmingCharacters(in: CharacterSet(charactersIn: "<>")) } ?? remote
    }

    /// A name from L1ne's own contacts when the address matches, otherwise what the caller sent.
    static func callerName(from remote: String) -> String {
        if let addr = VCard.sipAddress(uriPart(remote)) {
            let p = addr.split(separator: "@").map(String.init)
            if let n = ContactsStore.shared.name(forUser: p[0], domain: p[1]) { return n }
        }
        return PhoneFormat.pretty(displayName(from: remote))
    }

    /// What to show while a call is being set up, instead of PJSIP's internal names ("EARLY", "CONNECTING"):
    /// 180 Ringing means it is ringing at the other end; anything else before the answer is just "calling".
    static func friendlyState(_ ci: pjsua_call_info) -> String {
        switch ci.state {
        case PJSIP_INV_STATE_CALLING: return "Calling…"
        case PJSIP_INV_STATE_INCOMING: return "Incoming"
        case PJSIP_INV_STATE_EARLY: return ci.last_status == PJSIP_SC_RINGING ? "Ringing…" : "Calling…"
        case PJSIP_INV_STATE_CONNECTING: return "Connecting…"
        default: return str(ci.state_text).capitalized
        }
    }

    /// `"Max" <sip:7201@pbx>` -> `Max`, `sip:7201@pbx` -> `7201`
    static func displayName(from remote: String) -> String {
        if let q1 = remote.firstIndex(of: "\""), let q2 = remote[remote.index(after: q1)...].firstIndex(of: "\"") {
            let n = remote[remote.index(after: q1)..<q2]
            if !n.isEmpty { return String(n) }
        }
        var s = remote
        if let l = s.firstIndex(of: "<"), let g = s.firstIndex(of: ">") { s = String(s[s.index(after: l)..<g]) }
        s = s.replacingOccurrences(of: "sips:", with: "").replacingOccurrences(of: "sip:", with: "")
        return s.split(separator: "@").first.map(String.init) ?? s
    }
}

// MARK: pj_str_t bridging

private func str(_ s: pj_str_t) -> String {
    guard let p = s.ptr, s.slen > 0 else { return "" }
    return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(s.slen)), as: UTF8.self)
}

/// Owns C copies of strings so pj_str_t values stay valid until the owner goes away.
private final class CStrings {
    private var pointers: [UnsafeMutablePointer<CChar>] = []
    func make(_ s: String) -> pj_str_t {
        let p = strdup(s)!
        pointers.append(p)
        return pj_str_t(ptr: p, slen: pj_ssize_t(strlen(p)))
    }
    deinit { pointers.forEach { free($0) } }
}

/// Reads "new messages" from a message-summary NOTIFY body ("Voice-Message: 2/5" or "Messages-Waiting: no").
private func mwiNewCount(_ rdata: UnsafeMutablePointer<pjsip_rx_data>?) -> Int? {
    guard let msg = rdata?.pointee.msg_info.msg, let body = msg.pointee.body, let data = body.pointee.data else { return nil }
    let text = String(decoding: UnsafeRawBufferPointer(start: data, count: Int(body.pointee.len)), as: UTF8.self)
    var waiting: Bool?
    for line in text.split(whereSeparator: \.isNewline) {
        let l = line.lowercased()
        if l.hasPrefix("messages-waiting:") { waiting = l.contains("yes") }
        if l.hasPrefix("voice-message:") {
            let rest = l.dropFirst("voice-message:".count).trimmingCharacters(in: .whitespaces)
            if let n = Int(rest.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") { return n }
        }
    }
    return waiting == false ? 0 : (waiting == true ? 1 : nil)
}
