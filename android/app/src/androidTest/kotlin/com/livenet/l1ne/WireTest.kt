package com.livenet.l1ne

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import androidx.test.rule.GrantPermissionRule
import com.livenet.l1ne.core.Account
import com.livenet.l1ne.core.Media
import com.livenet.l1ne.core.Transport
import com.livenet.l1ne.data.*
import com.livenet.l1ne.sip.SipEngine
import org.junit.After
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.Socket
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlin.test.assertTrue

/**
 * L1ne's real SIP engine (PJSIP, not a stand-in) against the fake PBX in `tests/mock/pbx.py`, which has to be running on the computer
 * (`tests/mock/run-android-wire-tests.sh` does that). Each test registers an account, does one thing, and checks both what the engine
 * reports and what the server saw on the wire. The extension or number used picks the scenario; see the header of pbx.py.
 * The emulator reaches the computer as 10.0.2.2 (pass `-e pbx <ip>` to the runner for a phone on Wi-Fi).
 */
@RunWith(AndroidJUnit4::class)
class WireTest {
    @get:Rule val perms: GrantPermissionRule = GrantPermissionRule.grant(android.Manifest.permission.RECORD_AUDIO, android.Manifest.permission.CAMERA)

    companion object {
        private val args = InstrumentationRegistry.getArguments()
        val host: String = args.getString("pbx") ?: "10.0.2.2"
        lateinit var accounts: AccountStore; lateinit var settings: AppSettings; lateinit var engine: SipEngine
        lateinit var messages: MessageStore; lateinit var callLog: CallLogStore

        /** PJSIP can only be started once per process and the app has already started it, so the tests drive the app's own engine and stores.
         *  Run them on an emulator or a spare phone: they add and remove their own accounts but also touch the codec settings. */
        @BeforeClass @JvmStatic fun boot() {
            val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication
            accounts = app.store; settings = app.settings; messages = app.messages; callLog = app.callLog; engine = app.engine
            InstrumentationRegistry.getInstrumentation().runOnMainSync { engine.start(); accounts.accounts.value.toList().forEach { engine.unregister(it.id); accounts.remove(it.id) } }   // a clean slate: PJSIP has a fixed number of account slots
        }
    }

    private val made = ArrayList<Account>()
    private fun main(block: () -> Unit) = InstrumentationRegistry.getInstrumentation().runOnMainSync(block)

    /** An account for the fake PBX, not saved anywhere. */
    private fun draft(user: String, transport: Transport = Transport.TCP, media: Media = Media.NONE, build: (Account) -> Account = { it }): Account =
        build(Account(label = "mock $user", domain = host, username = user, media = media, mediaMandatory = false, pushMode = com.livenet.l1ne.core.PushMode.NONE).withTransport(transport))         // push is on for a new account in the app; the tests that are about push turn it on
    private fun account(user: String, password: String = "secret", transport: Transport = Transport.TCP, media: Media = Media.NONE, build: (Account) -> Account = { it }): Account {
        val a = draft(user, transport, media, build); accounts.save(a, password); made += a; return a
    }
    private fun register(a: Account) { main { engine.register(a) } }
    private fun status(a: Account) = engine.registration.value[a.id].orEmpty()
    private fun dial(a: Account, number: String, video: Boolean = false) { var ok = false; main { ok = engine.call(number, a, video = video) }; assertTrue(ok, "the engine refused to place the call to $number") }
    private fun registered(a: Account): Account { register(a); waitFor("register ${a.username}") { status(a) == "Registered" }; return a }
    private fun onlyCall() = engine.calls.value.singleOrNull()

    private fun waitFor(what: String, seconds: Int = 10, cond: () -> Boolean) {
        val end = System.currentTimeMillis() + seconds * 1000L
        while (System.currentTimeMillis() < end) { if (cond()) return; Thread.sleep(100) }
        throw AssertionError("timed out waiting for: $what\n--- server log ---\n${serverLog()}")
    }
    /** The fake PBX's log (plain HTTP over a raw socket: the app's network rules forbid cleartext through the normal URL classes). */
    private fun http(path: String): String = Socket(host, 8099).use { s ->
        s.soTimeout = 5000; s.getOutputStream().apply { write("GET $path HTTP/1.0\r\nHost: x\r\n\r\n".toByteArray()); flush() }
        s.getInputStream().readBytes().decodeToString().substringAfter("\r\n\r\n")
    }
    private fun serverLog() = http("/log")
    private fun serverSaw(text: String) = serverLog().contains(text)
    private fun waitServer(text: String, seconds: Int = 10) = waitFor("the server to log \"$text\"", seconds) { serverSaw(text) }

    @Before fun fresh() { waitFor("no calls left over") { engine.calls.value.isEmpty() }; http("/clear"); settings.codecsOff = emptySet(); settings.codecOrder = emptyList(); main { engine.applyCodecs() } }
    @After fun cleanUp() {
        main { engine.hangupAll() }; Thread.sleep(400)
        made.forEach { a -> main { engine.unregister(a.id) }; accounts.remove(a.id) }; made.clear()
    }

    // ---------------- registration ----------------
    @Test fun registersWithADigestLogin() { val a = registered(account("7100")); assertTrue(serverSaw("401 challenge")); assertTrue(serverSaw("REGISTER 7100 -> 200 OK")); assertEquals("Registered", status(a)) }
    @Test fun aWrongPasswordIsRefused() { val a = account("7100", password = "nope"); register(a); waitFor("403") { status(a).contains("403") }; assertTrue(status(a).startsWith("Not registered")) }
    @Test fun anUnknownExtensionIsRefused() { val a = account("7104"); register(a); waitFor("404") { status(a).contains("404") } }
    @Test fun aServerThatIsDownIsReported() { val a = account("7105"); register(a); waitFor("503") { status(a).contains("503") } }
    @Test fun aServerThatNeverAnswersStaysRegistering() { val a = account("7106"); register(a); Thread.sleep(4000); assertEquals("Registering…", status(a)) }
    @Test fun registersOverUdpToo() { registered(account("7100", transport = Transport.UDP)); assertTrue(serverSaw("via=udp")) }
    @Test fun aDisabledAccountDoesNotRegister() { val a = account("7100") { it.copy(enabled = false) }; register(a); Thread.sleep(1500); assertEquals("Off", status(a)); assertFalse(serverSaw("REGISTER")) }

    // ---------------- calls ----------------
    @Test fun anOutgoingCallIsAnsweredHeldResumedAndHungUp() {
        val a = registered(account("7100")); dial(a, "1001")
        waitFor("call answered") { onlyCall()?.active == true }; assertTrue(serverSaw("INVITE 1001")); waitServer("ACK")
        val id = onlyCall()!!.id
        main { engine.toggleHold(id) }; waitServer("dir=sendonly"); assertTrue(id in engine.held.value)
        main { engine.toggleHold(id) }; waitServer("dir=sendrecv")
        main { engine.hangup(id) }; waitServer("BYE"); waitFor("call gone") { engine.calls.value.isEmpty() }
        assertEquals(Direction.OUTGOING, callLog.records.value.first().direction)
    }
    // ---------------- video ----------------
    @Test fun aVideoCallOffersVideoAndShowsAPicture() {
        val a = registered(account("7100") { it.copy(videoEnabled = true) }); dial(a, "1011", video = true)
        waitFor("answered with video") { onlyCall()?.let { it.active && it.video } == true }
        assertTrue(serverSaw("m=video")); waitServer("VIDEO first packet", 20)
        waitFor("a picture size", 20) { com.livenet.l1ne.sip.Native.nVideoSize(onlyCall()!!.id, false) != 0 }
        val id = onlyCall()!!.id
        main { engine.toggleCamera(id) }; assertTrue(id in engine.cameraOff.value)
        main { engine.toggleHold(id) }; waitServer("dir=sendonly"); main { engine.toggleHold(id) }; waitServer("dir=sendrecv")
        waitFor("video back after hold") { onlyCall()?.video == true }
        main { engine.toggleCamera(id) }; assertFalse(id in engine.cameraOff.value)
        main { engine.hangup(id) }; waitFor("call gone") { engine.calls.value.isEmpty() }
        waitFor("the history to say it was a video call") { callLog.records.value.firstOrNull()?.video == true }
    }
    @Test fun videoCanBeAddedToAVoiceCall() {
        val a = registered(account("7100") { it.copy(videoEnabled = true) }); dial(a, "1011")
        waitFor("voice call up") { onlyCall()?.let { it.active && !it.video } == true }
        val id = onlyCall()!!.id
        main { engine.addVideo(id) }
        waitFor("video added") { onlyCall()?.video == true }
        waitServer("re-INVITE"); assertFalse(id in engine.cameraOff.value)
        main { engine.hangup(id) }; waitFor("call gone") { engine.calls.value.isEmpty() }
    }
    @Test fun videoAddedByTheOtherSideLeavesTheCameraOff() {
        val a = registered(account("7100") { it.copy(videoEnabled = true) }); dial(a, "1011")
        waitFor("voice call up") { onlyCall()?.let { it.active && !it.video } == true }
        val id = onlyCall()!!.id
        http("/addvideo")
        waitFor("their video is shown, our camera is off") { onlyCall()?.video == true && id in engine.cameraOff.value }
        waitServer("a=recvonly")
        main { engine.toggleCamera(id) }
        waitFor("camera on") { id !in engine.cameraOff.value && onlyCall()?.video == true }
        main { engine.hangup(id) }; waitFor("call gone") { engine.calls.value.isEmpty() }
    }
    @Test fun anAccountWithoutVideoNeverOffersIt() {
        val a = registered(account("7100")); dial(a, "1011"); waitFor("answered") { onlyCall()?.active == true }
        assertFalse(serverSaw("m=video")); assertFalse(onlyCall()!!.video)
    }
    @Test fun anOrdinaryCallIsVoiceOnlyEvenWithVideoOn() {
        val a = registered(account("7100") { it.copy(videoEnabled = true) }); dial(a, "1011"); waitFor("answered") { onlyCall()?.active == true }
        assertFalse(serverSaw("m=video")); assertFalse(onlyCall()!!.video)
    }
    @Test fun anIncomingVideoCallAnsweredByHandHasVideo() {
        registered(account("7100") { it.copy(videoEnabled = true) }); http("/invite?user=7100&video=1")
        waitFor("ringing") { onlyCall() != null }; main { engine.answer(onlyCall()!!.id) }
        waitFor("answered with video") { onlyCall()?.let { it.active && it.video } == true }
        waitServer("m=video"); assertFalse(serverSaw("m=video 0"))          // our answer takes the video: its port is not 0
        main { engine.hangup(onlyCall()!!.id) }; waitFor("call gone") { engine.calls.value.isEmpty() }
        waitFor("the history to say the incoming call was video") { callLog.records.value.firstOrNull()?.video == true }
    }
    @Test fun anIntercomCallNeverGetsVideo() {
        registered(account("7100") { it.copy(videoEnabled = true, autoAnswer = true) }); http("/invite?user=7100&autoanswer=1&video=1")
        waitFor("answered") { onlyCall()?.active == true }
        assertFalse(onlyCall()!!.video); assertTrue(serverSaw("m=video 0"))
    }
    @Test fun aZrtpAccountDoesNotOfferVideo() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(videoEnabled = true) }); dial(a, "1011", video = true); waitFor("answered") { onlyCall()?.active == true }
        assertFalse(serverSaw("m=video"))
    }
    @Test fun aBusyNumberEndsTheCall() { val a = registered(account("7100")); dial(a, "1002"); waitServer("486 Busy"); waitFor("call gone") { engine.calls.value.isEmpty() } }
    @Test fun aDeclinedCallEndsTheCall() { val a = registered(account("7100")); dial(a, "1006"); waitServer("603 Decline"); waitFor("call gone") { engine.calls.value.isEmpty() } }
    @Test fun anUnknownNumberEndsTheCall() { val a = registered(account("7100")); dial(a, "1005"); waitServer("-> 404"); waitFor("call gone") { engine.calls.value.isEmpty() } }
    @Test fun aRingingCallCanBeCancelled() {
        val a = registered(account("7100")); dial(a, "1004")
        waitFor("ringing") { onlyCall()?.let { it.state == 3 && it.ringing } == true }
        main { engine.hangup(onlyCall()!!.id) }; waitServer("CANCEL"); waitFor("call gone") { engine.calls.value.isEmpty() }
    }
    @Test fun earlyMediaThenAnswerWorks() { val a = registered(account("7100")); dial(a, "1003"); waitServer("183 early media"); waitFor("answered") { onlyCall()?.active == true } }
    @Test fun aCallCanBeTransferred() {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        main { engine.transfer(onlyCall()!!.id, "7200", a) }; waitServer("REFER Refer-To: sip:7200@$host")
    }
    @Test fun aTransferShowsItsProgressAndThenTheCallEnds() {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        val id = onlyCall()!!.id
        main { assertTrue(engine.transfer(id, "7200", a)) }
        assertTrue(engine.transferNote.value[id]?.startsWith("Transferring") == true, "the call screen says a transfer is under way as soon as it is asked for")
        waitFor("the call to end once the other side has taken over") { engine.calls.value.isEmpty() }
    }
    @Test fun aFailedTransferSaysSoAndTheCallGoesOn() {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        val id = onlyCall()!!.id
        main { assertTrue(engine.transfer(id, "7404", a)) }
        waitFor("the failure to be reported") { engine.transferNote.value[id]?.startsWith("Transfer failed: 404") == true }
        assertTrue(onlyCall()?.active == true, "the call is still there")
    }
    // ---- attended transfer: ask the new person first, with the caller on hold ----

    private fun consult(to: String): Pair<Int, Int> {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        val original = onlyCall()!!.id; var ok = false
        main { ok = engine.startConsult(original, to, a) }
        assertTrue(ok, "the consult call was placed")
        val consult = engine.consults.value.entries.first { it.value == original }.key
        assertTrue(original in engine.held.value, "the caller is put on hold while the new person is asked")
        return original to consult
    }
    @Test fun anAttendedTransferConnectsThemOnceTheNewPersonHasAnswered() {
        val (_, consult) = consult("7200")
        waitFor("the new person to answer") { engine.calls.value.firstOrNull { it.id == consult }?.active == true }
        main { assertTrue(engine.completeTransfer(consult)) }
        waitServer("Replaces=")                                                        // the caller is told to replace our call to the new person with theirs
        waitFor("both of our calls to end once the PBX has done it") { engine.calls.value.isEmpty() }
    }
    @Test fun cancellingAnAttendedTransferGoesBackToTheCaller() {
        val (original, consult) = consult("7200")
        waitFor("the new person to answer") { engine.calls.value.firstOrNull { it.id == consult }?.active == true }
        main { engine.cancelConsult(consult) }
        waitFor("the call to the new person to end") { engine.calls.value.size == 1 }
        waitFor("the caller to be taken off hold") { original !in engine.held.value }
        assertTrue(engine.calls.value.single().let { it.id == original && it.active })
    }
    @Test fun aConsultNobodyAnswersPutsYouBackWithTheCaller() {
        val (original, _) = consult("1002")                                            // 1002 is busy
        waitFor("the busy call to end") { engine.calls.value.size == 1 }
        waitFor("the caller to be taken off hold") { original !in engine.held.value }
        assertTrue(engine.transferNote.value[original]?.contains("back with this caller") == true)
    }
    @Test fun aQuickHoldThenResumeEndsUpResumed() {                      // the second tap comes while the first is still being negotiated
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        val id = onlyCall()!!.id
        main { engine.toggleHold(id); engine.toggleHold(id) }
        waitFor("the resume to reach the server") { serverLog().let { it.contains("dir=sendonly") && it.contains("dir=sendrecv") } }
        assertTrue(id !in engine.held.value, "the call is not left on hold")
    }
    @Test fun theVoicemailButtonDialsTheVoicemailNumber() { val a = registered(account("7100")); main { engine.callVoicemail(a.id) }; waitServer("INVITE *97") }
    @Test fun dialRulesChangeWhatIsDialled() { val a = registered(account("7100") { it.copy(dialStripPrefix = "9") }); dial(a, "91001"); waitServer("INVITE 1001") }
    @Test fun theSipLogShowsTheMessagesWithoutSecrets() {
        com.livenet.l1ne.core.SipLog.clear()
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001")
        waitFor("the log has the sign-in and the call") { val t = com.livenet.l1ne.core.SipLog.text(); t.contains("REGISTER sip:") && t.contains("INVITE sip:") }
        val t = com.livenet.l1ne.core.SipLog.text()
        assertTrue(t.contains("Authorization: [removed]"), "the digest header is removed")
        assertFalse(Regex("response=\"[0-9a-f]{8,}").containsMatchIn(t), "no digest response is left")
        assertFalse(t.contains("inline:") && !t.contains("inline:[removed]"), "no SRTP key is left")
    }
    private fun shell(cmd: String): String = InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(cmd).let { fd -> java.io.FileInputStream(fd.fileDescriptor).bufferedReader().readText() }

    /** Android only applies the speaker / earpiece / Bluetooth choice Telecom makes when Telecom owns the call's audio mode. Setting the mode in the app made the app the owner and every route change was ignored. */
    @Test fun theAppIsNotTheAudioModeOwnerOfACallTelecomHas() {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        Thread.sleep(1000)
        val dump = shell("dumpsys audio")
        val owner = Regex("""AudioModeInfo: mMode=\w+, mPid=(\d+)""").find(dump) ?: Regex("""mode owner[^\n]*mPid=(\d+)""", RegexOption.IGNORE_CASE).find(dump)
        org.junit.Assume.assumeTrue("this Android version's audio dump does not name the audio mode owner", owner != null)
        assertTrue(owner!!.groupValues[1].toInt() != android.os.Process.myPid(), "the app does not own the audio mode (pid ${owner.groupValues[1]})")
    }

    /** The speaker button: audio moves to the speaker through Telecom, and back to the earpiece. */
    @Test fun theSpeakerButtonSwitchesTheAudioToTheSpeakerAndBack() {
        val telecom = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).telecom
        com.livenet.l1ne.core.SipLog.clear()          // the log keeps the last 2500 entries; earlier tests would otherwise have pushed this one's lines out
        val a = registered(account("7100")); dial(a, "1001"); waitFor("answered") { onlyCall()?.active == true }
        waitFor("Telecom to offer the speaker") { telecom.routes.value.supported and android.telecom.CallAudioState.ROUTE_SPEAKER != 0 }
        val wasSpeaker = telecom.routes.value.speaker          // an emulator has no earpiece and starts on the speaker: nothing changes, so nothing is logged
        main { engine.setSpeaker(true) }; waitFor("the speaker is the active route") { telecom.routes.value.speaker }
        if (!wasSpeaker) assertTrue(com.livenet.l1ne.core.SipLog.text().contains("[audio]"), "the route changes are in the SIP log")
        if (telecom.routes.value.supported and android.telecom.CallAudioState.ROUTE_EARPIECE != 0) {        // an emulator has no earpiece to go back to
            main { engine.setSpeaker(false) }; waitFor("the earpiece is the active route again") { !telecom.routes.value.speaker }
        }
    }
    @Test fun anIncomingCallRingsIsAnsweredAndHangsUp() {
        registered(account("7100")); http("/invite?user=7100")
        waitFor("incoming call") { onlyCall()?.incoming == true }
        waitFor("the phone rings") { com.livenet.l1ne.sip.Ringer.isRinging }          // ringtone and vibration start with the incoming call
        main { engine.answer(onlyCall()!!.id) }; waitFor("answered") { onlyCall()?.active == true }; waitServer("ACK to phone")
        waitFor("the ringing stops once it is answered") { !com.livenet.l1ne.sip.Ringer.isRinging }
        main { engine.hangup(onlyCall()!!.id) }; waitServer("BYE"); waitFor("call gone") { engine.calls.value.isEmpty() }
    }

    // ---------------- what goes on the wire ----------------
    @Test fun noEncryptionOffersPlainRtp() { val a = registered(account("7100", media = Media.NONE)); dial(a, "1001"); waitServer("INVITE 1001"); val l = serverLog(); assertTrue("RTP/AVP" in l); assertFalse("a=crypto" in l) }
    @Test fun sdesOffersSrtpWithKeys() { val a = registered(account("7100", media = Media.SRTP_SDES)); dial(a, "1001"); waitServer("INVITE 1001"); val l = serverLog(); assertTrue("a=crypto:" in l && "AES_CM_128_HMAC_SHA1" in l, l.lines().first { "INVITE 1001" in it }) }   // optional SRTP offers keys on plain RTP/AVP; a mandatory (RTP/SAVP) offer needs TLS
    @Test fun dtlsOffersAFingerprint() { val a = registered(account("7100", media = Media.SRTP_DTLS)); dial(a, "1001"); waitServer("INVITE 1001"); val l = serverLog(); assertTrue("UDP/TLS/RTP/SAVP" in l && "a=fingerprint" in l) }
    // Push (docs/PUSH.md), against the mock PBX's push relay: an account with push on is registered with its relay under the phone's push address, gets a wake-up address and a secret,
    // is updated when the address changes, registered again when the relay lost it, and removed when push is turned off; a wake-up makes L1ne register again.
    @Test fun pushRegistersWithTheRelayAndFollowsTheAccount() {
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        val relay = "http://$host:8099/relay"; val ep1 = "https://ntfy.example.org/up/one"; val ep2 = "https://ntfy.example.org/up/two"
        main { push.onUnregistered() }; http("/relay-forget")
        val a = account("7100") { it.copy(pushMode = com.livenet.l1ne.core.PushMode.ON, pushRelay = relay) }
        main { push.onAddress(ep1) }
        waitServer("RELAY register platform=unifiedpush token=$ep1")
        waitFor("the account to hold its push id") { accounts.account(a.id)?.pushId?.startsWith("mock-push-") == true }
        val id = accounts.account(a.id)!!.pushId
        val info = push.wakeInfo(accounts.account(a.id)!!)
        assertEquals("$relay/v1/wake/$id", info?.first, "the wake-up address"); assertTrue(info?.second?.startsWith("mock-secret-") == true, "and the secret the relay gave")
        waitFor("the status to say registered") { push.status.value[a.id]?.startsWith("Registered") == true }
        main { push.onAddress(ep2) }; waitServer("RELAY update $id platform=unifiedpush token=$ep2")
        // the relay lost the record (it purges devices unused for 60 days): the next change registers again
        http("/relay-forget"); main { push.onAddress(ep1) }
        waitFor("a new record") { accounts.account(a.id)?.pushId.let { it != null && it.isNotEmpty() && it != id } }
        val id2 = accounts.account(a.id)!!.pushId
        // a wake-up registers the account again at once
        registered(a); http("/clear"); val before = push.wakeups.value
        main { push.onWake() }
        waitServer("REGISTER 7100"); assertEquals(before + 1, push.wakeups.value)
        // turning push off removes the record at once, and the account forgets it
        main { accounts.save(accounts.account(a.id)!!.copy(pushMode = com.livenet.l1ne.core.PushMode.NONE), null); push.sync() }
        waitServer("RELAY delete $id2"); waitFor("the push id to go") { accounts.account(a.id)?.pushId == "" }
        assertEquals(null, push.wakeInfo(accounts.account(a.id)!!), "no wake-up address once push is off")
    }
    // The PBX push key: the id and the secret are worked out from the key and the extension (the PBX's one hook computes the same), so nothing is copied per extension.
    @Test fun pushWithThePbxKeyRegistersTheDerivedIdAndSecret() {
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        val relay = "http://$host:8099/relay"; val ep = "https://ntfy.example.org/up/keyed"; val key = "pbx-push-key-0123456789abcdef"
        main { push.onUnregistered() }; http("/relay-forget"); http("/clear")
        val a0 = draft("7100", Transport.TCP, Media.NONE) { it.copy(pushMode = com.livenet.l1ne.core.PushMode.ON, pushRelay = relay) }
        accounts.putSecret("pushkey.${a0.id}", "short"); accounts.save(a0, "secret"); made += a0
        main { push.onAddress(ep) }
        waitFor("the status to ask for a proper key") { push.status.value[a0.id]?.contains("PBX push key") == true }
        accounts.putSecret("pushkey.${a0.id}", key); main { push.sync() }
        val id = com.livenet.l1ne.core.PushKey.pushId(key, "7100")
        waitServer("RELAY register-chosen $id platform=unifiedpush token=$ep (new)")
        assertEquals("3221b074d0777cf1e8d75c107dd58845cbbea58f", id, "the id the PBX hook will compute for extension 7100")
        waitFor("the account to hold the derived id") { accounts.account(a0.id)?.pushId == id }
        waitFor("the status to say registered") { push.status.value[a0.id]?.startsWith("Registered") == true }
        // a new push address: the same id and secret again, the token updated
        main { push.onAddress("https://ntfy.example.org/up/keyed2") }; waitServer("RELAY register-chosen $id platform=unifiedpush token=https://ntfy.example.org/up/keyed2 (again)")
        // turning it off removes the record (the relay says delete with the derived secret)
        main { accounts.save(accounts.account(a0.id)!!.copy(pushMode = com.livenet.l1ne.core.PushMode.NONE), null); push.sync() }
        waitServer("RELAY delete $id"); waitFor("the push id to go") { accounts.account(a0.id)?.pushId == "" }
    }
    // Taking the PBX key away: the record made from it goes, and the account registers on its own (an address and a secret to copy), as an account without a key does.
    @Test fun pushWithoutAKeyGetsItsOwnRecordAndTakingTheKeyAwayMovesIt() {
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        val relay = "http://$host:8099/relay"; val ep = "https://ntfy.example.org/up/own"; val key = "pbx-push-key-0123456789abcdef"
        main { push.onUnregistered() }; http("/relay-forget"); http("/clear")
        val a = draft("7100", Transport.TCP, Media.NONE) { it.copy(pushMode = com.livenet.l1ne.core.PushMode.ON, pushRelay = relay) }
        accounts.putSecret("pushkey.${a.id}", key); accounts.save(a, "secret"); made += a; main { push.onAddress(ep) }
        val derived = com.livenet.l1ne.core.PushKey.pushId(key, "7100"); waitServer("RELAY register-chosen $derived")
        accounts.putSecret("pushkey.${a.id}", ""); main { push.sync() }
        waitServer("RELAY delete $derived"); waitServer("RELAY register platform=unifiedpush token=$ep")
        waitFor("an id of its own") { accounts.account(a.id)?.pushId?.startsWith("mock-push-") == true }
        assertTrue(push.wakeInfo(accounts.account(a.id)!!) != null, "its own wake-up address and secret to copy")
    }
    // The app-wide push switch (on by default): off removes every account from the relay and keeps them off; on registers them again.
    @Test fun theAppWidePushSwitchOverridesTheAccounts() {
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        val relay = "http://$host:8099/relay"; val ep = "https://ntfy.example.org/up/wide"
        main { push.onUnregistered() }; http("/relay-forget"); http("/clear")
        try {
            val a = account("7100") { it.copy(pushMode = com.livenet.l1ne.core.PushMode.ON, pushRelay = relay) }; main { push.onAddress(ep) }
            waitFor("a record") { accounts.account(a.id)?.pushId?.startsWith("mock-push-") == true }; val id = accounts.account(a.id)!!.pushId
            main { settings.pushEnabled = false; push.sync() }
            waitServer("RELAY delete $id"); waitFor("the push id to go") { accounts.account(a.id)?.pushId == "" }
            waitFor("the status to say why") { push.status.value[a.id]?.contains("whole app") == true }
            main { settings.pushEnabled = true; push.sync() }
            waitFor("a new record") { accounts.account(a.id)?.pushId?.startsWith("mock-push-") == true }
        } finally { main { settings.pushEnabled = true } }
    }
    // a relay address that would send the secret in the clear is not used
    @Test fun pushRefusesARelayThatIsNotSecure() {
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        main { push.onUnregistered() }; http("/clear"); val a = account("7100") { it.copy(pushMode = com.livenet.l1ne.core.PushMode.ON, pushRelay = "http://push.example.org") }
        main { push.onAddress("https://ntfy.example.org/up/x") }
        waitFor("the status to say what is wrong") { push.status.value[a.id]?.contains("not a usable relay address") == true }
        Thread.sleep(500); assertFalse(serverSaw("RELAY register"), "nothing was sent")
    }
    // ZRTP, against tests/zrtp/zrtp_peer.c (started by the mock PBX on its media port)
    // Auto answer: only when the account has it on, the call asks for it, and the caller is allowed
    @Test fun anIntercomCallIsNotAnsweredByDefault() {
        registered(account("7100")); http("/invite?user=7100&autoanswer=1")
        waitFor("incoming call") { engine.calls.value.singleOrNull()?.incoming == true }; Thread.sleep(2000)
        assertFalse(engine.calls.value.single().active, "it keeps ringing: auto answer is off"); assertTrue(engine.autoAnswered.value.isEmpty())
    }
    @Test fun anIntercomCallIsAnsweredWithTheMicrophoneOffWhenTheAccountAllowsIt() {
        registered(account("7100") { it.copy(autoAnswer = true) }); http("/invite?user=7100&autoanswer=1")
        waitFor("the call to be answered by itself") { engine.calls.value.singleOrNull()?.active == true }
        val id = engine.calls.value.single().id
        assertEquals(false, engine.autoAnswered.value[id]); waitFor("the microphone to be off") { id in engine.muted.value }
        assertNotNull(engine.notice.value, "the person is told")
    }
    @Test fun anIntercomCallWithTheMicrophoneOnIsNotMuted() {
        registered(account("7100") { it.copy(autoAnswer = true, autoAnswerMic = true) }); http("/invite?user=7100&autoanswer=1")
        waitFor("the call to be answered by itself") { engine.calls.value.singleOrNull()?.active == true }; Thread.sleep(1000)
        val id = engine.calls.value.single().id; assertEquals(true, engine.autoAnswered.value[id]); assertFalse(id in engine.muted.value)
    }
    @Test fun anIntercomCallFromSomeoneNotOnTheListKeepsRinging() {
        registered(account("7100") { it.copy(autoAnswer = true, autoAnswerFrom = "7001, 7002") }); http("/invite?user=7100&autoanswer=1")
        waitFor("incoming call") { engine.calls.value.singleOrNull()?.incoming == true }; Thread.sleep(2000)
        assertFalse(engine.calls.value.single().active); assertTrue(engine.autoAnswered.value.isEmpty())
    }
    @Test fun anOrdinaryCallIsNotAnsweredEvenWithAutoAnswerOn() {
        registered(account("7100") { it.copy(autoAnswer = true) }); http("/invite?user=7100")
        waitFor("incoming call") { engine.calls.value.singleOrNull()?.incoming == true }; Thread.sleep(2000)
        assertFalse(engine.calls.value.single().active, "no auto-answer header, so it rings")
    }
    // the account's ZRTP extras: the strongest algorithms (X448, SHA-512, AES-256) and the code as two words. The peer offers them too, so only its own Commit (it may start the
    // exchange instead) can bring the call back to the ordinary ones. Either way both sides agree and show the same code.
    @Test fun zrtpWithTheStrongestAlgorithmsAndTheCodeAsWords() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = false, zrtpStrongest = true, zrtpWords = true) }); dial(a, "1001")
        waitFor("ZRTP secure on our side") { engine.zrtp.value.values.firstOrNull()?.state == 1 }
        waitServer("zrtp-peer: algorithms")
        val code = engine.zrtp.value.values.first().code
        assertTrue("zrtp-peer: sas $code" in serverLog(), "both sides show the same code ($code)\n${serverLog()}")
        val algos = serverLog().lines().last { "zrtp-peer: algorithms" in it }
        assertTrue("X448 S512 B256" in algos || "X255 S256 B32" in algos, "the strongest when we start, the ordinary ones when the peer does: $algos")
        assertEquals("B256" in algos, ':' in code, "the code is two words exactly when B256 was chosen")
    }
    // the other side chooses the order of the m= lines: audio that is not the first stream must still be encrypted
    @Test fun zrtpProtectsTheAudioWhenAnotherStreamIsOfferedFirst() {
        registered(account("7100", media = Media.ZRTP)); http("/invite?user=7100&reorder=1")
        waitFor("incoming call") { engine.calls.value.singleOrNull()?.incoming == true }; main { engine.answer(engine.calls.value.single().id) }
        waitFor("ZRTP secure on our side") { engine.zrtp.value.values.firstOrNull()?.state == 1 }
        waitServer("zrtp-peer: srtp-rx")
        assertTrue("zrtp-peer: media in the clear" !in serverLog(), "nothing left in the clear\n${serverLog()}")
    }
    @Test fun zrtpAgreesKeysAndBothSidesShowTheSameCode() {
        val a = registered(account("7100", media = Media.ZRTP)); dial(a, "1001"); waitServer("INVITE 1001")
        assertTrue("a=zrtp-hash:1.10" in serverLog(), "the offer says we speak ZRTP")
        waitFor("ZRTP secure on our side") { engine.zrtp.value.values.firstOrNull()?.state == 1 }
        waitServer("zrtp-peer: secure")
        waitFor("the call screen to show ZRTP (what the label is built from)", 8) { engine.encryption.value.values.firstOrNull() == com.livenet.l1ne.sip.SipEngine.Security.ZRTP }
        val code = engine.zrtp.value.values.first().code
        assertEquals(4, code.length); assertTrue("zrtp-peer: sas $code" in serverLog(), "both sides show the same code ($code)\n${serverLog()}")
    }
    @Test fun aNewlyAddedAccountBecomesTheOneThatDials() {
        val first = account("7100"); assertEquals(first.id, accounts.selected?.id)
        val second = account("7101"); assertEquals(second.id, accounts.selected?.id, "the new account is the default")
        accounts.save(first.copy(label = "renamed"), null); assertEquals(second.id, accounts.selected?.id, "changing an old account does not take the place of the default")
    }
    @Test fun aCallIdThatIsNotALiveCallIsIgnoredNotFatal() {
        // a call can end an instant before the app acts on it; PJSIP checks ids with an assertion that would abort the process, so the native layer must never pass one on
        val N = com.livenet.l1ne.sip.Native
        for (id in intArrayOf(-1, 0, 3, 77, 100000)) {
            N.nStats(id); N.nHangup(id); N.nAnswer(id, 200, true); N.nDtmf(id, "1"); N.nMute(id, true); N.nHold(id, true); N.nRecord(id, "/dev/null", true); N.nRecord(id, "", false)
            N.nXfer(id, "sip:x@y"); N.nXferReplaces(id, id + 1)
        }
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001"); waitFor("the call") { engine.calls.value.isNotEmpty() }
        N.nHangup(99); N.nStats(98)                                  // a wrong id while a real call is up
        assertEquals(1, engine.calls.value.size, "the real call is untouched")
    }
    // ---- presence ----
    @Test fun aWatchedContactShowsWhateverThePbxReportsAndStopsWhenUnwatched() {
        val contacts = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).contacts
        val address = "1001@$host"; val key = address.lowercase()
        val a = registered(account("7100")); http("/presence?user=1001&state=available")
        main { contacts.add("Presence Pat", address, a.id) }   // a new contact is watched without being asked
        try {
            waitFor("the first status") { engine.presence.value[key] == com.livenet.l1ne.sip.SipEngine.Presence.AVAILABLE }
            val P = com.livenet.l1ne.sip.SipEngine.Presence
            for ((state, expected) in listOf("busy" to P.BUSY, "ringing" to P.RINGING, "away" to P.AWAY, "offline" to P.OFFLINE, "available" to P.AVAILABLE)) {
                http("/presence?user=1001&state=$state"); waitFor("the status $state") { engine.presence.value[key] == expected }
            }
            main { settings.presenceContacts = false }
            waitFor("the status to go") { engine.presence.value[key] == null }
            waitServer("SUBSCRIBE presence 1001 expires=0")
            // the people in Recents are watched only when that switch is on
            main { callLog.add(com.livenet.l1ne.data.CallRecord(peer = address, accountID = a.id, direction = com.livenet.l1ne.data.Direction.OUTGOING, duration = 5)) }
            Thread.sleep(1500); assertNull(engine.presence.value[key])
            main { settings.presenceRecents = true }
            waitFor("the status of a person in Recents") { engine.presence.value[key] == com.livenet.l1ne.sip.SipEngine.Presence.AVAILABLE }
        } finally { main { settings.presenceRecents = false; settings.presenceContacts = true; callLog.removeAll() };  http("/presence?user=1001&state=available"); main { contacts.remove(contacts.contacts.value.filter { it.address == address }.map { it.id }.firstOrNull() ?: "") } }
    }

    // ---- conference calls and call waiting ----
    private fun twoCalls(): Triple<Account, Int, Int> {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("the first call to be answered") { engine.calls.value.firstOrNull()?.active == true }
        val first = engine.calls.value[0].id
        dial(a, "1001"); waitFor("the second call to be answered") { engine.calls.value.size == 2 && engine.calls.value.all { it.active } }
        return Triple(a, first, engine.calls.value.first { it.id != first }.id)
    }
    @Test fun aSecondCallPutsTheFirstOnHoldAndMergeJoinsThemInOneConference() {
        val (_, first, second) = twoCalls()
        waitFor("the first call to be on hold") { first in engine.held.value }
        assertTrue(engine.canMerge); assertTrue(engine.conference.value.isEmpty())
        main { engine.mergeCalls() }
        assertEquals(setOf(first, second), engine.conference.value.toSet())
        waitFor("both calls to be live again") { engine.held.value.isEmpty() }
        waitFor("the calls to hear each other") { com.livenet.l1ne.sip.Native.nConfConnected(first, second) && com.livenet.l1ne.sip.Native.nConfConnected(second, first) }
        assertTrue(!engine.canMerge, "everything is merged already")
        assertTrue("dir=sendonly" in serverLog() && "dir=sendrecv" in serverLog(), "the first call was put on hold and then resumed")
    }
    @Test fun muteAndHoldApplyToTheWholeConferenceAndAMemberLeavingLeavesTheOther() {
        val (_, first, second) = twoCalls()
        main { engine.mergeCalls() }; waitFor("the conference") { engine.held.value.isEmpty() && com.livenet.l1ne.sip.Native.nConfConnected(first, second) }
        main { engine.toggleMute(first) }; assertEquals(setOf(first, second), engine.muted.value, "the microphone is off for every member")
        main { engine.toggleMute(second) }; assertTrue(engine.muted.value.isEmpty())
        main { engine.toggleHold(first) }; waitFor("the conference to be on hold") { engine.held.value == setOf(first, second) }
        main { engine.toggleHold(second) }; waitFor("the conference to be resumed") { engine.held.value.isEmpty() }
        main { engine.hangup(first) }
        waitFor("one member to leave") { engine.calls.value.size == 1 }
        waitFor("it to be an ordinary call again (with one call left)") { engine.conference.value.isEmpty() }; assertEquals(second, engine.calls.value.first().id)
    }
    private fun callWaiting(): Triple<Account, Int, Int> {
        val a = registered(account("7100")); dial(a, "1001"); waitFor("the call to be answered") { engine.calls.value.firstOrNull()?.active == true }
        val first = engine.calls.value[0].id
        http("/invite?user=7100"); waitFor("a second, incoming call") { engine.calls.value.size == 2 && engine.waitingCall != null }
        return Triple(a, first, engine.waitingCall!!.id)
    }
    @Test fun privateTakesOnePersonOutOfAConferenceAndHoldsTheRest() {
        val (_, first, second) = twoCalls()
        main { engine.mergeCalls() }; waitFor("the conference") { engine.held.value.isEmpty() && com.livenet.l1ne.sip.Native.nConfConnected(first, second) }
        main { engine.splitPrivate(first) }
        assertTrue(engine.conference.value.isEmpty(), "with two people it is no longer a conference")
        assertEquals(first, engine.currentCall?.id)
        waitFor("the other person to be on hold") { engine.held.value == setOf(second) }
        waitFor("the two to be cut apart") { !com.livenet.l1ne.sip.Native.nConfConnected(first, second) && !com.livenet.l1ne.sip.Native.nConfConnected(second, first) }          // the bridge makes the change on its next tick
        assertTrue(engine.canMerge, "they can be merged again")
    }
    @Test fun aCallWaitingBeepsUntilItIsAnsweredOrDeclined() {
        val (_, _, waiting) = callWaiting()
        waitFor("the first beep") { engine.waitingBeepCount >= 1 }
        main { engine.hangup(waiting) }; waitFor("the waiting call to end") { engine.calls.value.size == 1 }
        val n = engine.waitingBeepCount; Thread.sleep(1000); assertEquals(n, engine.waitingBeepCount, "no more beeps once nobody is waiting")
    }
    @Test fun callWaitingOffersTheCallAndDeclineLeavesTheCurrentCallAlone() {
        val (_, first, waiting) = callWaiting()
        assertTrue(first != waiting)
        main { engine.hangup(waiting) }
        waitFor("the waiting call to end") { engine.calls.value.size == 1 }
        assertEquals(first, engine.calls.value.first().id); assertTrue(engine.calls.value[0].active); assertTrue(first !in engine.held.value); assertEquals(null, engine.waitingCall)
    }
    @Test fun callWaitingHoldAndAcceptPutsTheCurrentCallOnHold() {
        val (_, first, waiting) = callWaiting()
        main { engine.answer(waiting) }
        waitFor("the waiting call to be answered") { engine.calls.value.firstOrNull { it.id == waiting }?.active == true }
        waitFor("the first call to be on hold") { first in engine.held.value }
        assertEquals(2, engine.calls.value.size); assertEquals(null, engine.waitingCall); assertTrue(engine.canMerge, "the two can be merged")
    }
    @Test fun callWaitingEndAndAcceptEndsTheCurrentCall() {
        val (_, first, waiting) = callWaiting()
        main { engine.answerEndingCurrent(waiting) }
        waitFor("the first call to end and the waiting one to be answered") { engine.calls.value.size == 1 && engine.calls.value.first().id == waiting && engine.calls.value[0].active }
        assertTrue(engine.calls.value.none { it.id == first })
    }
    @Test fun pullToRefreshRegistersAgainWithoutTouchingACall() {
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001"); waitFor("the call") { engine.calls.value.isNotEmpty() }
        val before = serverLog().split("REGISTER 7100 -> 200 OK").size
        main { engine.refreshRegistrations() }
        waitFor("a new registration") { serverLog().split("REGISTER 7100 -> 200 OK").size > before }
        waitFor("registered again") { status(a) == "Registered" }
        assertEquals(1, engine.calls.value.size, "the call in progress is not touched")
    }
    // ZRTP over ICE and TURN is tested on iOS (WireTests: testZrtpAgreesKeysWithIceOn / ...AndTurnOn). The Android emulator cannot run it: its network is IPv6-first,
    // so the offer's default address is an IPv6 one the IPv4 mock peer cannot be reached from (IPv6 is chosen once, at start-up, so a test cannot switch it off).
    // GoClear (switching an encrypted call to unencrypted on purpose), against the same peer, which accepts it
    private fun zs() = engine.zrtp.value.values.firstOrNull()
    @Test fun zrtpWeCanSwitchTheCallToUnencryptedAndTheOtherSideIsTold() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = false) }); dial(a, "1001"); waitServer("zrtp-peer: secure")
        waitFor("the switch to be possible") { zs()?.state == 1 && zs()?.canGoClear == true }
        val id = engine.calls.value.first().id
        assertTrue(engine.goUnencrypted(id))
        waitFor("our side to be unencrypted") { zs()?.state == 3 && zs()?.clearedByUs == true }
        waitServer("zrtp-peer: cleared by_us=0")
        waitFor("the call to show it is not encrypted", 8) { engine.encryption.value[id] == com.livenet.l1ne.sip.SipEngine.Security.NONE }
        assertEquals(2, zs()?.clearState, "media flows: we asked for it")
    }
    @Test fun zrtpTheSwitchIsNotOfferedWhenEncryptionIsRequired() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = true) }); dial(a, "1001"); waitServer("zrtp-peer: secure")
        waitFor("ZRTP secure") { zs()?.state == 1 }; Thread.sleep(1000)
        assertEquals(false, zs()?.canGoClear)
        assertEquals(false, engine.goUnencrypted(engine.calls.value.first().id))
        assertTrue("zrtp-peer: cleared" !in serverLog())
    }
    @Test fun zrtpTheOtherSideSwitchingToUnencryptedWaitsForTheUserWhoCanContinueOrHangUp() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = false, zrtpAllowClear = true) }); dial(a, "1001"); waitServer("zrtp-peer: secure")
        waitFor("ZRTP secure") { zs()?.state == 1 }
        http("/peer-goclear")
        waitFor("the switch to arrive") { zs()?.state == 3 }
        assertEquals(false, zs()?.clearedByUs); assertEquals(1, zs()?.clearState, "nothing is sent until the person decides")
        waitServer("zrtp-peer: cleared by_us=1")
        val id = engine.calls.value.first().id
        fun received() = com.livenet.l1ne.sip.Native.nStats(id).split("|").getOrNull(1)?.toDoubleOrNull()?.toInt() ?: -1
        Thread.sleep(1000); val before = received()           // the peer's tone in the clear is held back until the person decides
        main { engine.continueUnencrypted(id) }
        assertEquals(2, zs()?.clearState)
        waitFor("the peer's media, now in the clear, to reach the stream") { received() > before + 10 }
    }
    @Test fun zrtpTheOtherSideCannotSwitchToUnencryptedUnlessTheAccountAllowsIt() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = false) }); dial(a, "1001"); waitServer("zrtp-peer: secure")
        waitFor("ZRTP secure") { zs()?.state == 1 }
        http("/peer-goclear"); Thread.sleep(2000)
        assertEquals(1, zs()?.state, "still encrypted"); assertTrue("zrtp-peer: cleared" !in serverLog())
        assertTrue("asking to go clear: 0" in serverLog(), "the peer was not even allowed to ask: we never said we accept it\n${serverLog()}")
    }
    // An Asterisk-style PBX (1008: bridges the media itself, rewrites RTP headers and drops anything that is not RTP, which is all of ZRTP) and one with direct media on (1009: the same,
    // then re-INVITEs the phones to talk to each other). ZRTP cannot work through the first; it works as soon as the media goes direct.
    @Test fun zrtpThroughAnAsteriskStyleBridgeFallsBackToUnencryptedWhenNotRequired() {
        val a = registered(account("7100", media = Media.ZRTP)); dial(a, "1008"); waitServer("INVITE 1008")
        waitFor("ZRTP to be given up", 25) { zs()?.state == 2 }
        assertEquals(1, engine.calls.value.size, "the call goes on")
        assertTrue("asterisk-bridge: dropped a packet that is not RTP (first byte 10" in serverLog(), "the bridge dropped ZRTP, as Asterisk does")
        assertTrue("zrtp-peer: secure" !in serverLog())
        waitFor("the call to be shown as not encrypted", 8) { engine.encryption.value.values.firstOrNull() == com.livenet.l1ne.sip.SipEngine.Security.NONE }
    }
    @Test fun zrtpThroughAnAsteriskStyleBridgeEndsTheCallWhenRequired() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = true) }); dial(a, "1008"); waitServer("INVITE 1008"); waitFor("the call") { engine.calls.value.isNotEmpty() }
        waitFor("the call to be ended because ZRTP could not be agreed", 25) { engine.calls.value.isEmpty() }
    }
    @Test fun zrtpWorksWhenAnAsteriskStylePbxMovesTheMediaDirectly() {
        val a = registered(account("7100", media = Media.ZRTP)); dial(a, "1009"); waitServer("INVITE 1009")
        waitServer("re-INVITE to phone", 5)
        waitFor("ZRTP secure once the media goes direct", 20) { zs()?.state == 1 }; waitServer("zrtp-peer: secure")
    }
    @Test fun zrtpRequiredEndsTheCallWhenThePeerHasNoZrtp() {
        val a = registered(account("7100", media = Media.ZRTP) { it.copy(mediaMandatory = true) }); dial(a, "1007"); waitServer("INVITE 1007")
        waitFor("the call") { engine.calls.value.isNotEmpty() }
        waitFor("the call to be ended because ZRTP never came", 25) { engine.calls.value.isEmpty() }
    }
    @Test fun zrtpWhenAvailableKeepsTheCallInTheClearIfThePeerHasNoZrtp() {
        val a = registered(account("7100", media = Media.ZRTP)); dial(a, "1007"); waitServer("INVITE 1007")
        waitFor("ZRTP to be given up", 25) { engine.zrtp.value.values.firstOrNull()?.state == 2 }
        assertEquals(1, engine.calls.value.size, "the call goes on")
        try { waitFor("the call screen to say it is not encrypted", 8) { engine.encryption.value.values.firstOrNull() == com.livenet.l1ne.sip.SipEngine.Security.NONE } }
        catch (e: AssertionError) { throw AssertionError("encryption=${engine.encryption.value} zrtp=${engine.zrtp.value} calls=${engine.calls.value.map { it.id to it.active }}\n" + e.message) }
    }
    // SRV records: a server named without a port is looked up with SRV first (its answer gives the real host and port), then by its plain address
    private fun withMockDns(body: () -> Unit) {
        http("/dns?ip=$host"); com.livenet.l1ne.sip.Native.nDnsSet("$host:5354")          // the mock PBX's DNS server
        try { body() } finally { main { engine.applyDns() } }                                // back to the network's own
    }
    @Test fun aServerNameWithTheUsualPortIsFoundThroughItsSrvRecord() = withMockDns {
        val a = account("7100") { it.copy(domain = "mock-srv.test") }
        assertEquals("sip:mock-srv.test;transport=tcp", a.serverURI, "no port: so SRV is used")
        registered(a); waitServer("DNS SRV _sip._tcp.mock-srv.test"); waitServer("DNS A pbx.mock-srv.test")
    }
    @Test fun aServerNameWithNoSrvRecordFallsBackToItsAddress() = withMockDns {
        val a = account("7100") { it.copy(domain = "mock-a.test") }
        registered(a); waitServer("DNS SRV _sip._tcp.mock-a.test"); waitServer("DNS A mock-a.test")
    }
    @Test fun opusIsOfferedFirstAndACallCanUseIt() {
        assertEquals("opus", engine.availableCodecs().firstOrNull()?.name?.lowercase(), "Opus is first until you move it")
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001")
        assertTrue("opus/48000/2" in serverLog(), "the offer lists Opus")
        main { engine.hangupAll() }; waitFor("the first call to end") { engine.calls.value.isEmpty() }
        dial(a, "1010"); waitServer("INVITE 1010"); waitFor("the call to be answered") { engine.calls.value.firstOrNull()?.active == true }
        assertEquals("opus", com.livenet.l1ne.sip.Native.nCodecName(engine.calls.value.first().id).lowercase(), "the PBX chose Opus and the call uses it")
    }
    @Test fun aDisabledCodecIsNotOffered() {
        val all = engine.availableCodecs().map { it.id }; assertTrue(all.any { it.startsWith("PCMA/") })
        settings.codecsOff = all.filter { !it.startsWith("PCMA/") }.toSet(); main { engine.applyCodecs() }
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001")
        val line = serverLog().lines().first { "INVITE 1001" in it }; assertTrue("PCMA" in line, line); assertFalse("PCMU" in line, line); assertFalse("G722" in line, line)
    }
    @Test fun theCodecOrderIsTheOrderOffered() {
        val order = engine.availableCodecs().map { it.id }.let { l -> listOf(l.first { it.startsWith("PCMA/") }) + l.filter { !it.startsWith("PCMA/") } }
        settings.codecOrder = order; main { engine.applyCodecs() }
        val a = registered(account("7100")); dial(a, "1001"); waitServer("INVITE 1001")
        val line = serverLog().lines().first { "INVITE 1001" in it }; assertTrue(line.indexOf("PCMA") in 0 until line.indexOf("PCMU").let { if (it < 0) Int.MAX_VALUE else it }, line)
    }
    /** pjsua has one STUN server for the whole app: an account that doesn't use STUN must not use another account's. */
    @Test fun anAccountWithoutStunDoesNotUseAnotherAccountsStunServer() {
        val withStun = registered(account("7100") { it.copy(stunServer = "$host:3478", iceEnabled = true) }); dial(withStun, "1001")
        waitServer("INVITE 1001", 15)                                         // the INVITE goes out once the address gathering (STUN) is done
        assertTrue(serverSaw("STUN binding request"), "the account with STUN asked the STUN server")
        main { engine.hangupAll() }; waitFor("the first call to end") { engine.calls.value.isEmpty() }
        Thread.sleep(1500)                                                    // the first account's last messages arrive before the log is cleared
        http("/clear")
        val plain = registered(account("7101")); dial(plain, "1001"); waitServer("INVITE 1001")
        Thread.sleep(1500)
        assertFalse(serverSaw("STUN binding request"), "the account without STUN made no STUN request")
    }
    /** Needs a real TURN server (the fake PBX only does STUN): tests/mock/run-turn-test.sh android starts one and passes its host:port as the "turn" argument. */
    @Test fun aTurnServerGivesTheOfferARelayAddress() {
        val turn = InstrumentationRegistry.getArguments().getString("turn")
        org.junit.Assume.assumeTrue("needs a TURN server: run tests/mock/run-turn-test.sh android", !turn.isNullOrEmpty())
        val a = account("7100") { it.copy(stunServer = turn!!, iceEnabled = true, turnEnabled = true, turnUser = "l1ne") }
        accounts.saveTurnSecret(a.id, "turnpass")
        registered(a); dial(a, "1001"); waitServer("INVITE 1001", 15)
        assertTrue(serverLog().contains("typ relay"), "the offer carries a relayed candidate from the TURN server")
        assertTrue(serverLog().contains("typ host"), "and still the phone's own address")
    }
    @Test fun aStunServerIsAskedForThePublicAddress() {
        val a = registered(account("7100") { it.copy(stunServer = "$host:3478", iceEnabled = true) }); dial(a, "1001"); waitServer("INVITE 1001")
        waitFor("the STUN server to be contacted", 15) { serverSaw("STUN binding request") }
    }
    @Test fun iceAddsCandidatesToTheOffer() { val a = registered(account("7100") { it.copy(stunServer = "$host:3478", iceEnabled = true) }); dial(a, "1001"); waitServer("INVITE 1001"); assertTrue("a=candidate" in serverLog() || "a=ice-ufrag" in serverLog()) }

    // ---------------- texts and voicemail ----------------
    @Test fun aTextIsSent() { val a = registered(account("7100")); assertTrue(engine.sendText(a, "7200@$host", "hello from L1ne")); waitServer("MESSAGE from phone: 7100 -> 7200 | hello from L1ne") }
    // Notifications for what arrives while L1ne is not on screen: a message, new voicemail, and a missed call the PBX only reports through push.
    private fun notified(channel: String): Boolean {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext
        return ctx.getSystemService(android.app.NotificationManager::class.java).activeNotifications.any { it.notification.channelId == channel }
    }
    private fun clearNotifications() { InstrumentationRegistry.getInstrumentation().targetContext.getSystemService(android.app.NotificationManager::class.java).cancelAll() }
    private fun allowNotifications() { if (android.os.Build.VERSION.SDK_INT >= 33) InstrumentationRegistry.getInstrumentation().uiAutomation.grantRuntimePermission(InstrumentationRegistry.getInstrumentation().targetContext.packageName, "android.permission.POST_NOTIFICATIONS") }
    @Test fun aTextWhileL1neIsInTheBackgroundIsNotified() {
        allowNotifications(); clearNotifications(); settings.notifyMessages = true
        registered(account("7100")); http("/text?user=7100&text=ping%20from%20the%20pbx")
        waitFor("a message notification") { notified(com.livenet.l1ne.sip.Alerts.MESSAGES) }
        clearNotifications(); settings.notifyMessages = false; http("/text?user=7100&text=and%20another")
        Thread.sleep(1500); assertFalse(notified(com.livenet.l1ne.sip.Alerts.MESSAGES), "switched off: no notification"); settings.notifyMessages = true
    }
    @Test fun newVoicemailIsNotified() {
        allowNotifications(); clearNotifications(); settings.voicemailNotify = true
        registered(account("7100"))                                      // the mock PBX answers the MWI subscription with "3 new"
        waitFor("a voicemail notification") { notified(com.livenet.l1ne.sip.Alerts.VOICEMAIL) }
    }
    @Test fun aPushSayingAMissedCallIsNotifiedWithoutANumberAndOtherPushesAreNot() {
        allowNotifications(); clearNotifications(); settings.notifyMissed = true
        val push = (InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication).push
        main { push.onWake("message") }; Thread.sleep(800); assertFalse(notified(com.livenet.l1ne.sip.Alerts.MISSED), "a message wake-up shows no missed call")
        main { push.onWake("missed") }; waitFor("a missed call notification") { notified(com.livenet.l1ne.sip.Alerts.MISSED) }; assertEquals("missed", push.lastEvent.value)
        assertEquals("message", com.livenet.l1ne.push.Push.eventOf("""{"call_id":"x","event":"message"}""".toByteArray())); assertEquals("call", com.livenet.l1ne.push.Push.eventOf("not json".toByteArray()))
        assertEquals("call", com.livenet.l1ne.push.Push.eventOf("""{"event":"gossip"}""".toByteArray())); assertEquals("voicemail", com.livenet.l1ne.push.Push.eventOf(mapOf("event" to "voicemail")))
        assertEquals("call", com.livenet.l1ne.push.Push.eventOf("""{"call_id":"x"}""".toByteArray()), "an older relay's message is a call")
    }
    // The first contact sync after a setup code is scanned is started from the setup dialog, which closes straight away. It must not be cancelled with the dialog (the contacts arrived only at the next launch).
    @Test fun aContactSyncStartedFromADialogSurvivesTheDialogClosing() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as com.livenet.l1ne.L1neApplication
        val link = com.livenet.l1ne.data.DirectorySource(kind = com.livenet.l1ne.data.DirKind.VCARD_LINK, name = "scan test", url = "https://127.0.0.1:9/none.vcf", interval = com.livenet.l1ne.data.SyncInterval.ON_OPEN)
        main { app.directories.save(link, null) }
        try {
            main { val dialog = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Main.immediate + kotlinx.coroutines.Job()); dialog.launch { app.appScope.launch { app.dirSync.sync(link.id) } }; dialog.cancel() }       // what the dialog does: start it, close
            waitFor("the sync to finish") { app.directories.sources.value.firstOrNull { it.id == link.id }?.lastResult != null }
            val result = app.directories.sources.value.first { it.id == link.id }.lastResult ?: ""
            assertTrue(result.startsWith("Failed") && !result.contains("cancel", true), "it ran to its own end (the link is unreachable here), not cancelled: $result")
        } finally { main { app.directories.remove(link.id) } }
    }
    // "Keep L1ne connected" off: the connection service runs only for a call or the few seconds after a push wake-up, and is gone after. It used to be started again after every call and stayed on.
    @Test fun theConnectionServiceDoesNotComeBackByItselfWhenTheSettingIsOff() {
        val ctx = InstrumentationRegistry.getInstrumentation().targetContext; val app = ctx.applicationContext as com.livenet.l1ne.L1neApplication
        val wasOn = settings.keepAlive; main { settings.keepAlive = false; com.livenet.l1ne.sip.KeepAliveService.wakeUntil = 0; com.livenet.l1ne.sip.KeepAliveService.update(app) }
        try {
            waitFor("the service to be off") { !com.livenet.l1ne.sip.KeepAliveService.running }
            val push = app.push; main { push.onWake("message") }
            waitFor("the service to run for the wake-up") { com.livenet.l1ne.sip.KeepAliveService.running }
            main { com.livenet.l1ne.sip.KeepAliveService.wakeUntil = 0; com.livenet.l1ne.sip.KeepAliveService.update(app) }
            waitFor("the service to stop when the wake-up window is over") { !com.livenet.l1ne.sip.KeepAliveService.running }
            // a call: it runs during it and is gone after it
            val a = registered(account("7100")); dial(a, "1001"); waitFor("the call to be answered") { engine.calls.value.firstOrNull()?.active == true }
            waitFor("the service to run during the call") { com.livenet.l1ne.sip.KeepAliveService.running }
            main { engine.hangupAll() }; waitFor("the call to end") { engine.calls.value.isEmpty() }
            waitFor("the service to be gone after the call (the setting is off)") { !com.livenet.l1ne.sip.KeepAliveService.running }
        } finally { main { settings.keepAlive = wasOn; com.livenet.l1ne.sip.KeepAliveService.update(app) } }
    }
    // Any text received by an account shows its messaging check as working, for that account only, and keeps it so.
    @Test fun anyReceivedTextMakesThatAccountsMessagingCheckSucceed() {
        val a = registered(account("7100")); val b = registered(account("7102"))
        assertTrue(engine.messagingCheck.value[a.id] != com.livenet.l1ne.sip.SipEngine.MessagingCheck.WORKING, "nothing received yet")
        http("/text?user=7100&text=hello%20there")
        waitFor("the check for that account to say it works") { engine.messagingCheck.value[a.id] == com.livenet.l1ne.sip.SipEngine.MessagingCheck.WORKING }
        assertTrue(engine.messagingCheck.value[b.id] != com.livenet.l1ne.sip.SipEngine.MessagingCheck.WORKING, "the other account is unchanged")
        assertTrue(engine.messagingNote.value[a.id] == null)
    }
    @Test fun aTextIsReceived() { registered(account("7100")); val before = messages.conversations.value.sumOf { it.messages.size }; http("/text?user=7100&text=ping%20from%20the%20pbx"); waitFor("the text") { messages.conversations.value.sumOf { it.messages.size } > before } }
    @Test fun messageWaitingShowsNewVoicemail() { val a = registered(account("7100")); waitServer("SUBSCRIBE message-summary"); waitFor("3 new") { engine.voicemail.value[a.id] == 3 } }

    // ---- the login check used by the QR / setup-link screen (and the Welcome form's rule): try the account, keep it only if it registers ----

    private fun unsaved(user: String) = draft(user)
    private fun check(a: Account, password: String, timeoutMs: Long = 25_000): String? =
        runBlocking { withContext(Dispatchers.Main) { com.livenet.l1ne.ui.verifyLogin(engine, a, password, timeoutMs) } }

    @Test fun loginCheckLetsAGoodLoginThroughAndSavesNothing() {
        val a = unsaved("7100"); assertNull(check(a, "secret"))
        assertTrue(accounts.accounts.value.none { it.id == a.id }, "the check must not save the account")
        main { engine.unregister(a.id) }
    }
    @Test fun loginCheckRefusesAWrongPasswordInPlainWords() {
        val a = unsaved("7100"); assertEquals("The PBX refused that username or password. Check them and try again.", check(a, "wrong"))
        assertNull(engine.registration.value[a.id], "a refused account must not stay registered")
    }
    @Test fun loginCheckSaysWhenTheExtensionDoesNotExist() {
        val a = unsaved("7104"); assertEquals("The PBX doesn't know that username or extension.", check(a, "secret")); assertNull(engine.registration.value[a.id])
    }
    @Test fun loginCheckSaysWhenTheServerCannotBeReached() {
        val a = unsaved("7105"); assertEquals("Couldn't reach the PBX. Check the server name and your connection.", check(a, "secret")); assertNull(engine.registration.value[a.id])
    }
    @Test fun loginCheckGivesUpWhenTheServerNeverAnswers() {
        val a = unsaved("7106"); val why = check(a, "secret", timeoutMs = 4_000)
        assertNotNull(why); assertTrue(why.contains("didn't answer"), why); assertNull(engine.registration.value[a.id])
    }
}
