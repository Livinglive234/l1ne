import XCTest
import Darwin
import CPJSIP
@testable import L1ne

/// L1ne's real SIP engine (PJSIP, not a stand-in) on the iPhone, against the fake PBX in `tests/mock/pbx.py`, which has to be running
/// on this computer (`tests/mock/run-ios-wire-tests.sh` does that). Each test registers an account, does one thing, and checks both what the
/// engine reports and what the server saw on the wire. The extension or number used picks the scenario; see the header of pbx.py.
/// These are the same scenarios as the Android `WireTest`. The simulator reaches the computer as 127.0.0.1 (`PBX=<ip>` for a phone on Wi-Fi).
/// PJSIP can only start once per process and the app has already started it, so the tests drive the app's own engine and stores.
@MainActor
final class WireTests: XCTestCase {
    private let engine = SIPEngine.shared
    private let accounts = AccountStore.shared
    private let settings = AppSettings.shared
    private let host = ProcessInfo.processInfo.environment["PBX"] ?? "127.0.0.1"
    private var made: [Account] = []
    private var earlyMediaBefore = false

    // MARK: setup

    override func setUp() async throws {
        engine.start()
        for a in accounts.accounts { engine.unregister(a.id); accounts.remove(a.id) }          // a clean slate
        try waitFor("no calls left over") { engine.calls.isEmpty }
        _ = http("/clear")
        settings.codecsOff = []; settings.codecOrder = []; engine.applyCodecs()          // the default codec order, whatever an earlier run saved
        earlyMediaBefore = settings.acceptEarlyMedia; settings.acceptEarlyMedia = true                  // no local ringback tone: this computer's simulator has no audio device and each attempt to play one stalls the app for ~15 s
    }

    override func tearDown() async throws {
        engine.hangupAll(); pause(0.4)
        for a in made { engine.unregister(a.id); accounts.remove(a.id) }; made.removeAll()
        settings.acceptEarlyMedia = earlyMediaBefore
    }

    // MARK: helpers

    /// An account for the fake PBX, not saved anywhere.
    private func makeAccount(_ user: String, transport: Account.Transport = .tcp, media: Account.Media = .none, _ build: (inout Account) -> Void = { _ in }) -> Account {
        var a = Account()
        a.label = "mock \(user)"; a.domain = host; a.username = user
        a.media = media; a.mediaMandatory = false
        a.changeTransport(to: transport)                  // 5060 for TCP and UDP
        a.pushMode = .none                                // push is on for a new account in the app; the tests that are about push turn it on
        build(&a)
        return a
    }
    private func account(_ user: String, password: String = "secret", transport: Account.Transport = .tcp, media: Account.Media = .none,
                         _ build: (inout Account) -> Void = { _ in }) -> Account {
        let a = makeAccount(user, transport: transport, media: media, build)
        accounts.save(a, secret: password); made.append(a)
        return a
    }
    private func register(_ a: Account) { engine.register(a, secret: accounts.secret(a.id)) }
    private func status(_ a: Account) -> String { engine.registration[a.id] ?? "" }
    @discardableResult private func registered(_ a: Account) throws -> Account { register(a); try waitFor("register \(a.username)") { status(a) == "Registered" }; return a }
    private func dial(_ a: Account, _ number: String) { XCTAssertTrue(engine.call(number, from: a.id), "the engine refused to place the call to \(number)") }
    private var onlyCall: SIPEngine.CallInfo? { engine.calls.count == 1 ? engine.calls[0] : nil }

    /// Lets the engine's callbacks (which arrive on the main thread) run while waiting.
    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    private func waitFor(_ what: String, seconds: Double = 10, _ cond: () -> Bool) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if cond() { return }; pause(0.1) }
        XCTFail("timed out waiting for: \(what)\ncalls: \(engine.calls)\n--- server log ---\n\(serverLog())")
        throw XCTSkip("timed out")                      // stop this test here
    }
    private func serverLog() -> String { http("/log") }
    private func serverSaw(_ text: String) -> Bool { serverLog().contains(text) }
    private func waitServer(_ text: String, seconds: Double = 10) throws { try waitFor("the server to log \"\(text)\"", seconds: seconds) { serverSaw(text) } }

    /// The fake PBX's log over plain HTTP, on a raw socket (short and local, so blocking for a moment is fine).
    private func http(_ path: String) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return "" }
        defer { close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = UInt16(8099).bigEndian
        inet_pton(AF_INET, host, &addr.sin_addr)
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { return "" }
        let req = "GET \(path) HTTP/1.0\r\nHost: x\r\n\r\n"
        _ = req.withCString { send(fd, $0, strlen($0), 0) }
        var out = Data(); var buf = [UInt8](repeating: 0, count: 8192)
        while true { let n = recv(fd, &buf, buf.count, 0); if n <= 0 { break }; out.append(buf, count: n) }
        let text = String(decoding: out, as: UTF8.self)
        return text.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
    }

    // MARK: registration

    func testRegistersWithADigestLogin() throws {
        let a = try registered(account("7100"))
        XCTAssertTrue(serverSaw("401 challenge")); XCTAssertTrue(serverSaw("REGISTER 7100 -> 200 OK")); XCTAssertEqual(status(a), "Registered")
    }
    func testAWrongPasswordIsRefused() throws {
        let a = account("7100", password: "nope"); register(a)
        try waitFor("403") { status(a).contains("403") }
        XCTAssertFalse(status(a) == "Registered")
    }
    func testAnUnknownExtensionIsRefused() throws { let a = account("7104"); register(a); try waitFor("404") { status(a).contains("404") } }
    func testAServerThatIsDownIsReported() throws { let a = account("7105"); register(a); try waitFor("503") { status(a).contains("503") } }
    func testAServerThatNeverAnswersStaysRegistering() { let a = account("7106"); register(a); pause(4); XCTAssertEqual(status(a), "Registering…") }
    func testRegistersOverUdpToo() throws { try registered(account("7100", transport: .udp)); XCTAssertTrue(serverSaw("via=udp")) }
    func testADisabledAccountDoesNotRegister() {
        let a = account("7100") { $0.enabled = false }; register(a); pause(1.5)
        // the previous test's account may still be unregistering (expires=0) as this one starts: only a registration counts
        XCTAssertEqual(status(a), "Off"); XCTAssertFalse(serverLog().split(separator: "\n").contains { $0.contains("REGISTER 7100 -> 200") && !$0.contains("expires=0") })
    }

    // MARK: calls

    func testAnOutgoingCallIsAnsweredHeldResumedAndHungUp() throws {
        let a = try registered(account("7100")); dial(a, "1001")
        try waitFor("call answered") { onlyCall?.connected == true }
        XCTAssertTrue(serverSaw("INVITE 1001")); try waitServer("ACK")
        let id = onlyCall!.id
        engine.toggleHold(id); try waitServer("dir=sendonly"); XCTAssertTrue(engine.held.contains(id))
        engine.toggleHold(id); try waitServer("dir=sendrecv")
        engine.hangup(id); try waitServer("BYE"); try waitFor("call gone") { engine.calls.isEmpty }
        XCTAssertEqual(CallLogStore.shared.records.first?.direction, .outgoing)
    }
    func testABusyNumberEndsTheCall() throws { let a = try registered(account("7100")); dial(a, "1002"); try waitServer("486 Busy"); try waitFor("call gone") { engine.calls.isEmpty } }
    func testADeclinedCallEndsTheCall() throws { let a = try registered(account("7100")); dial(a, "1006"); try waitServer("603 Decline"); try waitFor("call gone") { engine.calls.isEmpty } }
    func testAnUnknownNumberEndsTheCall() throws { let a = try registered(account("7100")); dial(a, "1005"); try waitServer("-> 404"); try waitFor("call gone") { engine.calls.isEmpty } }
    func testARingingCallCanBeCancelled() throws {
        let a = try registered(account("7100")); dial(a, "1004")
        try waitFor("ringing") { onlyCall?.state == "Ringing…" }
        engine.hangup(onlyCall!.id); try waitServer("CANCEL"); try waitFor("call gone") { engine.calls.isEmpty }
    }
    func testEarlyMediaThenAnswerWorks() throws { let a = try registered(account("7100")); dial(a, "1003"); try waitServer("183 early media"); try waitFor("answered") { onlyCall?.connected == true } }
    func testACallCanBeTransferred() throws {
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("answered") { onlyCall?.connected == true }
        XCTAssertTrue(engine.transfer(onlyCall!.id, to: "7200", account: a.id)); try waitServer("REFER Refer-To: sip:7200@\(host)")
    }
    func testATransferShowsItsProgressAndThenTheCallEnds() throws {
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("answered") { onlyCall?.connected == true }
        let id = onlyCall!.id
        XCTAssertTrue(engine.transfer(id, to: "7200", account: a.id))
        XCTAssertTrue(engine.transferNote[id]?.hasPrefix("Transferring") == true, "the call screen says a transfer is under way as soon as it is asked for")
        try waitFor("the call to end once the other side has taken over") { engine.calls.isEmpty }
    }
    // ---- attended transfer: ask the new person first, with the caller on hold ----

    private func startConsult(to number: String) throws -> (original: Int32, consult: Int32) {
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("answered") { onlyCall?.connected == true }
        let original = onlyCall!.id
        XCTAssertTrue(engine.startConsult(from: original, to: number, account: a.id))
        let consult = engine.consults.first { $0.value == original }!.key
        XCTAssertTrue(engine.held.contains(original), "the caller is put on hold while the new person is asked")
        return (original, consult)
    }
    func testAnAttendedTransferConnectsThemOnceTheNewPersonHasAnswered() throws {
        let (original, consult) = try startConsult(to: "7200")
        try waitFor("the new person to answer") { engine.calls.first { $0.id == consult }?.connected == true }
        XCTAssertTrue(engine.completeTransfer(consult: consult))
        try waitServer("Replaces=")                                                   // the caller is told to replace our call to the new person with theirs
        try waitFor("both of our calls to end once the PBX has done it") { engine.calls.isEmpty }
        _ = original
    }
    func testCancellingAnAttendedTransferGoesBackToTheCaller() throws {
        let (original, consult) = try startConsult(to: "7200")
        try waitFor("the new person to answer") { engine.calls.first { $0.id == consult }?.connected == true }
        engine.cancelConsult(consult)
        try waitFor("the call to the new person to end") { engine.calls.count == 1 }
        try waitFor("the caller to be taken off hold") { !engine.held.contains(original) }
        XCTAssertEqual(engine.calls.first?.id, original); XCTAssertEqual(engine.calls.first?.connected, true)
    }
    func testAConsultNobodyAnswersPutsYouBackWithTheCaller() throws {
        let (original, _) = try startConsult(to: "1002")                                // 1002 is busy
        try waitFor("the busy call to end") { engine.calls.count == 1 }
        try waitFor("the caller to be taken off hold") { !engine.held.contains(original) }
        XCTAssertTrue(engine.transferNote[original]?.contains("back with this caller") == true)
    }
    func testAQuickHoldThenResumeEndsUpResumed() throws {                // the second tap comes while the first is still being negotiated
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("answered") { onlyCall?.connected == true }
        let id = onlyCall!.id
        engine.toggleHold(id); engine.toggleHold(id)
        try waitFor("the resume to reach the server") { let l = serverLog(); return l.contains("dir=sendonly") && l.contains("dir=sendrecv") }
        XCTAssertFalse(engine.held.contains(id), "the call is not left on hold")
    }
    func testAFailedTransferSaysSoAndTheCallGoesOn() throws {
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("answered") { onlyCall?.connected == true }
        let id = onlyCall!.id
        XCTAssertTrue(engine.transfer(id, to: "7404", account: a.id))
        try waitFor("the failure to be reported") { engine.transferNote[id]?.hasPrefix("Transfer failed: 404") == true }
        XCTAssertEqual(onlyCall?.connected, true, "the call is still there")
    }
    func testTheVoicemailButtonDialsTheVoicemailNumber() throws { let a = try registered(account("7100")); engine.callVoicemail(a.id); try waitServer("INVITE *97") }
    func testDialRulesChangeWhatIsDialled() throws { let a = try registered(account("7100") { $0.dialStripPrefix = "9" }); dial(a, "91001"); try waitServer("INVITE 1001") }
    func testAnIncomingCallRingsIsAnsweredAndHangsUp() throws {
        try registered(account("7100")); _ = http("/invite?user=7100")
        try waitFor("incoming call") { onlyCall?.incoming == true }
        engine.answer(onlyCall!.id); try waitFor("answered") { onlyCall?.connected == true }; try waitServer("ACK to phone")
        engine.hangup(onlyCall!.id); try waitServer("BYE"); try waitFor("call gone") { engine.calls.isEmpty }
    }

    // MARK: what goes on the wire

    func testTheSipLogShowsTheMessagesWithoutSecrets() throws {
        SipLog.shared.clear()
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001")
        try waitFor("the log has the sign-in and the call") { let t = SipLog.shared.text(); return t.contains("REGISTER sip:") && t.contains("INVITE sip:") }
        let t = SipLog.shared.text()
        XCTAssertTrue(t.contains("Authorization: [removed]"), "the digest header is removed")
        XCTAssertNil(t.range(of: #"response="[0-9a-f]{8,}"#, options: .regularExpression), "no digest response is left")
    }
    func testNoEncryptionOffersPlainRtp() throws {
        let a = try registered(account("7100", media: .none)); dial(a, "1001"); try waitServer("INVITE 1001")
        let l = serverLog(); XCTAssertTrue(l.contains("RTP/AVP")); XCTAssertFalse(l.contains("a=crypto"))
    }
    func testSdesOffersSrtpWithKeys() throws {
        let a = try registered(account("7100", media: .srtpSDES)); dial(a, "1001"); try waitServer("INVITE 1001")
        let l = serverLog(); XCTAssertTrue(l.contains("a=crypto:") && l.contains("AES_CM_128_HMAC_SHA1"), l)
    }
    func testDtlsOffersAFingerprint() throws {
        let a = try registered(account("7100", media: .srtpDTLS)); dial(a, "1001"); try waitServer("INVITE 1001")
        let l = serverLog(); XCTAssertTrue(l.contains("UDP/TLS/RTP/SAVP") && l.contains("a=fingerprint"), l)
    }
    // Auto answer: only when the account has it on, the call asks for it, and the caller is allowed
    func testANewlyAddedAccountBecomesTheOneThatDials() throws {
        let first = account("7100"); XCTAssertEqual(accounts.selected?.id, first.id)
        let second = account("7101"); XCTAssertEqual(accounts.selected?.id, second.id, "the new account is the default")
        var edited = first; edited.label = "renamed"; accounts.save(edited, secret: nil)
        XCTAssertEqual(accounts.selected?.id, second.id, "changing an old account does not take the place of the default")
    }
    func testACallIdThatIsNotALiveCallIsIgnoredNotFatal() throws {
        // a call can end an instant before the app acts on it; PJSIP checks ids with an assertion, so the engine must never pass one on
        for id in [Int32(-1), 0, 3, 77, 100000] { engine.hangup(id); engine.answer(id); engine.sendDTMF(id, "1") }
        XCTAssertFalse(engine.completeTransfer(consult: 55))
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001"); try waitFor("the call") { !engine.calls.isEmpty }
        engine.hangup(99); engine.sendDTMF(98, "5")                 // a wrong id while a real call is up
        XCTAssertEqual(engine.calls.count, 1, "the real call is untouched")
    }
    // MARK: presence
    func testAWatchedContactShowsWhateverThePbxReportsAndStopsWhenUnwatched() throws {
        let store = ContactsStore.shared; let address = "1001@\(host)"
        let a = try registered(account("7100")); _ = http("/presence?user=1001&state=available")
        _ = store.add(name: "Presence Pat", address: address, account: a.id)          // a new contact is watched without being asked
        defer { AppSettings.shared.presenceContacts = true; _ = http("/presence?user=1001&state=available"); store.remove(store.contacts.filter { $0.address == address }.map(\.id)) }
        try waitFor("the first status") { engine.presence[address] == .available }
        for (state, expected) in [("busy", Presence.busy), ("ringing", .ringing), ("away", .away), ("offline", .offline), ("available", .available)] {
            _ = http("/presence?user=1001&state=\(state)")
            try waitFor("the status \(state)") { engine.presence[address] == expected }
        }
        AppSettings.shared.presenceContacts = false
        try waitFor("the status to go") { engine.presence[address] == nil }
        try waitServer("SUBSCRIBE presence 1001 expires=0")
        // the people in Recents are watched only when that switch is on
        CallLogStore.shared.add(CallRecord(peer: address, accountID: a.id, direction: .outgoing, duration: 5))
        Thread.sleep(forTimeInterval: 1.5); XCTAssertNil(engine.presence[address])
        AppSettings.shared.presenceRecents = true
        defer { AppSettings.shared.presenceRecents = false; CallLogStore.shared.removeAll() }
        try waitFor("the status of a person in Recents") { engine.presence[address] == .available }
    }

    // MARK: conference calls and call waiting
    private func twoCalls() throws -> (Account, Int32, Int32) {
        _ = pjsua_set_null_snd_dev()                  // the bridge only processes connections on the sound device's clock, and the simulator has no sound device
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("the first call to be answered") { engine.calls.first?.connected == true }
        let first = engine.calls[0].id
        dial(a, "1001"); try waitFor("the second call to be answered") { engine.calls.count == 2 && engine.calls.allSatisfy { $0.connected } }
        let second = engine.calls.first { $0.id != first }!.id
        return (a, first, second)
    }
    func testASecondCallPutsTheFirstOnHoldAndMergeJoinsThemInOneConference() throws {
        let (_, first, second) = try twoCalls()
        try waitFor("the first call to be on hold") { engine.held.contains(first) }
        XCTAssertTrue(engine.canMerge); XCTAssertTrue(engine.conference.isEmpty)
        engine.mergeCalls()
        XCTAssertEqual(Set(engine.conference), [first, second])
        try waitFor("both calls to be live again") { engine.held.isEmpty }
        try waitFor("the calls to hear each other") { l1ne_conf_is_connected(first, second) != 0 && l1ne_conf_is_connected(second, first) != 0 }
        XCTAssertFalse(engine.canMerge, "everything is merged already")
        XCTAssertTrue(serverLog().contains("dir=sendonly") && serverLog().contains("dir=sendrecv"), "the first call was put on hold and then resumed")
    }
    func testMuteAndHoldApplyToTheWholeConferenceAndAMemberLeavingLeavesTheOther() throws {
        let (_, first, second) = try twoCalls()
        engine.mergeCalls(); try waitFor("the conference") { engine.held.isEmpty && l1ne_conf_is_connected(first, second) != 0 }
        engine.toggleMute(first); XCTAssertEqual(engine.muted, [first, second], "the microphone is off for every member")
        engine.toggleMute(second); XCTAssertTrue(engine.muted.isEmpty)
        engine.toggleHold(first); try waitFor("the conference to be on hold") { engine.held == [first, second] }
        engine.toggleHold(second); try waitFor("the conference to be resumed") { engine.held.isEmpty }
        engine.hangup(first)
        try waitFor("one member to leave") { engine.calls.count == 1 }
        XCTAssertTrue(engine.conference.isEmpty, "with one call left it is an ordinary call again"); XCTAssertEqual(engine.calls.first?.id, second)
    }
    private func callWaiting() throws -> (Account, Int32, Int32) {
        let a = try registered(account("7100")); dial(a, "1001"); try waitFor("the call to be answered") { engine.calls.first?.connected == true }
        let first = engine.calls[0].id
        _ = http("/invite?user=7100"); try waitFor("a second, incoming call") { engine.calls.count == 2 && engine.waitingCall != nil }
        return (a, first, engine.waitingCall!.id)
    }
    func testPrivateTakesOnePersonOutOfAConferenceAndHoldsTheRest() throws {
        let (_, first, second) = try twoCalls()
        engine.mergeCalls(); try waitFor("the conference") { engine.held.isEmpty && l1ne_conf_is_connected(first, second) != 0 }
        engine.splitPrivate(first)
        XCTAssertTrue(engine.conference.isEmpty, "with two people it is no longer a conference")
        XCTAssertEqual(engine.currentCall?.id, first)
        try waitFor("the other person to be on hold") { engine.held == [second] }
        try waitFor("the two to be cut apart") { l1ne_conf_is_connected(first, second) == 0 && l1ne_conf_is_connected(second, first) == 0 }          // the bridge makes the change on its next tick
        XCTAssertTrue(engine.canMerge, "they can be merged again")
    }
    func testACallWaitingBeepsUntilItIsAnsweredOrDeclined() throws {
        let (_, _, waiting) = try callWaiting()
        try waitFor("the first beep") { engine.waitingBeepCount >= 1 }
        engine.hangup(waiting); try waitFor("the waiting call to end") { engine.calls.count == 1 }
        let n = engine.waitingBeepCount; pause(1); XCTAssertEqual(engine.waitingBeepCount, n, "no more beeps once nobody is waiting")
    }
    func testCallWaitingOffersTheCallAndDeclineLeavesTheCurrentCallAlone() throws {
        let (_, first, waiting) = try callWaiting()
        XCTAssertNotEqual(first, waiting); XCTAssertFalse(engine.calls.first { $0.id == first }!.incoming)
        engine.hangup(waiting)
        try waitFor("the waiting call to end") { engine.calls.count == 1 }
        XCTAssertEqual(engine.calls.first?.id, first); XCTAssertTrue(engine.calls[0].connected); XCTAssertFalse(engine.held.contains(first)); XCTAssertNil(engine.waitingCall)
    }
    func testCallWaitingHoldAndAcceptPutsTheCurrentCallOnHold() throws {
        let (_, first, waiting) = try callWaiting()
        engine.answer(waiting)
        try waitFor("the waiting call to be answered") { engine.calls.first { $0.id == waiting }?.connected == true }
        try waitFor("the first call to be on hold") { engine.held.contains(first) }
        XCTAssertEqual(engine.calls.count, 2); XCTAssertNil(engine.waitingCall)
        XCTAssertTrue(engine.canMerge, "the two can be merged")
    }
    func testCallWaitingEndAndAcceptEndsTheCurrentCall() throws {
        let (_, first, waiting) = try callWaiting()
        engine.answerEndingCurrent(waiting)
        try waitFor("the first call to end and the waiting one to be answered") { engine.calls.count == 1 && engine.calls.first?.id == waiting && engine.calls[0].connected }
        XCTAssertFalse(engine.calls.contains { $0.id == first })
    }
    func testPullToRefreshRegistersAgainWithoutTouchingACall() throws {
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001"); try waitFor("the call") { !engine.calls.isEmpty }
        let before = serverLog().components(separatedBy: "REGISTER 7100 -> 200 OK").count
        engine.refreshRegistrations()
        try waitFor("a new registration") { serverLog().components(separatedBy: "REGISTER 7100 -> 200 OK").count > before }
        try waitFor("registered again") { status(a) == "Registered" }
        XCTAssertEqual(engine.calls.count, 1, "the call in progress is not touched")
    }
    func testRecentsGroupsCallsOfTheSameKindWithinAnHour() {
        let now = Date()
        func rec(_ peer: String, _ d: CallRecord.Direction, _ minsAgo: Double) -> CallRecord { CallRecord(date: now.addingTimeInterval(-minsAgo * 60), peer: peer, accountID: nil, direction: d, duration: 5) }
        let sizes = { (r: [CallRecord]) in CallGroup.group(r).map(\.count) }
        XCTAssertEqual(sizes([rec("1001", .outgoing, 1), rec("1001", .outgoing, 10), rec("1001", .outgoing, 20)]), [3])
        XCTAssertEqual(sizes([rec("1001", .outgoing, 1), rec("1001", .incoming, 10), rec("1001", .outgoing, 20)]), [1, 1, 1], "an incoming call from the same number is separate")
        XCTAssertEqual(sizes([rec("1001", .outgoing, 1), rec("1001", .outgoing, 120)]), [1, 1], "more than an hour apart")
        XCTAssertEqual(sizes([rec("1001", .outgoing, 1), rec("1002", .outgoing, 2), rec("1001", .outgoing, 3)]), [1, 1, 1])
        XCTAssertEqual(sizes([rec("1001", .missed, 1), rec("1001", .missed, 2), rec("1001", .incoming, 3)]), [2, 1])
    }
    func testAnInterComCallIsNotAnsweredByDefault() throws {
        try registered(account("7100")); _ = http("/invite?user=7100&autoanswer=1")
        try waitFor("incoming call") { onlyCall?.incoming == true }; pause(1)
        XCTAssertEqual(onlyCall?.connected, false, "it keeps ringing: auto answer is off"); XCTAssertTrue(engine.autoAnswered.isEmpty)
    }
    func testAnInterComCallIsAnsweredWithTheMicrophoneOffWhenTheAccountAllowsIt() throws {
        try registered(account("7100") { $0.autoAnswer = true }); _ = http("/invite?user=7100&autoanswer=1")
        try waitFor("the call to be answered by itself") { onlyCall?.connected == true }
        guard let id = onlyCall?.id else { return XCTFail("the call ended at once") }
        XCTAssertEqual(engine.autoAnswered[id], false); try waitFor("the microphone to be off") { engine.muted.contains(id) }
        XCTAssertNotNil(engine.notice, "the person is told")
    }
    func testAnInterComCallWithTheMicrophoneOnIsNotMuted() throws {
        try registered(account("7100") { $0.autoAnswer = true; $0.autoAnswerMic = true }); _ = http("/invite?user=7100&autoanswer=1")
        try waitFor("the call to be answered by itself") { onlyCall?.connected == true }
        guard let id = onlyCall?.id else { return XCTFail("the call ended at once") }          // (the simulator's CallKit ends calls nobody touches, so look straight away)
        XCTAssertEqual(engine.autoAnswered[id], true); XCTAssertFalse(engine.muted.contains(id))
    }
    func testAnInterComCallFromSomeoneNotOnTheListKeepsRinging() throws {
        try registered(account("7100") { $0.autoAnswer = true; $0.autoAnswerFrom = "7001, 7002" }); _ = http("/invite?user=7100&autoanswer=1")
        try waitFor("incoming call") { onlyCall?.incoming == true }; pause(1)
        XCTAssertEqual(onlyCall?.connected, false); XCTAssertTrue(engine.autoAnswered.isEmpty)
    }
    func testAnOrdinaryCallIsNotAnsweredEvenWithAutoAnswerOn() throws {
        try registered(account("7100") { $0.autoAnswer = true }); _ = http("/invite?user=7100")
        try waitFor("incoming call") { onlyCall?.incoming == true }; pause(1)
        XCTAssertEqual(onlyCall?.connected, false, "no auto-answer header, so it rings")
    }
    func testRemovingAnAccountWhileItsCallIsStillRingingEndsTheCallAndDoesNotCrash() throws {
        let a = try registered(account("7100")); dial(a, "1004"); try waitServer("INVITE 1004"); try waitFor("the call") { !engine.calls.isEmpty }
        engine.unregister(a.id)                                        // PJSIP crashed when an account went away under a call that was still setting up
        try waitFor("the call to end") { engine.calls.isEmpty }
        let again = try registered(account("7101")); dial(again, "1001"); try waitServer("INVITE 1001")        // and the engine still works
    }
    // ZRTP, against tests/zrtp/zrtp_peer.c (started by the mock PBX on its media port): the keys are agreed on the media path, both sides show the same code, and SRTP flows
    // the other side chooses the order of the m= lines: audio that is not the first stream must still be encrypted
    func testZrtpProtectsTheAudioWhenAnotherStreamIsOfferedFirst() throws {
        try registered(account("7100", media: .zrtp)); _ = http("/invite?user=7100&reorder=1")
        try waitFor("incoming call") { engine.calls.first?.incoming == true }; engine.answer(engine.calls[0].id)
        try waitFor("ZRTP secure on our side") { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 1 }
        try waitServer("zrtp-peer: srtp-rx")
        XCTAssertFalse(serverLog().contains("zrtp-peer: media in the clear"), "nothing left in the clear\n\(serverLog())")
    }
    func testZrtpAgreesKeysAndMediaFlows() throws {
        let a = try registered(account("7100", media: .zrtp)); dial(a, "1001"); try waitServer("INVITE 1001")
        XCTAssertTrue(serverLog().contains("a=zrtp-hash:1.10"), "the offer says we speak ZRTP")
        try waitFor("ZRTP secure on our side") { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 1 }
        try waitServer("zrtp-peer: secure")
        // the peer sends SRTP of its own (this computer's simulator has no audio device, so the app itself sends none): what arrives is read and reaches the stream
        try waitFor("SRTP from the peer to be read by the stream") {
            var st = pjsua_stream_stat(); guard let id = engine.calls.first?.id, pjsua_call_get_stream_stat(id, 0, &st) == 0 else { return false }
            return st.rtcp.rx.pkt > 10 }
        let code = engine.calls.first.flatMap { engine.zrtp[$0.id]?.code } ?? ""
        XCTAssertEqual(code.count, 4); XCTAssertTrue(serverLog().contains("zrtp-peer: sas \(code)"), "both sides show the same code (\(code))\n\(serverLog())")
        try waitFor("the call to be shown as ZRTP-encrypted") { engine.calls.first.map { engine.encryption[$0.id] } == .some(.zrtp) }
    }
    // the extras of the account's ZRTP settings: the strongest algorithms (X448, SHA-512, AES-256) and the code as two words; the peer offers them too, so it is only the peer's own
    // Commit (it may start the exchange instead) that can bring the call back to the ordinary ones. Either way both sides agree and show the same code.
    func testZrtpWithTheStrongestAlgorithmsAndTheCodeAsWords() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = false; $0.zrtpStrongest = true; $0.zrtpWords = true }); dial(a, "1001")
        try waitFor("ZRTP secure on our side") { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 1 }
        try waitServer("zrtp-peer: algorithms")
        let code = engine.calls.first.flatMap { engine.zrtp[$0.id]?.code } ?? ""
        XCTAssertTrue(serverLog().contains("zrtp-peer: sas \(code)"), "both sides show the same code (\(code))\n\(serverLog())")
        let algos = serverLog().components(separatedBy: "\n").last { $0.contains("zrtp-peer: algorithms") } ?? ""
        XCTAssertTrue(algos.contains("X448 S512 B256") || algos.contains("X255 S256 B32"), "the strongest when we start, the ordinary ones when the peer does: \(algos)")
        XCTAssertEqual(code.contains(":"), algos.contains("B256"), "the code is two words exactly when B256 was chosen")
    }
    // Push (docs/PUSH.md), against the mock PBX's push relay: an account with push on is registered with its relay under the phone's push token, gets a wake-up address and a secret, is updated
    // when the token changes, registered again when the relay lost it, and removed when push is turned off; a wake-up registers again at once and the call that follows takes over the one shown to CallKit.
    func testPushRegistersWithTheRelayAndFollowsTheAccount() throws {
        let push = PushManager.shared, relay = "http://\(host):8099/relay", t1 = String(repeating: "ab", count: 32), t2 = String(repeating: "cd", count: 32)
        push.onToken(""); _ = http("/relay-forget"); _ = http("/clear")
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = relay }
        push.onToken(t1)
        try waitServer("RELAY register platform=apns token=\(t1)")
        try waitFor("the account to hold its push id") { self.accounts.account(a.id)?.pushId.hasPrefix("mock-push-") == true }
        let id = accounts.account(a.id)!.pushId, info = push.wakeInfo(accounts.account(a.id)!)
        XCTAssertEqual(info?.url, "\(relay)/v1/wake/\(id)"); XCTAssertTrue(info?.secret.hasPrefix("mock-secret-") == true)
        try waitFor("the status to say registered") { push.status[a.id]?.hasPrefix("Registered") == true }
        push.onToken(t2); try waitServer("RELAY update \(id) platform=apns token=\(t2)")
        _ = http("/relay-forget"); push.onToken(t1)                       // the relay lost the record: the next change registers again
        try waitFor("a new record") { let p = self.accounts.account(a.id)?.pushId ?? ""; return !p.isEmpty && p != id }
        let id2 = accounts.account(a.id)!.pushId
        // a wake-up: L1ne registers again at once; the INVITE that follows takes over the call reported for the push
        try registered(a); _ = http("/clear"); let before = push.wakeups, adopted = CallKitManager.shared.adoptedWakeCalls
        var done = false; push.handleWake { done = true }
        try waitFor("PushKit's completion") { done }; XCTAssertEqual(push.wakeups, before + 1); XCTAssertEqual(CallKitManager.shared.pendingWakeCalls, 1)
        try waitServer("REGISTER 7100")
        _ = http("/invite?user=7100")
        try waitFor("the INVITE to take over the push call") { CallKitManager.shared.adoptedWakeCalls == adopted + 1 && CallKitManager.shared.pendingWakeCalls == 0 }
        engine.hangupAll()
        // turning push off removes the record at once and the account forgets it
        var cur = accounts.account(a.id)!; cur.pushMode = .none; accounts.save(cur, secret: nil)
        try waitServer("RELAY delete \(id2)"); try waitFor("the push id to go") { self.accounts.account(a.id)?.pushId == "" }
        XCTAssertNil(push.wakeInfo(accounts.account(a.id)!))
    }
    // The PBX push key: the id and the secret are worked out from the key and the extension (the PBX's one hook computes the same), so nothing is copied per extension.
    func testPushWithThePbxKeyRegistersTheDerivedIdAndSecret() throws {
        let push = PushManager.shared, relay = "http://\(host):8099/relay", t1 = String(repeating: "ab", count: 32), t2 = String(repeating: "cd", count: 32), key = "pbx-push-key-0123456789abcdef"
        push.onToken(""); _ = http("/relay-forget"); _ = http("/clear")
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = relay }
        Keychain.set("short", for: a.id.uuidString + ".pushkey"); push.onToken(t1)
        try waitFor("the status to ask for a proper key") { push.status[a.id]?.contains("PBX push key") == true }
        Keychain.set(key, for: a.id.uuidString + ".pushkey"); push.sync()
        let id = PushKey.pushId(key, extension: "7100")
        try waitServer("RELAY register-chosen \(id) platform=apns token=\(t1) (new)")
        XCTAssertEqual(id, "3221b074d0777cf1e8d75c107dd58845cbbea58f", "the id the PBX hook will compute for extension 7100")
        try waitFor("the account to hold the derived id") { self.accounts.account(a.id)?.pushId == id }
        try waitFor("the status to say registered") { push.status[a.id]?.hasPrefix("Registered") == true }
        push.onToken(t2); try waitServer("RELAY register-chosen \(id) platform=apns token=\(t2) (again)")
        var cur = accounts.account(a.id)!; cur.pushMode = .none; accounts.save(cur, secret: nil)
        try waitServer("RELAY delete \(id)"); try waitFor("the push id to go") { self.accounts.account(a.id)?.pushId == "" }
    }
    // Taking the PBX key away: the record made from it goes, and the account registers on its own (an address and a secret to copy), as an account without a key does.
    func testPushWithoutAKeyGetsItsOwnRecordAndTakingTheKeyAwayMovesIt() throws {
        let push = PushManager.shared, relay = "http://\(host):8099/relay", t1 = String(repeating: "ab", count: 32), key = "pbx-push-key-0123456789abcdef"
        push.onToken(""); _ = http("/relay-forget"); _ = http("/clear")
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = relay }
        Keychain.set(key, for: a.id.uuidString + ".pushkey"); push.onToken(t1)
        let derived = PushKey.pushId(key, extension: "7100"); try waitServer("RELAY register-chosen \(derived)")
        Keychain.delete(a.id.uuidString + ".pushkey"); push.sync()
        try waitServer("RELAY delete \(derived)"); try waitServer("RELAY register platform=apns token=\(t1)")
        try waitFor("an id of its own") { self.accounts.account(a.id)?.pushId.hasPrefix("mock-push-") == true }
        XCTAssertNotNil(push.wakeInfo(accounts.account(a.id)!), "its own wake-up address and secret to copy")
    }
    // The app-wide push switch (on by default): off removes every account from the relay and keeps them off; on registers them again.
    func testTheAppWidePushSwitchOverridesTheAccounts() throws {
        let push = PushManager.shared, relay = "http://\(host):8099/relay"
        push.onToken(""); _ = http("/relay-forget"); _ = http("/clear")
        defer { settings.pushEnabled = true }
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = relay }; push.onToken(String(repeating: "ab", count: 32))
        try waitFor("a record") { self.accounts.account(a.id)?.pushId.hasPrefix("mock-push-") == true }; let id = accounts.account(a.id)!.pushId
        settings.pushEnabled = false
        try waitServer("RELAY delete \(id)"); try waitFor("the push id to go") { self.accounts.account(a.id)?.pushId == "" }
        try waitFor("the status to say why") { push.status[a.id]?.contains("whole app") == true }
        settings.pushEnabled = true; push.sync()
        try waitFor("a new record") { self.accounts.account(a.id)?.pushId.hasPrefix("mock-push-") == true }
    }
    // The iPhone's ordinary push token goes to the relay too (for the generic message, voicemail and missed-call alerts), and a changed one updates the record.
    func testPushSendsTheAlertTokenToTheRelayToo() throws {
        let push = PushManager.shared, relay = "http://\(host):8099/relay", t1 = String(repeating: "ab", count: 32), al1 = String(repeating: "12", count: 32), al2 = String(repeating: "34", count: 32)
        push.onToken(""); _ = http("/relay-forget"); _ = http("/clear")
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = relay }
        push.onAlertToken(al1); push.onToken(t1)
        try waitServer("RELAY register platform=apns token=\(t1)"); try waitServer("RELAY alert-token token=\(al1)")
        push.onAlertToken(al2); try waitServer("RELAY alert-token token=\(al2)")
        push.onAlertToken(""); _ = a
    }
    // Any text received by an account shows its messaging check as working, for that account only.
    func testAnyReceivedTextMakesThatAccountsMessagingCheckSucceed() throws {
        let a = try registered(account("7100")), b = try registered(account("7102"))
        XCTAssertNotEqual(engine.messagingCheck[a.id], .working, "nothing received yet")
        _ = http("/text?user=7100&text=hello%20there")
        try waitFor("the check for that account to say it works") { self.engine.messagingCheck[a.id] == .working }
        XCTAssertNotEqual(engine.messagingCheck[b.id], .working, "the other account is unchanged")
        XCTAssertNil(engine.messagingNote[a.id])
    }
    // a relay address that would send the secret in the clear is not used (the test build allows plain http only for a private address, so a public one proves the rule)
    func testPushRefusesARelayThatIsNotSecure() throws {
        let push = PushManager.shared; push.onToken(""); _ = http("/clear")
        let a = account("7100") { $0.pushMode = .on; $0.pushRelay = "http://push.example.org" }
        push.onToken(String(repeating: "ef", count: 32))
        try waitFor("the status to say what is wrong") { push.status[a.id]?.contains("not a usable relay address") == true }
        pause(0.5); XCTAssertFalse(serverSaw("RELAY register"), "nothing was sent")
    }
    // GoClear (switching an encrypted call to unencrypted on purpose), against the same peer, which accepts it
    private func zrtpState() -> SIPEngine.ZrtpState? { engine.calls.first.flatMap { engine.zrtp[$0.id] } }
    func testZrtpWeCanSwitchTheCallToUnencryptedAndTheOtherSideIsTold() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = false }); dial(a, "1001"); try waitServer("zrtp-peer: secure")
        try waitFor("the switch to be possible") { zrtpState()?.state == 1 && zrtpState()?.canGoClear == true }
        guard let id = engine.calls.first?.id else { return XCTFail("no call") }
        XCTAssertTrue(engine.goUnencrypted(id))
        try waitFor("our side to be unencrypted") { zrtpState()?.state == 3 && zrtpState()?.clearedByUs == true }
        try waitServer("zrtp-peer: cleared by_us=0")
        try waitFor("the call to show it is not encrypted") { engine.encryption[id] == SIPEngine.CallSecurity.none }
        XCTAssertEqual(zrtpState()?.clearState, 2, "media flows: we asked for it")
    }
    func testZrtpTheSwitchIsNotOfferedWhenEncryptionIsRequired() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = true }); dial(a, "1001"); try waitServer("zrtp-peer: secure")
        try waitFor("ZRTP secure") { zrtpState()?.state == 1 }; pause(1)
        XCTAssertEqual(zrtpState()?.canGoClear, false)
        if let id = engine.calls.first?.id { XCTAssertFalse(engine.goUnencrypted(id)) }
        XCTAssertFalse(serverLog().contains("zrtp-peer: cleared"))
    }
    func testZrtpTheOtherSideSwitchingToUnencryptedWaitsForTheUserWhoCanContinueOrHangUp() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = false; $0.zrtpAllowClear = true }); dial(a, "1001"); try waitServer("zrtp-peer: secure")
        try waitFor("ZRTP secure") { zrtpState()?.state == 1 }
        _ = http("/peer-goclear")
        try waitFor("the switch to arrive") { zrtpState()?.state == 3 }
        XCTAssertEqual(zrtpState()?.clearedByUs, false); XCTAssertEqual(zrtpState()?.clearState, 1, "nothing is sent until the person decides")
        try waitServer("zrtp-peer: cleared by_us=1")
        guard let id = engine.calls.first?.id else { return XCTFail("no call") }
        func received() -> Int { var st = pjsua_stream_stat(); return pjsua_call_get_stream_stat(id, 0, &st) == 0 ? Int(st.rtcp.rx.pkt) : -1 }
        pause(1); let before = received()                   // the peer's tone in the clear is held back until the person decides
        engine.continueUnencrypted(id)
        XCTAssertEqual(zrtpState()?.clearState, 2)
        try waitFor("the peer's media, now in the clear, to reach the stream") { received() > before + 10 }
    }
    func testZrtpTheOtherSideCannotSwitchToUnencryptedUnlessTheAccountAllowsIt() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = false }); dial(a, "1001"); try waitServer("zrtp-peer: secure")
        try waitFor("ZRTP secure") { zrtpState()?.state == 1 }
        _ = http("/peer-goclear"); pause(2)
        XCTAssertEqual(zrtpState()?.state, 1, "still encrypted"); XCTAssertFalse(serverLog().contains("zrtp-peer: cleared"))
        XCTAssertTrue(serverLog().contains("asking to go clear: 0"), "the peer was not even allowed to ask: we never said we accept it\n\(serverLog())")
    }
    // An Asterisk-style PBX (1008: bridges the media itself, rewrites RTP headers and drops anything that is not RTP, which is all of ZRTP) and one with direct media on (1009: the same,
    // then re-INVITEs the phones to talk to each other). ZRTP cannot work through the first; it works as soon as the media goes direct.
    func testZrtpThroughAnAsteriskStyleBridgeFallsBackToUnencryptedWhenNotRequired() throws {
        let a = try registered(account("7100", media: .zrtp)); dial(a, "1008"); try waitServer("INVITE 1008")
        try waitFor("ZRTP to be given up", seconds: 25) { zrtpState()?.state == 2 }
        XCTAssertEqual(engine.calls.count, 1, "the call goes on")
        try waitServer("asterisk-bridge: dropped a packet that is not RTP (first byte 10", seconds: 5)          // the bridge dropped ZRTP, as Asterisk does
        XCTAssertFalse(serverLog().contains("zrtp-peer: secure"))
        try waitFor("the call to be shown as not encrypted") { engine.calls.first.flatMap { engine.encryption[$0.id] } == SIPEngine.CallSecurity.none }
    }
    func testZrtpThroughAnAsteriskStyleBridgeEndsTheCallWhenRequired() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = true }); dial(a, "1008"); try waitServer("INVITE 1008"); try waitFor("the call") { !engine.calls.isEmpty }
        try waitFor("the call to be ended because ZRTP could not be agreed", seconds: 25) { engine.calls.isEmpty }
        XCTAssertTrue(serverSaw("BYE")); XCTAssertNotNil(engine.notice)
    }
    func testZrtpWorksWhenAnAsteriskStylePbxMovesTheMediaDirectly() throws {
        let a = try registered(account("7100", media: .zrtp)); dial(a, "1009"); try waitServer("INVITE 1009")
        try waitServer("re-INVITE to phone", seconds: 5)
        try waitFor("ZRTP secure once the media goes direct", seconds: 20) { zrtpState()?.state == 1 }
        try waitServer("zrtp-peer: secure")
    }
    func testZrtpRequiredEndsTheCallWhenThePeerHasNoZrtp() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.mediaMandatory = true }); dial(a, "1007"); try waitServer("INVITE 1007"); try waitFor("the call") { !engine.calls.isEmpty }
        try waitFor("the call to be ended because ZRTP never came", seconds: 25) { engine.calls.isEmpty }
        XCTAssertTrue(serverSaw("BYE"))
    }
    func testZrtpWhenAvailableKeepsTheCallInTheClearIfThePeerHasNoZrtp() throws {
        let a = try registered(account("7100", media: .zrtp)); dial(a, "1007"); try waitServer("INVITE 1007")
        try waitFor("ZRTP to be given up", seconds: 25) { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 2 }
        XCTAssertEqual(engine.calls.count, 1, "the call goes on")
        try waitFor("the call to be shown as not encrypted") { engine.calls.first.flatMap { engine.encryption[$0.id] } == SIPEngine.CallSecurity.none }
    }
    // SRV records: a server named without a port is looked up with SRV first (its answer gives the real host and port), then by its plain address
    private func withMockDNS(_ body: () throws -> Void) rethrows {
        _ = http("/dns?ip=\(host)"); _ = l1ne_dns_set("\(host):5354")          // the mock PBX's DNS server
        defer { engine.applyDNS() }                                              // back to the phone's own
        try body()
    }
    func testAServerNameWithTheUsualPortIsFoundThroughItsSrvRecord() throws {
        try withMockDNS {
            let a = account("7100") { $0.domain = "mock-srv.test"; $0.changeTransport(to: .tcp) }
            XCTAssertEqual(a.serverURI, "sip:mock-srv.test;transport=tcp", "no port: so SRV is used")
            try registered(a)
            try waitServer("DNS SRV _sip._tcp.mock-srv.test"); try waitServer("DNS A pbx.mock-srv.test")
        }
    }
    func testAServerNameWithNoSrvRecordFallsBackToItsAddress() throws {
        try withMockDNS {
            let a = account("7100") { $0.domain = "mock-a.test"; $0.changeTransport(to: .tcp) }
            try registered(a)
            try waitServer("DNS SRV _sip._tcp.mock-a.test"); try waitServer("DNS A mock-a.test")
        }
    }
    func testOpusIsOfferedFirstAndACallCanUseIt() throws {
        XCTAssertEqual(engine.availableCodecs().first?.name.lowercased(), "opus", "Opus is first until you move it")
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001")
        XCTAssertTrue(serverLog().contains("opus/48000/2"), "the offer lists Opus")
        engine.hangupAll(); try waitFor("the first call to end") { engine.calls.isEmpty }
        dial(a, "1010"); try waitServer("INVITE 1010"); try waitFor("the call to be answered") { engine.calls.first?.connected == true }
        guard let id = engine.calls.first?.id else { return XCTFail("no call") }
        var buf = [CChar](repeating: 0, count: 32); l1ne_call_codec_name(id, &buf, buf.count); let name = String(cString: buf)
        XCTAssertEqual(name.lowercased(), "opus", "the PBX chose Opus and the call uses it")
    }
    func testADisabledCodecIsNotOffered() throws {
        let all = engine.availableCodecs().map(\.id); XCTAssertTrue(all.contains { $0.hasPrefix("PCMA/") })
        settings.codecsOff = all.filter { !$0.hasPrefix("PCMA/") }; engine.applyCodecs()
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001")
        let line = serverLog().components(separatedBy: "\n").first { $0.contains("INVITE 1001") } ?? ""
        XCTAssertTrue(line.contains("PCMA"), line); XCTAssertFalse(line.contains("PCMU"), line); XCTAssertFalse(line.contains("G722"), line)
    }
    func testTheCodecOrderIsTheOrderOffered() throws {
        let ids = engine.availableCodecs().map(\.id)
        settings.codecOrder = [ids.first { $0.hasPrefix("PCMA/") }!] + ids.filter { !$0.hasPrefix("PCMA/") }; engine.applyCodecs()
        let a = try registered(account("7100")); dial(a, "1001"); try waitServer("INVITE 1001")
        let line = serverLog().components(separatedBy: "\n").first { $0.contains("INVITE 1001") } ?? ""
        let pcma = line.range(of: "PCMA")?.lowerBound, pcmu = line.range(of: "PCMU")?.lowerBound
        XCTAssertNotNil(pcma, line); if let pcma, let pcmu { XCTAssertLessThan(pcma, pcmu, line) }
    }
    /// pjsua has one STUN server for the whole app: an account that doesn't use STUN must not use another account's.
    func testAnAccountWithoutStunDoesNotUseAnotherAccountsStunServer() throws {
        let withStun = try registered(account("7100") { $0.stunServer = "\(host):3478"; $0.iceEnabled = true })
        dial(withStun, "1001"); try waitServer("INVITE 1001", seconds: 15)           // the INVITE goes out once the address gathering (STUN) is done
        XCTAssertTrue(serverSaw("STUN binding request"), "the account with STUN asked the STUN server")
        engine.hangupAll(); try waitFor("the first call to end") { engine.calls.isEmpty }
        pause(1.5)                                                                  // the first account's last messages arrive before the log is cleared
        _ = http("/clear")
        let plain = try registered(account("7101")); dial(plain, "1001"); try waitServer("INVITE 1001")
        pause(1.5)
        XCTAssertFalse(serverSaw("STUN binding request"), "the account without STUN made no STUN request")
    }
    /// Needs a real TURN server (the fake PBX only does STUN): tests/mock/run-turn-test.sh starts one and sets L1NE_TURN to its host:port.
    func testATurnServerGivesTheOfferARelayAddress() throws {
        guard let turn = ProcessInfo.processInfo.environment["L1NE_TURN"], !turn.isEmpty else { throw XCTSkip("needs a TURN server: run tests/mock/run-turn-test.sh") }
        let a = account("7100") { $0.stunServer = turn; $0.iceEnabled = true; $0.turnEnabled = true; $0.turnUser = "l1ne" }
        accounts.save(a, secret: nil, turnSecret: "turnpass")
        try registered(a); dial(a, "1001"); try waitServer("INVITE 1001", seconds: 15)
        XCTAssertTrue(serverLog().contains("typ relay"), "the offer carries a relayed candidate from the TURN server")
        XCTAssertTrue(serverLog().contains("typ host"), "and still the phone's own address")
    }
    // ZRTP with ICE on (and TURN, when there is a server): the key exchange rides over the ICE transport, as it must on a PBX with ICE/TURN set up.
    // The mock peer is not an ICE agent, so the call itself goes to its plain address, but the ICE transport sits under ZRTP and relayed candidates are offered.
    func testZrtpAgreesKeysWithIceOn() throws {
        let a = try registered(account("7100", media: .zrtp) { $0.stunServer = "\(host):3478"; $0.iceEnabled = true }); dial(a, "1001"); try waitServer("INVITE 1001")
        XCTAssertTrue(serverLog().contains("a=ice-ufrag") || serverLog().contains("typ host"), "ICE is on in the offer")
        try waitFor("ZRTP secure over the ICE transport") { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 1 }
        try waitServer("zrtp-peer: secure")
    }
    func testZrtpAgreesKeysWithIceAndTurnOn() throws {
        guard let turn = ProcessInfo.processInfo.environment["L1NE_TURN"], !turn.isEmpty else { throw XCTSkip("needs a TURN server: run tests/mock/run-turn-test.sh") }
        let a = account("7100", media: .zrtp) { $0.stunServer = turn; $0.iceEnabled = true; $0.turnEnabled = true; $0.turnUser = "l1ne" }
        accounts.save(a, secret: nil, turnSecret: "turnpass")
        try registered(a); dial(a, "1001"); try waitServer("INVITE 1001", seconds: 15)
        XCTAssertTrue(serverLog().contains("typ relay"), "the offer carries a relayed candidate")
        try waitFor("ZRTP secure with TURN on", seconds: 20) { engine.calls.first.flatMap { engine.zrtp[$0.id]?.state } == 1 }
        try waitServer("zrtp-peer: secure")
    }
    func testAStunServerIsAskedForThePublicAddress() throws {
        let a = try registered(account("7100") { $0.stunServer = "\(host):3478"; $0.iceEnabled = true }); dial(a, "1001"); try waitServer("INVITE 1001")
        try waitFor("the STUN server to be contacted", seconds: 15) { serverSaw("STUN binding request") }
    }
    func testIceAddsCandidatesToTheOffer() throws {
        let a = try registered(account("7100") { $0.stunServer = "\(host):3478"; $0.iceEnabled = true }); dial(a, "1001"); try waitServer("INVITE 1001")
        let l = serverLog(); XCTAssertTrue(l.contains("a=candidate") || l.contains("a=ice-ufrag"), l)
    }

    // MARK: texts and voicemail

    func testATextIsSent() throws {
        let a = try registered(account("7100"))
        XCTAssertTrue(engine.sendMessage("hello from L1ne", to: ThreadTarget(accountID: a.id, peer: "7200@\(host)")))
        try waitServer("MESSAGE from phone: 7100 -> 7200 | hello from L1ne")
    }
    func testATextIsReceived() throws {
        try registered(account("7100")); let before = MessageStore.shared.conversations.reduce(0) { $0 + $1.messages.count }
        _ = http("/text?user=7100&text=ping%20from%20the%20pbx")
        try waitFor("the text") { MessageStore.shared.conversations.reduce(0) { $0 + $1.messages.count } > before }
        XCTAssertTrue(MessageStore.shared.conversations.contains { $0.messages.contains { $0.text == "ping from the pbx" } })
    }
    func testMessageWaitingShowsNewVoicemail() throws {
        let a = try registered(account("7100")); try waitServer("SUBSCRIBE message-summary"); try waitFor("3 new") { engine.voicemail[a.id] == 3 }
    }

    // MARK: the login check the QR / setup-link screen runs before it keeps an account (and the Welcome form's rule)

    private func unsaved(_ user: String) -> Account { makeAccount(user) }
    func testLoginCheckLetsAGoodLoginThroughAndSavesNothing() async {
        let a = unsaved("7100"); let why = await LoginCheck.verify(a, secret: "secret", engine: engine)
        XCTAssertNil(why); XCTAssertFalse(accounts.accounts.contains { $0.id == a.id }, "the check must not save the account"); engine.unregister(a.id)
    }
    func testLoginCheckRefusesAWrongPasswordInPlainWords() async {
        let a = unsaved("7100"); let why = await LoginCheck.verify(a, secret: "wrong", engine: engine)
        XCTAssertEqual(why, "The PBX refused that username or password. Check them and try again."); XCTAssertNil(engine.registration[a.id], "a refused account must not stay registered")
    }
    func testLoginCheckSaysWhenTheExtensionDoesNotExist() async {
        let a = unsaved("7104"); let why = await LoginCheck.verify(a, secret: "secret", engine: engine)
        XCTAssertEqual(why, "The PBX doesn't know that username or extension."); XCTAssertNil(engine.registration[a.id])
    }
    func testLoginCheckSaysWhenTheServerCannotBeReached() async {
        let a = unsaved("7105"); let why = await LoginCheck.verify(a, secret: "secret", engine: engine)
        XCTAssertEqual(why, "Couldn't reach the PBX. Check the server name and your connection."); XCTAssertNil(engine.registration[a.id])
    }
    func testLoginCheckGivesUpWhenTheServerNeverAnswers() async {
        let a = unsaved("7106"); let why = await LoginCheck.verify(a, secret: "secret", engine: engine, timeout: 4)
        XCTAssertNotNil(why); XCTAssertTrue(why?.contains("didn't answer") == true, why ?? ""); XCTAssertNil(engine.registration[a.id])
    }
}
