package com.livenet.l1ne.sip

/** The JNI surface of libl1nesip (app/src/main/cpp/l1ne_sip.c). Events come back through [onEvent] on a PJSIP thread. */
object Native {
    init { System.loadLibrary("l1nesip") }

    var listener: ((type: String, a: Int, b: Int, s1: String, s2: String) -> Unit)? = null

    @JvmStatic fun onEvent(type: String, a: Int, b: Int, s1: String, s2: String) {
        if (type == "log") { com.livenet.l1ne.core.SipLog.add(s1); return }          // the in-app SIP log (Settings, Help)
        listener?.invoke(type, a, b, s1, s2)
    }

    @JvmStatic external fun nInit(caFile: String?, ipv6: Boolean): Int
    @JvmStatic external fun nAddAccount(id: String, reg: String, route: String, user: String, pass: String, srtp: Int, mandatory: Boolean,
                                        secureSig: Boolean, expires: Int, mwi: Boolean, ipv6: Boolean,
                                        stun: String, ice: Boolean, turn: Boolean, turnUser: String, turnPass: String, video: Boolean): Int
    @JvmStatic external fun nDelAccount(acc: Int)
    @JvmStatic external fun nCall(acc: Int, uri: String, video: Boolean): Int
    @JvmStatic external fun nVideoCamera(call: Int, on: Boolean)
    @JvmStatic external fun nVideoAdd(call: Int)
    @JvmStatic external fun nVideoFlip(call: Int)
    @JvmStatic external fun nVideoCameraOn(call: Int): Boolean
    @JvmStatic external fun nAnswer(call: Int, code: Int, byHand: Boolean)
    @JvmStatic external fun nVideoSurface(call: Int, preview: Boolean, surface: android.view.Surface?): Boolean
    @JvmStatic external fun nVideoSize(call: Int, preview: Boolean): Int      // width shl 16 or height, 0 when not known
    @JvmStatic external fun nHangup(call: Int)
    @JvmStatic external fun nHangupAll()
    @JvmStatic external fun nDtmf(call: Int, digits: String)
    @JvmStatic external fun nMute(call: Int, on: Boolean)
    @JvmStatic external fun nZrtpCache(path: String)                 // the file with this install's ZID and the secrets kept from earlier calls; call before nInit
    @JvmStatic external fun nZrtpOptions(acc: Int, opts: Int)          // bit 1: elliptic-curve key agreement; bit 2: accept a switch to unencrypted from the other side
    @JvmStatic external fun nZrtpGoClear(call: Int): Boolean            // ask to switch the call to unencrypted; false when not allowed
    @JvmStatic external fun nZrtpResumeClear(call: Int)                 // continue a call the other side switched to unencrypted
    @JvmStatic external fun nZrtpVerified(call: Int, on: Boolean)    // the user compared the code (true), or it did not match (false)
    @JvmStatic external fun nHold(call: Int, on: Boolean): Boolean
    @JvmStatic external fun nRefreshReg(acc: Int)                     // register again (a refresh), without touching calls
    @JvmStatic external fun nConfSet(calls: IntArray)                 // the calls merged into a conference (fewer than two clears it)
    @JvmStatic external fun nConfApply()
    @JvmStatic external fun nCallGone(call: Int): Boolean             // the call is over: forget its mute and leave the conference (true when that ended the conference)
    @JvmStatic external fun nMuted(call: Int): Boolean
    @JvmStatic external fun nWaitingBeep()                             // the call-waiting beep
    @JvmStatic external fun nConfLeave(call: Int): Boolean            // a call leaves the conference but stays up (true when that ended the conference)
    @JvmStatic external fun nConfMembers(): IntArray
    @JvmStatic external fun nConfConnected(from: Int, to: Int): Boolean
    @JvmStatic external fun nCodecName(call: Int): String            // the codec a call uses (tests)
    @JvmStatic external fun nDnsSet(servers: String): Int             // DNS servers (comma-separated) for SIP name lookups, so SRV records are used
    @JvmStatic external fun nPresenceWatch(uri: String): Int         // start watching an address's status ("sip:1001@pbx")
    @JvmStatic external fun nPresenceUnwatch(uri: String)
    @JvmStatic external fun nPresenceResub()                          // subscribe again for everything watched (after a registration or a network change)
    @JvmStatic external fun nIpChange()
    @JvmStatic external fun nSound(on: Boolean)
    @JvmStatic external fun nSendText(acc: Int, to: String, text: String, tag: Int): Int
    @JvmStatic external fun nVersion(): String
    @JvmStatic external fun nEarlyMedia(on: Boolean)
    @JvmStatic external fun nCodecs(): String
    @JvmStatic external fun nSetCodec(id: String, priority: Int)
    @JvmStatic external fun nRecord(call: Int, path: String, on: Boolean): Boolean
    @JvmStatic external fun nXfer(call: Int, dest: String): Boolean
    @JvmStatic external fun nXferReplaces(call: Int, dest: Int): Boolean
    @JvmStatic external fun nStats(call: Int): String
}
