import XCTest
@testable import L1ne

/// Push (docs/PUSH.md) without a network: the relay address rules, the ledger of calls reported because of a push, and what an account remembers. The relay itself is exercised in WireTests.
final class PushTests: XCTestCase {
    func testRelayAddressesAreCleanedAndChecked() {
        XCTAssertEqual(RelayURL.clean("  https://push.example.org/ "), "https://push.example.org")
        XCTAssertEqual(RelayURL.clean("https://push.example.org:8443/relay/"), "https://push.example.org:8443/relay")
        for bad in ["", "push.example.org", "ftp://push.example.org", "https://", "https://push example.org", "https://a.org/x?y=1"] { XCTAssertNil(RelayURL.clean(bad), bad) }
    }
    func testPlainHttpIsOffUnlessAskedForAndThenOnlyForYourOwnNetwork() {
        XCTAssertNil(RelayURL.clean("http://10.0.2.2:8099/relay"), "a release build takes https only: the wake-up secret must not cross a network unprotected")
        XCTAssertNil(RelayURL.clean("http://push.example.org", localHTTP: true), "http on the internet would send the secret in the clear")
        XCTAssertNil(RelayURL.clean("http://8.8.8.8:8080", localHTTP: true), "a public address")
        for u in ["http://localhost:8080", "http://10.0.2.2:8099/relay", "http://192.168.1.20:8080", "http://172.20.0.5", "http://relay.home.arpa", "http://nas.local:8080", "http://[::1]:8080", "http://127.0.0.1:9"] {
            XCTAssertEqual(RelayURL.clean(u, localHTTP: true), u, u) }
        XCTAssertNil(RelayURL.clean("http://172.32.0.1", localHTTP: true)); XCTAssertNil(RelayURL.clean("http://192.169.1.1", localHTTP: true))
    }
    func testEveryBuildUsesTheBuiltInRelayAndDebugBuildsHonourTheAccountsOwn() {
        XCTAssertEqual(RelayURL.defaultRelay, "https://push.l1ne.livenet.host")
        var a = Account(); XCTAssertEqual(RelayURL.relay(for: a), "https://push.l1ne.livenet.host")
        a.pushRelay = "http://127.0.0.1:8099/relay"; XCTAssertEqual(RelayURL.relay(for: a), "http://127.0.0.1:8099/relay", "a debug build: the tests point it at this computer")
        a.pushRelay = "http://push.example.org"; XCTAssertNil(RelayURL.relay(for: a), "what is typed and not usable is not silently replaced")
    }
    func testTheIdAndSecretOfAnExtensionAreDerivedFromThePbxKey() {
        let k = "pbx-push-key-0123456789abcdef"            // the same vectors are checked in Kotlin, Python and the dialplan snippet
        XCTAssertEqual(PushKey.pushId(k, extension: "7100"), "3221b074d0777cf1e8d75c107dd58845cbbea58f"); XCTAssertEqual(PushKey.secret(k, extension: "7100"), "ea8209b49a1e942a5d143f47379b68519614612a")
        XCTAssertEqual(PushKey.pushId(k, extension: "1001"), "84d7837748758ee770cf78c2911cad49fa8f62b9"); XCTAssertEqual(PushKey.secret(k, extension: "1001"), "992078fd1babc3235fe32508ce531a21f1185ded")
        XCTAssertEqual(PushKey.pushId(k, extension: "7100"), PushKey.pushId("  \(k) ", extension: " 7100 "), "spaces around the key or the extension do not matter")
        XCTAssertFalse(PushKey.usable("short")); XCTAssertTrue(PushKey.usable(k))
    }
    func testTheWakeAddressIsTheRelayPlusThePushId() { XCTAssertEqual(RelayURL.wake("https://push.example.org/", "abc"), "https://push.example.org/v1/wake/abc") }

    func testAnAccountHasPushOffByDefaultAndOldSavedAccountsLoad() throws {
        XCTAssertEqual(Account().pushMode, .none); XCTAssertEqual(Account().pushRelay, ""); XCTAssertEqual(Account().pushId, "")
        var a = Account(); a.pushMode = .on; a.pushRelay = "https://push.example.org"; a.pushId = "id1"
        let back = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.pushMode, .on); XCTAssertEqual(back.pushRelay, "https://push.example.org"); XCTAssertEqual(back.pushId, "id1")
        for old in ["webhook", "proxy", "key", "on"] { XCTAssertEqual(try JSONDecoder().decode(Account.self, from: Data("{\"pushMode\":\"\(old)\"}".utf8)).pushMode, .on, old) }
        for off in ["none", "x"] { XCTAssertEqual(try JSONDecoder().decode(Account.self, from: Data("{\"pushMode\":\"\(off)\"}".utf8)).pushMode, .none, off) }
        let older = try JSONDecoder().decode(Account.self, from: Data(#"{"username":"7100","pushGateway":"x"}"#.utf8))
        XCTAssertEqual(older.pushMode, .none); XCTAssertEqual(older.username, "7100")
    }
    private func config(_ l1ne: String, _ p0: String = "", _ p1: String = "") -> Data {
        Data(("<config><section name=\"l1ne\">\(l1ne)</section><section name=\"proxy_0\"><entry name=\"reg_identity\">sip:7100@pbx.example.com</entry>\(p0)</section><section name=\"auth_info_0\"><entry name=\"username\">7100</entry><entry name=\"passwd\">pw</entry></section>" +
              "<section name=\"proxy_1\"><entry name=\"reg_identity\">sip:7101@pbx.example.com</entry>\(p1)</section><section name=\"auth_info_1\"><entry name=\"username\">7101</entry><entry name=\"passwd\">pw</entry></section></config>").utf8)
    }
    func testASetupFileWithNothingAboutPushLeavesItOff() throws {
        XCTAssertTrue(try Provisioning.parse(xml: config("")).accounts.allSatisfy { $0.account.pushMode == .none && $0.pushKey.isEmpty })
    }
    func testAKeyForAnAccountTurnsItsPushOnAndIsKept() throws {
        let r = try Provisioning.parse(xml: config("", "<entry name=\"l1ne_push_key\">ext-key-0123456789abcdefghij</entry>"))
        XCTAssertEqual(r.accounts[0].account.pushMode, .on); XCTAssertEqual(r.accounts[0].pushKey, "ext-key-0123456789abcdefghij")
        XCTAssertEqual(r.accounts[1].account.pushMode, .none, "the other extension in the file has no key: off"); XCTAssertEqual(r.accounts[1].pushKey, "")
    }
    func testASharedKeyInTheL1neSectionTurnsOnEveryAccountInTheFile() throws {
        let r = try Provisioning.parse(xml: config("<entry name=\"push_key\">pbx-push-key-0123456789abcdef</entry>"))
        XCTAssertTrue(r.accounts.allSatisfy { $0.account.pushMode == .on && $0.pushKey == "pbx-push-key-0123456789abcdef" })
    }
    func testPushCanBeSwitchedOnWithoutAKeyOrOffDespiteOne() throws {
        XCTAssertTrue(try Provisioning.parse(xml: config("<entry name=\"push\">1</entry>")).accounts.allSatisfy { $0.account.pushMode == .on && $0.pushKey.isEmpty })
        let r = try Provisioning.parse(xml: config("<entry name=\"push_key\">pbx-push-key-0123456789abcdef</entry>", "", "<entry name=\"l1ne_push\">0</entry>"))
        XCTAssertEqual(r.accounts[0].account.pushMode, .on); XCTAssertEqual(r.accounts[1].account.pushMode, .none); XCTAssertEqual(r.accounts[1].pushKey, "", "no key is kept for an account with push off")
        XCTAssertTrue(try Provisioning.parse(xml: config("<entry name=\"push\">0</entry><entry name=\"push_key\">pbx-push-key-0123456789abcdef</entry>")).accounts.allSatisfy { $0.account.pushMode == .none })
        XCTAssertTrue(try Provisioning.parse(xml: config("<entry name=\"push_key\">short</entry>")).notes.contains { $0.contains("too short") })
    }

    func testTheLedgerHandsEachWakeToOneInviteInTheOrderTheyCame() {
        var l = PushWakeLedger(); let t0 = Date(timeIntervalSince1970: 1000)
        let a = l.add(now: t0), b = l.add(now: t0 + 1)
        XCTAssertEqual(l.adopt()?.uuid, a); XCTAssertEqual(l.adopt()?.uuid, b); XCTAssertNil(l.adopt(), "an INVITE with no push announcing it is an ordinary call")
    }
    func testWhatThePersonChoseBeforeTheInviteArrivedIsKept() {
        var l = PushWakeLedger(); let a = l.add(), b = l.add()
        l.markAnswered(a); l.markDeclined(b)
        let p1 = l.adopt(), p2 = l.adopt()
        XCTAssertEqual(p1?.answered, true); XCTAssertEqual(p1?.declined, false); XCTAssertEqual(p2?.declined, true); XCTAssertEqual(p2?.answered, false)
    }
    func testAWakeNobodyAdoptsEndsAfterTwentySeconds() {
        var l = PushWakeLedger(); let t0 = Date(timeIntervalSince1970: 1000)
        let a = l.add(now: t0), b = l.add(now: t0 + 15)
        XCTAssertEqual(l.expire(now: t0 + 19), []); XCTAssertEqual(l.expire(now: t0 + 20), [a]); XCTAssertTrue(l.contains(b) && !l.contains(a))
        XCTAssertEqual(l.expire(now: t0 + 40), [b]); XCTAssertNil(l.adopt())
    }
}
