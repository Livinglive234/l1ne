package com.livenet.l1ne.ui

import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Message
import androidx.compose.material.icons.automirrored.filled.PhoneForwarded
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import com.livenet.l1ne.sip.CallInfo
import com.livenet.l1ne.sip.SipEngine
import kotlinx.coroutines.delay

// Dark: black. Light: a gray, with translucent-white buttons on it.
private val CallBg get() = if (L1neColors.dark) Color(0xFF000000) else Color(0xFF5C6166)
private val CallSurface get() = if (L1neColors.dark) Color(0xFF121814) else Color(0x33FFFFFF)
private val CallBorder get() = if (L1neColors.dark) Color(0xFF223024) else Color(0x47FFFFFF)
private val CallSheet get() = if (L1neColors.dark) Color(0xFF0B0F0C) else Color(0xFF474C51)
private val CallBrand = Color(0xFF22C03C)
private val CallText = Color(0xFFE8EFE9)
private val CallMuted get() = if (L1neColors.dark) Color(0xFF94A398) else Color(0xFFDDE2DF)
private val CallDanger = Color(0xFFE04646)

/** Laid out like the iPhone call screen (always dark): a down arrow and the quality pill, name and time, six round buttons, one big end button. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CallScreen(call: CallInfo, engine: SipEngine, minimized: Boolean, setMinimized: (Boolean) -> Unit, open: (Dest) -> Unit) {
    val app = LocalApp.current
    val muted by engine.muted.collectAsState(); val held by engine.held.collectAsState(); val recording by engine.recording.collectAsState(); val transferNotes by engine.transferNote.collectAsState(); val zrtpState by engine.zrtp.collectAsState(); val autoAnswered by engine.autoAnswered.collectAsState(); val consults by engine.consults.collectAsState(); val allCalls by engine.calls.collectAsState()
    val quality by engine.quality.collectAsState(); val numbers by engine.qualityNumbers.collectAsState(); val enc by engine.encryption.collectAsState()
    val contacts by app.contacts.contacts.collectAsState()
    val routes by engine.routes.collectAsState()
    var routeMenu by remember { mutableStateOf(false) }
    val speaker = routes.speaker
    var pad by remember { mutableStateOf(false) }; var more by remember { mutableStateOf(false) }; var transfer by remember { mutableStateOf(false) }; var list by remember { mutableStateOf(false) }
    var secs by remember(call.id) { mutableStateOf(engine.elapsed(call.id)) }
    LaunchedEffect(call.id, call.active) { while (call.active) { secs = engine.elapsed(call.id); delay(500) } }
    val conf by engine.conference.collectAsState(); val allCalls0 by engine.calls.collectAsState()
    val inConf = call.id in conf
    val name = if (inConf) "Conference call" else app.contacts.nameFor(call)
    val confNames = if (inConf) conf.mapNotNull { id -> allCalls0.firstOrNull { it.id == id }?.let { app.contacts.nameFor(it) } }.joinToString(", ") else ""
    val status = when {
        call.active -> "%d:%02d".format(secs / 60, secs % 60)
        call.incoming -> "Incoming call"
        call.state == 3 && call.status == 180 -> "Ringing…"
        call.state == 3 -> "Calling…"                      // the other side has answered the request but is not ringing yet (or ringing without saying so)
        call.state == 4 -> "Connecting…"
        else -> "Calling…"
    }
    val live = call.active
    androidx.activity.compose.BackHandler(enabled = !minimized) { setMinimized(true) }

    if (minimized) return
    // Two layouts from the same two pieces. Usually one column (on a tablet or an unfolded foldable it keeps a phone's width instead of
    // stretching across the screen). A flip phone standing half open (tabletop) puts who is calling above the fold and the buttons below it.
    // A book-style foldable (Fold, Pixel Fold) half open shows exactly what it shows open.
    val hinge = LocalTabletopHinge.current
    val header: @Composable ColumnScope.() -> Unit = {
        Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton({ setMinimized(true) }) { Icon(Icons.Filled.KeyboardArrowDown, "Minimise call", tint = CallText, modifier = Modifier.size(30.dp)) }
            Spacer(Modifier.weight(1f))
            if (live) SignalBars(quality[call.id] ?: 0, numbers[call.id])
        }
        Spacer(Modifier.height(20.dp))
        Text(name, fontSize = capped(34f, 1.2f), fontWeight = FontWeight.SemiBold, color = CallText, maxLines = 2, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        if (confNames.isNotEmpty()) Text("$confNames  ›", fontSize = 15.sp, color = CallMuted, maxLines = 3, textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.clickable { list = true })          // the people in it; "Private" is in that list
        Text(status, color = CallMuted, fontSize = capped(20f, 1.5f), modifier = Modifier.padding(top = 6.dp))
        if (live) when (enc[call.id]) {
            SipEngine.Security.SRTP -> Label(Icons.Filled.Lock, "Encrypted by SRTP (point to point)", CallBrand)
            SipEngine.Security.DTLS -> Label(Icons.Filled.Lock, "Encrypted by DTLS-SRTP (point to point)", CallBrand)
            SipEngine.Security.ZRTP -> {
                Label(Icons.Filled.Lock, "Encrypted by ZRTP (end to end)", CallBrand)
                zrtpState[call.id]?.let { z ->
                    Text("Code: ${z.code}" + if (z.verified) "  ·  verified" else "", color = CallText, fontSize = capped(15f, 1.5f), modifier = Modifier.padding(top = 4.dp).semantics { contentDescription = "Code: " + z.code.toList().joinToString(" ") + if (z.verified) ", verified" else "" })
                    if (z.cacheMismatch) Text("This is not the same secret as in earlier calls with this person. Read the code to each other; if it differs, hang up.", color = CallDanger, fontSize = 12.sp, textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.padding(top = 4.dp, start = 16.dp, end = 16.dp))
                    if (!z.verified) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 4.dp)) {
                        TextButton({ engine.zrtpVerified(call.id, true) }) { Text("Code matches") }
                        TextButton({ engine.zrtpVerified(call.id, false) }) { Text("Doesn't match", color = CallDanger) } }
                    if (z.canGoClear) { var ask by remember(call.id) { mutableStateOf(false) }
                        TextButton({ ask = true }) { Text("Continue without encryption", color = CallDanger) }
                        if (ask) AlertDialog(onDismissRequest = { ask = false }, title = { Text("Stop encrypting this call?") },
                            text = { Text("Everything said from now on can be heard by anyone on the network between you. Only do this if you have a reason.") },
                            confirmButton = { TextButton({ ask = false; engine.goUnencrypted(call.id) }) { Text("Continue without encryption", color = CallDanger) } },
                            dismissButton = { TextButton({ ask = false }) { Text("Keep it encrypted") } }) }
                }
            }
            SipEngine.Security.NONE -> if (zrtpState[call.id]?.state == 3) {
                Label(Icons.Filled.LockOpen, if (zrtpState[call.id]?.clearedByUs == true) "Not encrypted (you switched it off)" else "Not encrypted (the other side switched it off)", CallDanger)
                if (zrtpState[call.id]?.clearState == 1) AlertDialog(onDismissRequest = {}, title = { Text("The other side wants to stop encrypting") },
                    text = { Text("They asked to continue this call without encryption. Nothing is being sent until you decide. Anyone on the network could hear the rest of the call.") },
                    confirmButton = { TextButton({ engine.continueUnencrypted(call.id) }) { Text("Continue unencrypted", color = CallDanger) } },
                    dismissButton = { TextButton({ engine.hangup(call.id) }) { Text("Hang up") } })
            } else Label(Icons.Filled.LockOpen, when {
                zrtpState[call.id]?.state == 2 && zrtpState[call.id]?.failure == 3 -> "Not encrypted: the key exchange was tampered with. Someone may be listening"   // ZRTP_FAIL_ATTACK
                zrtpState[call.id]?.state == 2 && zrtpState[call.id]?.failure == 2 -> "Not encrypted: the key exchange was broken off (an error from the other side, or interference)"
                app.store.account(call.accountID)?.media == com.livenet.l1ne.core.Media.ZRTP -> "Not encrypted: the other side has no ZRTP"
                else -> "Not encrypted" }, CallDanger)
            else -> if (app.store.account(call.accountID)?.media == com.livenet.l1ne.core.Media.ZRTP) Label(Icons.Filled.Lock, "Securing the call (ZRTP)…", CallMuted) }
        autoAnswered[call.id]?.let { mic -> Label(Icons.Filled.Hearing, if (mic) "Answered automatically · your microphone is ON" else "Answered automatically · your microphone is off", if (mic) CallDanger else CallBrand) }
        consults[call.id]?.let { original ->                       // an attended transfer: this call asks the new person, the caller is on hold
            Text("${allCalls.firstOrNull { it.id == original }?.let { app.contacts.nameFor(it) } ?: "The caller"} is on hold", color = CallMuted, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(top = 8.dp)) {
                Button({ engine.completeTransfer(call.id) }, enabled = call.active && transferNotes[call.id] == null) { Text("Complete transfer") }
                OutlinedButton({ engine.cancelConsult(call.id) }) { Text("Cancel", color = CallDanger) }
            }
        }
        transferNotes[call.id]?.let { Label(Icons.AutoMirrored.Filled.PhoneForwarded, it, if (it.startsWith("Transfer failed")) CallDanger else CallBrand) }
        if (call.id in held) Label(Icons.Filled.PauseCircle, "On hold", CallBrand)
        if (call.id in recording) Label(Icons.Filled.FiberManualRecord, "Recording", CallDanger)
    }
    val controls: @Composable ColumnScope.() -> Unit = {
        if (live || !call.incoming) {
            val rows = listOf(
                listOf(Btn(Icons.Filled.MicOff, "mute", call.id in muted, live) { engine.toggleMute(call.id) }, Btn(Icons.Filled.Dialpad, "keypad", false, live) { pad = true }, Btn(if (routes.active == android.telecom.CallAudioState.ROUTE_BLUETOOTH) Icons.Filled.Bluetooth else if (routes.active == android.telecom.CallAudioState.ROUTE_WIRED_HEADSET) Icons.Filled.Headset else Icons.AutoMirrored.Filled.VolumeUp,
                    when (routes.active) { android.telecom.CallAudioState.ROUTE_BLUETOOTH -> routes.activeBluetooth ?: "bluetooth"; android.telecom.CallAudioState.ROUTE_WIRED_HEADSET -> "headset"; else -> "speaker" }, speaker, true) {
                    if (routes.bluetooth || routes.headset) routeMenu = true else engine.setSpeaker(!speaker) }),
                listOf(if (engine.canMerge) Btn(Icons.Filled.CallMerge, "merge", false, live) { engine.mergeCalls() } else Btn(Icons.Filled.Add, "add call", false, live) { app.pendingDial.value = ""; setMinimized(true)  /* Keypad tab, empty */ }, Btn(if (call.id in held) Icons.Filled.PlayArrow else Icons.Filled.Pause, if (call.id in held) "resume" else "hold", call.id in held, live) { engine.toggleHold(call.id) }, Btn(Icons.Filled.MoreHoriz, "more", false, true) { more = true }))
            rows.forEach { r -> Row(Modifier.fillMaxWidth().padding(bottom = 26.dp * cs()), horizontalArrangement = Arrangement.SpaceEvenly) { r.forEach { RoundBtn(it) } } }
        }
        Spacer(Modifier.weight(1f))
        if (call.incoming && !live) Row(Modifier.fillMaxWidth().padding(bottom = 34.dp * cs()), horizontalArrangement = Arrangement.SpaceEvenly) {
            Big(CallDanger, Icons.Filled.CallEnd, "decline") { engine.hangup(call.id) }; Big(CallBrand, Icons.Filled.Call, "accept") { engine.answer(call.id) } }
        else Box(Modifier.fillMaxWidth().padding(bottom = 34.dp * cs()), contentAlignment = Alignment.Center) {
            Big(CallDanger, Icons.Filled.CallEnd, null) { engine.hangup(call.id) }
            val account = app.store.account(call.accountID)
            if (live && !call.video && call.id !in held && call.id !in conf && account?.videoEnabled == true && account.media != com.livenet.l1ne.core.Media.ZRTP)
                Box(Modifier.offset(x = (-96).dp)) { VideoBtn(Icons.Filled.Videocam, "Add video", false) { engine.addVideo(call.id) } }
        }
    }
    // this screen cannot scroll, so all its text stops growing at 1.3x (the encryption code and its buttons would push the end button off)
    val density = androidx.compose.ui.platform.LocalDensity.current
    androidx.compose.runtime.CompositionLocalProvider(androidx.compose.ui.platform.LocalDensity provides androidx.compose.ui.unit.Density(density.density, minOf(density.fontScale, 1.3f))) {
        Surface(Modifier.fillMaxSize(), color = CallBg) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
                // the video layout has no room for what a waiting call, a transfer or a conference needs to ask, so those use the ordinary screen
                val videoScreen = call.video && call.active && engine.waitingCall == null && consults[call.id] == null && !inConf
                if (videoScreen) {
                    var hidden by remember(call.id) { mutableStateOf(false) }
                    val camOff by engine.cameraOff.collectAsState()
                    val flips by engine.cameraFlips.collectAsState()
                    VideoLayer(call.id, Triple(held, camOff, flips), call.id !in camOff)
                    Box(Modifier.fillMaxSize().clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null,
                        onClickLabel = if (hidden) "Show call controls" else "Hide call controls") { hidden = !hidden })
                    if (!hidden) Column(Modifier.fillMaxSize().systemBarsPadding().padding(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Row(Modifier.fillMaxWidth().padding(end = 108.dp), verticalAlignment = Alignment.Top) {          // your own camera has the top right corner
                            IconButton({ setMinimized(true) }) { Icon(Icons.Filled.KeyboardArrowDown, "Minimise call", tint = Color.White, modifier = Modifier.size(30.dp)) }
                            Column(Modifier.clip(RoundedCornerShape(12.dp)).background(Color.Black.copy(alpha = 0.45f)).padding(horizontal = 10.dp, vertical = 6.dp)) {
                                Text(name, color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                                Text(status, color = Color.White, fontSize = 14.sp)
                                val secure = enc[call.id] == SipEngine.Security.SRTP || enc[call.id] == SipEngine.Security.DTLS
                                if (enc[call.id] != null) Label(if (secure) Icons.Filled.Lock else Icons.Filled.LockOpen, if (secure) "Sound and picture encrypted (point to point)" else "Not encrypted", if (secure) CallBrand else CallDanger)
                            }
                        }
                        if (call.id !in camOff && call.id !in held) Row(Modifier.fillMaxWidth().padding(top = 70.dp), horizontalArrangement = Arrangement.End) {          // under your own picture
                            VideoBtn(Icons.Filled.Cameraswitch, "Switch camera", false) { engine.flipCamera(call.id) }
                        }
                        Spacer(Modifier.weight(1f))
                        Row(Modifier.fillMaxWidth().clip(CircleShape).background(Color.Black.copy(alpha = 0.45f)).padding(vertical = 8.dp), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                            VideoBtn(Icons.Filled.MicOff, "mute", call.id in muted) { engine.toggleMute(call.id) }
                            VideoBtn(if (routes.active == android.telecom.CallAudioState.ROUTE_BLUETOOTH) Icons.Filled.Bluetooth else Icons.AutoMirrored.Filled.VolumeUp, "speaker", speaker) { if (routes.bluetooth || routes.headset) routeMenu = true else engine.setSpeaker(!speaker) }
                            VideoBtn(if (call.id in camOff) Icons.Filled.VideocamOff else Icons.Filled.Videocam, if (call.id in camOff) "Turn camera on" else "Turn camera off", call.id !in camOff) { engine.toggleCamera(call.id) }
                            VideoBtn(Icons.Filled.Add, "add call", false) { app.pendingDial.value = ""; setMinimized(true) }
                            VideoBtn(if (call.id in held) Icons.Filled.PlayArrow else Icons.Filled.Pause, if (call.id in held) "resume" else "hold", call.id in held) { engine.toggleHold(call.id) }
                            VideoBtn(Icons.Filled.MoreHoriz, "more", false) { more = true }
                            VideoBtn(Icons.Filled.CallEnd, "Hang up", false, CallDanger) { engine.hangup(call.id) }
                        }
                    }
                } else if (hinge != null) {
                    val d = androidx.compose.ui.platform.LocalDensity.current
                    val topDp = with(d) { hinge.top.toDp() }; val gapDp = with(d) { hinge.height.toDp() }
                    Column(Modifier.widthIn(max = 520.dp).fillMaxSize().padding(horizontal = 18.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Column(Modifier.fillMaxWidth().height(topDp).windowInsetsPadding(WindowInsets.statusBars), horizontalAlignment = Alignment.CenterHorizontally) { header(); Spacer(Modifier.weight(1f)) }
                        Spacer(Modifier.height(gapDp))
                        Column(Modifier.fillMaxWidth().weight(1f).windowInsetsPadding(WindowInsets.navigationBars), horizontalAlignment = Alignment.CenterHorizontally) { Spacer(Modifier.weight(1f)); controls() }
                    }
                } else Column(Modifier.widthIn(max = 520.dp).fillMaxSize().systemBarsPadding().padding(horizontal = 18.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    header(); Spacer(Modifier.weight(1f)); controls()
                }
                // call waiting floats over the call screen, so it never pushes the controls off a short window
                engine.waitingCall?.let { w -> Box(Modifier.widthIn(max = 520.dp).statusBarsPadding().padding(top = 56.dp)) { WaitingBanner(w, engine) } }
            }
        }
    }

    if (routeMenu) ModalBottomSheet({ routeMenu = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = CallSheet) {
            DarkSheetBars()
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val ra = android.telecom.CallAudioState.ROUTE_EARPIECE; val rs = android.telecom.CallAudioState.ROUTE_SPEAKER; val rb = android.telecom.CallAudioState.ROUTE_BLUETOOTH; val rh = android.telecom.CallAudioState.ROUTE_WIRED_HEADSET
            if (routes.supported and ra != 0) MoreRow(Icons.Filled.PhoneInTalk, if (routes.active == ra) "Phone  ✓" else "Phone", true) { routeMenu = false; engine.setRoute(ra) }
            MoreRow(Icons.AutoMirrored.Filled.VolumeUp, if (routes.active == rs) "Speaker  ✓" else "Speaker", true) { routeMenu = false; engine.setRoute(rs) }
            if (routes.bluetooth && routes.bluetoothNames.isEmpty()) MoreRow(Icons.Filled.Bluetooth, if (routes.active == rb) "Bluetooth  ✓" else "Bluetooth", true) { routeMenu = false; engine.setRoute(rb) }
            if (routes.bluetooth) routes.bluetoothNames.forEach { n -> MoreRow(Icons.Filled.Bluetooth, if (routes.active == rb && routes.activeBluetooth == n) "$n  ✓" else n, true) { routeMenu = false; engine.setBluetooth(n) } }
            if (routes.headset) MoreRow(Icons.Filled.Headset, if (routes.active == rh) "Headset  ✓" else "Headset", true) { routeMenu = false; engine.setRoute(rh) }
        }
    }
    if (pad) DtmfScreen(call, engine) { pad = false }
    if (more) ModalBottomSheet({ more = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = CallSheet) {
            DarkSheetBars()
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp).padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            MoreRow(Icons.AutoMirrored.Filled.PhoneForwarded, "Transfer…", live) { more = false; transfer = true }
            MoreRow(Icons.Filled.FiberManualRecord, if (call.id in recording) "Stop recording" else "Record call", live) { more = false; engine.toggleRecord(call.id) }
            MoreRow(Icons.AutoMirrored.Filled.Message, "Messages", call.peerAddress.isNotEmpty()) {
                more = false; val acc = call.accountID ?: app.store.selected?.id; if (acc != null) { setMinimized(true); open(Dest.Thread(acc, call.peerAddress.lowercase())) } }
            MoreRow(Icons.Filled.FormatListBulleted, "Calls list", true) { more = false; list = true }
        }
    }
    if (transfer) TransferDialog(call, engine) { transfer = false }
    if (list) CallsListDialog(engine) { list = false }
}

/** Text on the call screen grows with the system font size, but only up to [max] times: the screen cannot scroll, and at Android's largest
 *  setting (2.0) the button labels broke mid-word and the end-call button was pushed off the bottom. Lists and settings keep full scaling. */
@Composable
internal fun capped(size: Float, max: Float = 1.3f): androidx.compose.ui.unit.TextUnit {
    val scale = androidx.compose.ui.platform.LocalDensity.current.fontScale
    return (size * minOf(scale, max) / scale).sp
}

@Composable
private fun VideoBtn(icon: ImageVector, label: String, on: Boolean, fill: Color? = null, onClick: () -> Unit) {
    Box(Modifier.size(44.dp).clip(CircleShape).background(fill ?: if (on) CallBrand else Color.White.copy(alpha = 0.18f)).clickable(onClick = onClick).semantics { selected = on }, contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = if (on) Color(0xFF04120A) else Color.White, modifier = Modifier.size(24.dp)) }
}

private class Btn(val icon: ImageVector, val label: String, val on: Boolean, val enabled: Boolean, val onClick: () -> Unit)

@Composable
private fun RoundBtn(b: Btn) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(88.dp * cs())) {
        Box(Modifier.size(78.dp * cs()).clip(CircleShape).background(if (b.on) CallBrand else CallSurface).then(if (b.on) Modifier else Modifier.border(1.dp, CallBorder, CircleShape)).clickable(enabled = b.enabled, onClick = b.onClick).semantics { selected = b.on }, contentAlignment = Alignment.Center) {
            Icon(b.icon, b.label, tint = if (b.on) Color(0xFF04120A) else CallText.copy(alpha = if (b.enabled) 1f else 0.4f), modifier = Modifier.size(28.dp)) }
        Text(b.label, color = CallText.copy(alpha = if (b.enabled) 1f else 0.4f), fontSize = capped(13f), maxLines = 1, softWrap = false, modifier = Modifier.padding(top = 8.dp).clearAndSetSemantics {})   // the circle already says it
    }
}

@Composable
private fun Big(color: Color, icon: ImageVector, label: String?, onClick: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.size(78.dp * cs()).clip(CircleShape).background(color).clickable(onClick = onClick), contentAlignment = Alignment.Center) { Icon(icon, label ?: "Hang up", tint = if (color == CallBrand) Color(0xFF04120A) else Color.White, modifier = Modifier.size(32.dp)) }
        if (label != null) Text(label, color = CallText, fontSize = capped(13f), maxLines = 1, softWrap = false, modifier = Modifier.padding(top = 8.dp).clearAndSetSemantics {})
    }
}

@Composable
private fun Label(icon: ImageVector, text: String, tint: Color) = Row(Modifier.padding(top = 6.dp), verticalAlignment = Alignment.CenterVertically) { Icon(icon, null, Modifier.size(14.dp), tint = tint); Spacer(Modifier.width(4.dp)); Text(text, color = tint, fontSize = capped(13f, 1.5f)) }

@Composable
private fun MoreRow(icon: ImageVector, title: String, enabled: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(CallSurface).border(1.dp, CallBorder, RoundedCornerShape(14.dp)).clickable(enabled = enabled, onClick = onClick).padding(horizontal = 18.dp, vertical = 15.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = CallBrand.copy(alpha = if (enabled) 1f else 0.4f), modifier = Modifier.size(26.dp)); Spacer(Modifier.width(16.dp)); Text(title, color = CallText.copy(alpha = if (enabled) 1f else 0.4f), fontSize = 16.sp) }
}

/** Call quality as a small pill: five rounded bars (green, amber when fair, red when poor); tapping shows the figures behind the score. */
@Composable
private fun SignalBars(level: Int, n: SipEngine.QualityNumbers?) {
    var show by remember { mutableStateOf(false) }
    val tint = if (level >= 3) CallBrand else if (level == 2) Color(0xFFFF9500) else CallDanger
    val word = listOf("", "Poor", "Poor", "Fair", "Good", "Excellent")[level.coerceIn(0, 5)]
    Box {
        Row(Modifier.clip(CircleShape).background(CallSurface).border(1.dp, CallBorder, CircleShape).clickable { if (n != null) show = true }.semantics { contentDescription = "Call quality ${word.lowercase()}" }.padding(horizontal = 12.dp, vertical = 7.dp), horizontalArrangement = Arrangement.spacedBy(2.5.dp), verticalAlignment = Alignment.Bottom) {
            for (i in 1..5) Box(Modifier.width(3.5.dp).height((4 + i * 3).dp).clip(CircleShape).background(if (i <= level) tint else CallMuted.copy(alpha = 0.28f)))
        }
        if (show && n != null) Popup(alignment = Alignment.TopEnd, offset = androidx.compose.ui.unit.IntOffset(0, 120), onDismissRequest = { show = false }) {
            Column(Modifier.clip(RoundedCornerShape(16.dp)).background(CallSurface).border(1.dp, CallBorder, RoundedCornerShape(16.dp)).padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Call quality: ${word.lowercase()}", color = CallText, fontWeight = FontWeight.SemiBold)
                Text("Packet loss: %.1f %%".format(n.lossPercent), color = CallText); Text("Jitter: %.0f ms".format(n.jitterMs), color = CallText)
                Text(if (n.roundTripMs > 0) "Round trip: %.0f ms".format(n.roundTripMs) else "Round trip: not reported", color = CallText)
            }
        }
    }
}

/** The in-call keypad, full screen: a back button, the digits you have sent, the keys and the end button. */
@Composable
private fun DtmfScreen(call: CallInfo, engine: SipEngine, onBack: () -> Unit) {
    var typed by remember { mutableStateOf("") }
    androidx.compose.ui.window.Dialog(onBack, androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize(), color = CallBg) {
            Column(Modifier.fillMaxSize().systemBarsPadding().padding(horizontal = 18.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Row(Modifier.fillMaxWidth().padding(top = 8.dp)) { IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back", tint = CallText) } }
                Text(typed.ifEmpty { " " }, color = CallText, fontSize = capped(34f, 1.2f), fontWeight = FontWeight.Light, maxLines = 1, modifier = Modifier.padding(top = 24.dp * cs()).height(48.dp))
                Spacer(Modifier.weight(1f))
                listOf("123", "456", "789", "*0#").forEach { row ->
                    Row(horizontalArrangement = Arrangement.spacedBy(20.dp), modifier = Modifier.padding(bottom = 16.dp * cs())) {
                        row.forEach { k -> Box(Modifier.size(78.dp * cs()).clip(CircleShape).background(CallSurface).border(1.dp, CallBorder, CircleShape).clickable { typed += k; engine.dtmf(call.id, k.toString()) }, contentAlignment = Alignment.Center) { Text(k.toString(), fontSize = capped(30f), fontWeight = FontWeight.Light, color = CallText) } }
                    }
                }
                Spacer(Modifier.weight(1f)); Box(Modifier.padding(bottom = 34.dp * cs())) { Big(CallDanger, Icons.Filled.CallEnd, null) { engine.hangup(call.id) } }
            }
        }
    }
}

@Composable
private fun TransferDialog(call: CallInfo, engine: SipEngine, onClose: () -> Unit) {
    val app = LocalApp.current; val contacts by app.contacts.contacts.collectAsState(); var typed by remember { mutableStateOf("") }
    var askFirst by remember { mutableStateOf(false) }
    fun go(to: String) {
        if (to.isBlank()) return
        val ok = if (askFirst) engine.startConsult(call.id, to.trim(), app.store.account(call.accountID)) else engine.transfer(call.id, to.trim(), app.store.account(call.accountID))
        if (ok) onClose()
    }
    AlertDialog(onClose, containerColor = CallSheet, title = { Text("Transfer to…", color = CallText) }, text = {
        Column(Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
            androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(!askFirst, { askFirst = false }, label = { Text("Transfer now") }); FilterChip(askFirst, { askFirst = true }, label = { Text("Ask first") })
            }
            Text(if (askFirst) "Calls the new person with this caller on hold. Once they answer, you choose Complete transfer, or Cancel to go back to this caller."
                 else "Sends this caller to the new person straight away. If nobody answers there, you are not on the line any more.", color = CallMuted, fontSize = 12.sp)
            OutlinedTextField(typed, { typed = it }, modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp), singleLine = true, label = { Text("Extension or address", maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis) })
            contacts.filter { typed.isEmpty() || it.name.contains(typed, true) || it.address.contains(typed, true) }.take(5).forEach { c ->
                Row(Modifier.fillMaxWidth().clickable { go(c.address) }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) { Avatar(32.dp, initialsOf(c.name), CallBrand.copy(alpha = 0.14f)); Spacer(Modifier.width(10.dp)); Column { Text(c.name, color = CallText); Text(c.address, fontSize = 12.sp, color = CallMuted) } } }
        } },
        confirmButton = { TextButton({ go(typed) }, enabled = typed.isNotBlank()) { Text(if (askFirst) "Call to ask" else "Transfer") } }, dismissButton = { TextButton(onClose) { Text("Cancel") } })
}

@Composable
private fun CallsListDialog(engine: SipEngine, onClose: () -> Unit) {
    val app = LocalApp.current; val calls by engine.calls.collectAsState(); val held by engine.held.collectAsState()
    AlertDialog(onClose, containerColor = CallSheet, title = { Text("Calls", color = CallText) }, text = {
        Column { calls.forEach { c -> Row(Modifier.fillMaxWidth().clickable { engine.switchTo(c.id); onClose() }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) { Text(app.contacts.nameFor(c), color = CallText); Text(if (!c.active) (if (c.incoming) "Incoming" else "Calling") else if (c.id in held) "On hold" else "Active" + (if (c.id in engine.conference.value) " · in the conference" else ""), fontSize = 12.sp, color = CallMuted) }
            if (c.id in engine.conference.value) TextButton({ engine.splitPrivate(c.id); onClose() }) { Text("Private") }
            if (c.id == engine.currentCall?.id) Icon(Icons.Filled.CheckCircle, null, tint = CallBrand)
            IconButton({ engine.hangup(c.id) }) { Icon(Icons.Filled.CallEnd, "Hang up", tint = CallDanger) } } } } },
        confirmButton = { TextButton(onClose) { Text("Done") } })
}

/** The green bar shown at the top of the app while a call is minimised; tapping it returns to the call. */
@Composable
fun CallBar(call: CallInfo, onClick: () -> Unit) {
    val app = LocalApp.current
    var secs by remember(call.id) { mutableStateOf(app.engine.elapsed(call.id)) }
    LaunchedEffect(call.id, call.active) { while (call.active) { secs = app.engine.elapsed(call.id); delay(500) } }
    val name = app.contacts.nameFor(call)
    Box(Modifier.fillMaxWidth().background(CallBrand).statusBarsPadding().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp), contentAlignment = Alignment.CenterStart) {
        Text("$name · ${if (call.active) "%d:%02d".format(secs / 60, secs % 60) else "calling"} — tap to return", color = Color(0xFF04120A), fontWeight = FontWeight.Medium)
    }
}

/** Call-screen scale: 1.0 on a normal phone, smaller on a short one so the end-call button stays on screen, a little larger on a tablet. */
@Composable
private fun cs(): Float {
    val h = androidx.compose.ui.platform.LocalConfiguration.current.screenHeightDp.toFloat()
    val cap = if (h > 1000f) 1.3f else 1f
    return minOf((h - 360f) / 340f, (h - 260f) / 488f).coerceIn(0.6f, cap)
}

/** The call sheets (More, audio route) open in their own window, which gets Android's default light navigation bar: a white strip under the
 *  dark sheet. Paint that window's navigation bar the sheet's own colour and give it light icons. */
@Composable
private fun DarkSheetBars() {
    val view = androidx.compose.ui.platform.LocalView.current
    androidx.compose.runtime.SideEffect {
        var v: android.view.View? = view; var window: android.view.Window? = null
        while (v != null && window == null) { window = (v as? androidx.compose.ui.window.DialogWindowProvider)?.window; v = v.parent as? android.view.View }
        window?.let { w ->
            w.navigationBarColor = CallSheet.toArgb()
            if (android.os.Build.VERSION.SDK_INT >= 29) w.isNavigationBarContrastEnforced = false
            androidx.core.view.WindowCompat.getInsetsController(w, w.decorView).isAppearanceLightNavigationBars = false
        }
    }
}

/** Call waiting: someone calls while this call is going on. */
@Composable
private fun WaitingBanner(w: CallInfo, engine: SipEngine) {
    val app = LocalApp.current
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).background(Color(0xFF2A2F2C), androidx.compose.foundation.shape.RoundedCornerShape(16.dp)).padding(14.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("${app.contacts.nameFor(w)} is calling", color = CallText, fontWeight = FontWeight.SemiBold, maxLines = 1)
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            TextButton({ engine.hangup(w.id) }) { Text("Decline", color = CallDanger) }
            Button({ engine.answer(w.id) }) { Text("Hold & accept") }
            TextButton({ engine.answerEndingCurrent(w.id) }) { Text("End & accept", color = CallDanger) }
        }
    }
}
