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

    func testAnAccountHasNoPushUntilItIsTurnedOnAndOldSavedAccountsLoad() throws {
        XCTAssertEqual(Account().pushMode, .none); XCTAssertEqual(Account().pushRelay, ""); XCTAssertEqual(Account().pushId, "")
        var a = Account(); a.pushMode = .webhook; a.pushRelay = "https://push.example.org"; a.pushId = "id1"
        let back = try JSONDecoder().decode(Account.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.pushMode, .webhook); XCTAssertEqual(back.pushRelay, "https://push.example.org"); XCTAssertEqual(back.pushId, "id1")
        let old = try JSONDecoder().decode(Account.self, from: Data(#"{"username":"7100","pushGateway":"x"}"#.utf8))
        XCTAssertEqual(old.pushMode, .none); XCTAssertEqual(old.username, "7100")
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
