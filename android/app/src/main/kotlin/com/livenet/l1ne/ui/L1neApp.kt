package com.livenet.l1ne.ui

import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.ui.unit.IntOffset
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Chat
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private enum class Tab(val label: String, val icon: ImageVector) {
    Recents("Recents", Icons.Filled.History), Contacts("Contacts", Icons.Filled.People), Chats("Chats", Icons.AutoMirrored.Filled.Chat), Keypad("Keypad", Icons.Filled.Dialpad), Voicemail("Voicemail", Icons.Filled.Voicemail),
}

/** Until there is an account, the welcome screen is shown (it comes back if the last account is removed); after that, the tabs. */
@Composable
fun L1neApp() {
    val app = LocalApp.current
    val accounts by app.store.accounts.collectAsState()
    var signingIn by remember { mutableStateOf(false) }      // the welcome screen stays up while a first login is being checked
    var adding by remember { mutableStateOf(false) }         // "Add account" shows the same welcome screen on top of the tabs, so adding an account feels like the first one
    if (accounts.isEmpty()) adding = false
    if (accounts.isEmpty() || signingIn && !adding) WelcomeScreen(signingIn, { signingIn = it }) else Box {
        CompositionLocalProvider(LocalAddAccount provides { adding = true }) { MainTabs() }
        if (adding) Surface(Modifier.fillMaxSize().pointerInput(Unit) {}, color = L1neColors.Bg) { WelcomeScreen(signingIn, { signingIn = it }, onClose = { adding = false }) }
    }
    val notice by app.engine.notice.collectAsState()
    notice?.let { n -> Box(Modifier.fillMaxSize().padding(top = 48.dp, start = 16.dp, end = 16.dp), contentAlignment = Alignment.TopCenter) {
        Surface(shape = MaterialTheme.shapes.large, color = L1neColors.Surface, border = androidx.compose.foundation.BorderStroke(1.dp, L1neColors.Danger), modifier = Modifier.clickable { app.engine.notice.value = null }) {
            Text(n, Modifier.padding(12.dp), style = MaterialTheme.typography.bodySmall, textAlign = androidx.compose.ui.text.style.TextAlign.Center) } } }
    val setup by app.pendingSetup.collectAsState()
    setup?.let { link -> LinkDialog(link) { app.pendingSetup.value = null } }
}

/** Lets the Accounts screen open the welcome screen to add an account. */
val LocalAddAccount = staticCompositionLocalOf<() -> Unit> { {} }

/** Tabs like iOS: Recents, Contacts, Chats, Keypad, and an optional Voicemail tab. The avatar at the top left opens the profile menu. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MainTabs() {
    val app = LocalApp.current
    val calls by app.engine.calls.collectAsState()
    val vmTab by app.settings.vmTabF.collectAsState(); val voicemail by app.engine.voicemail.collectAsState(); val convs by app.messages.conversations.collectAsState()
    val accounts by app.store.accounts.collectAsState(); val selId by app.store.selectedId.collectAsState()
    var tab by remember { mutableStateOf(Tab.Recents) }
    var menu by remember { mutableStateOf(false) }
    val stack = remember { mutableStateListOf<Dest>() }
    val tabs = Tab.entries.filter { it != Tab.Voicemail || vmTab }
    if (tab !in tabs) tab = Tab.Recents
    // wide windows (a tablet, an unfolded foldable, a landscape split): the list on the left and the person or conversation on the right
    val windowDp = androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp
    val wide = useTwoPanes(windowDp)       // 700 dp or more. A folded, half open or unfolded foldable is treated by its width alone: half open looks exactly like open
    val listDp = listPaneWidthDp(windowDp)
    var pane by remember { mutableStateOf<Dest?>(null) }
    fun open(d: Dest) { if (wide && (d is Dest.Person || d is Dest.Thread)) pane = d else stack.add(d) }
    LaunchedEffect(tab) { pane = null }
    LaunchedEffect(wide) {       // the window changed width: the open person or conversation moves between the right pane and a page on top of the list
        if (!wide) pane?.let { stack.add(it); pane = null }
        else stack.lastOrNull()?.takeIf { it is Dest.Person || it is Dest.Thread }?.let { stack.removeAt(stack.lastIndex); pane = it }
    }
    fun back() { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }
    // Leaving a page with the keyboard up (a chat you were typing in): the keyboard goes first, then the page slides out. Otherwise the page's layout shrinks and the keyboard
    // stays over the list while it leaves, and the slide looks like the page just drops away.
    val focus = androidx.compose.ui.platform.LocalFocusManager.current; val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    val density = androidx.compose.ui.platform.LocalDensity.current; val scope = rememberCoroutineScope(); val ime = WindowInsets.ime
    fun leave() {
        if (ime.getBottom(density) == 0) { back(); return }
        focus.clearFocus(); keyboard?.hide()
        scope.launch { kotlinx.coroutines.withTimeoutOrNull(600) { snapshotFlow { ime.getBottom(density) }.first { it == 0 } }; back() }
    }
    var minimized by remember { mutableStateOf(false) }
    // On the lock screen only the call itself is shown: it can't be minimized to the app behind it, and locking the phone closes the app behind it.
    val lockCtx = androidx.compose.ui.platform.LocalContext.current
    fun locked() = (lockCtx.getSystemService(android.content.Context.KEYGUARD_SERVICE) as android.app.KeyguardManager).isKeyguardLocked
    androidx.compose.runtime.DisposableEffect(lockCtx) {
        val r = object : android.content.BroadcastReceiver() { override fun onReceive(c: android.content.Context?, i: android.content.Intent?) { minimized = false } }
        lockCtx.registerReceiver(r, android.content.IntentFilter(android.content.Intent.ACTION_SCREEN_OFF))
        onDispose { runCatching { lockCtx.unregisterReceiver(r) } }
    }
    val pendingDial by app.pendingDial.collectAsState()
    val pendingNav by app.pendingNav.collectAsState()
    LaunchedEffect(pendingNav) {         // a tap on a notification: the conversation, the voicemail tab (or the keypad's voicemail) or Recents
        val nav = pendingNav ?: return@LaunchedEffect; app.pendingNav.value = null; stack.clear(); pane = null
        when (nav) {
            is com.livenet.l1ne.sip.Nav.Thread -> { tab = Tab.Chats; if (nav.accountID.isNotEmpty() && nav.peer.isNotEmpty()) open(Dest.Thread(nav.accountID, nav.peer)) }
            com.livenet.l1ne.sip.Nav.Recents -> tab = Tab.Recents
            com.livenet.l1ne.sip.Nav.Voicemail -> tab = if (Tab.Voicemail in tabs) Tab.Voicemail else Tab.Keypad
        }
    }
    LaunchedEffect(pendingDial) { if (pendingDial != null) { tab = Tab.Keypad; stack.clear(); if (app.engine.currentCall != null) minimized = true } }
    val currentId by app.engine.currentId.collectAsState()
    // read both flows here, so this screen recomposes (and the call screen goes away) the moment the last call ends
    val live = if (calls.isEmpty()) null else calls.firstOrNull { it.id == currentId } ?: calls.firstOrNull { it.active } ?: calls.firstOrNull()
    LaunchedEffect(live?.id) { minimized = false }
    val unread = convs.sumOf { it.unread }; val newVoicemail = voicemail.values.sum()

    Column(Modifier.fillMaxSize().background(L1neColors.Bg)) {
    if (live != null && minimized) CallBar(live) { minimized = false }
    Box(Modifier.weight(1f).then(if (live != null && minimized) Modifier.consumeWindowInsets(WindowInsets.statusBars) else Modifier)) {
    Scaffold(
        containerColor = L1neColors.Bg,
        topBar = {
            TopAppBar(
                title = { if (tab != Tab.Keypad) Text(tab.label) },
                navigationIcon = {
                    Box {
                        IconButton({ menu = true }, Modifier.semantics { contentDescription = "Accounts and settings" }) { ProfileAvatar(36.dp, app.store.selected?.initials ?: "") }
                        ProfileMenu(menu, { menu = false }, onAccounts = { menu = false; open(Dest.Accounts) }, onSettings = { menu = false; open(Dest.Settings) })
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = L1neColors.Bg),
            )
        },
        bottomBar = {
            NavigationBar {
                tabs.forEach {
                    NavigationBarItem(selected = tab == it, onClick = { tab = it },
                        icon = { BadgedBox({ val n = if (it == Tab.Chats) unread else if (it == Tab.Voicemail) newVoicemail else 0; if (n > 0) Badge(containerColor = L1neColors.Brand) { Text("$n", fontSize = capped(11f, 1.15f)) } }) { Icon(it.icon, it.label) } },
                        label = { Text(it.label, maxLines = 1, softWrap = false, fontSize = capped(11f, 1.15f)) })   // four tabs on a 360 dp phone: at the largest font the labels were cut ("Contac")
                }
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            if (wide && tab == Tab.Keypad) KeypadScreen(::open, wide = true)
            else if (wide && tab != Tab.Voicemail) Row(Modifier.fillMaxSize()) {
                Box(Modifier.width(listDp.dp).fillMaxHeight()) {
                    when (tab) {
                        Tab.Recents -> RecentsScreen(::open)
                        Tab.Contacts -> ContactsScreen(::open)
                        else -> ConversationsScreen(::open)
                    }
                }
                VerticalDivider(color = L1neColors.Border)
                Box(Modifier.weight(1f).fillMaxHeight()) {
                    when (val d = pane) {
                        is Dest.Person -> key(d) { PersonScreen(d.p, ::open, null) }
                        is Dest.Thread -> key(d) { ThreadScreen(d.accountID, d.peer, ::open, null) }
                        else -> Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                            Icon(if (tab == Tab.Chats) Icons.Filled.Forum else Icons.Filled.Person, null, Modifier.size(56.dp), tint = L1neColors.Muted)
                            Spacer(Modifier.height(12.dp))
                            Text(if (tab == Tab.Chats) "No chat selected" else "Nobody selected", style = MaterialTheme.typography.titleLarge)
                            Text(if (tab == Tab.Chats) "Pick one on the left, or start a new message." else "Pick someone on the left.", color = L1neColors.Muted)
                        }
                    }
                }
            }
            else Box(Modifier.widthIn(max = 720.dp).fillMaxSize()) {       // on a tablet the lists keep a readable width instead of stretching edge to edge
                when (tab) {
                    Tab.Recents -> RecentsScreen(::open)
                    Tab.Contacts -> ContactsScreen(::open)
                    Tab.Chats -> ConversationsScreen(::open)
                    Tab.Keypad -> KeypadScreen(::open)
                    Tab.Voicemail -> VoicemailScreen()
                }
            }
        }
    }

    // full-screen pages on top of the tabs: a new page is pulled in from the right over the one below, and going back pushes it out to the right, like iOS
    BackHandler(enabled = stack.isNotEmpty()) { leave() }
    AnimatedContent(
        targetState = PageState(stack.lastOrNull(), stack.size), modifier = Modifier.fillMaxSize(), label = "page",
        transitionSpec = {
            val slide = tween<IntOffset>(320, easing = FastOutSlowInEasing)
            // no size transform: the layer is always the whole screen, but a closed page (nothing) measures as empty, and the default size animation made the leaving page shrink toward the bottom right corner
            when {
                targetState.depth > initialState.depth -> (slideInHorizontally(slide) { it } togetherWith ExitTransition.None).apply { targetContentZIndex = 1f }        // the new page on top
                targetState.depth < initialState.depth -> (EnterTransition.None togetherWith slideOutHorizontally(slide) { it }).apply { targetContentZIndex = -1f }     // the old page stays on top while it leaves
                else -> EnterTransition.None togetherWith ExitTransition.None                                                                                              // one page replaced by another: no movement
            }.using(null)
        },
    ) { page ->
        page.dest?.let { d ->
            Surface(Modifier.fillMaxSize(), color = L1neColors.Bg) {
              Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) { Box(Modifier.widthIn(max = 720.dp).fillMaxSize()) {
                when (d) {
                    is Dest.Person -> PersonScreen(d.p, ::open, ::leave)
                    is Dest.Thread -> ThreadScreen(d.accountID, d.peer, ::open, ::leave)
                    Dest.NewMessage -> { NewMessageDialog({ d2 -> back(); open(d2) }, ::back) }
                    Dest.Settings -> SettingsScreen(::open, ::leave)
                    Dest.Accounts -> AccountsScreen(::open, ::leave)
                    is Dest.Account -> AccountEditorScreen(d.id, onBack = ::leave)
                    Dest.AdvancedCalls -> AdvancedCallsScreen(::leave)
                    Dest.SipLog -> SipLogScreen(::leave)
                    Dest.ContactsSync -> ContactsSyncScreen(::leave)
                }
              } }
            }
        }
    }
    }
    }
    live?.let { CallScreen(it, app.engine, minimized, { m -> minimized = m && !locked() }, { d -> if (!locked()) open(d) }) }
}

/** What the page layer shows: the page on top of the stack (none when only the tabs are showing) and how deep the stack is, which tells a push from a back. */
private data class PageState(val dest: Dest?, val depth: Int)

/** Round profile picture: the initials of the selected account, or a person glyph until an account exists. */
@Composable
fun ProfileAvatar(size: Dp, initials: String) {
    Box(Modifier.size(size).clip(CircleShape).background(L1neColors.Brand.copy(alpha = 0.18f)).border(1.dp, L1neColors.Brand.copy(alpha = 0.6f), CircleShape), contentAlignment = Alignment.Center) {
        if (initials.isNotEmpty()) Text(initials, fontSize = with(androidx.compose.ui.platform.LocalDensity.current) { (size * 0.4f).toSp() }, fontWeight = FontWeight.SemiBold, color = L1neColors.Brand)
        else Icon(Icons.Filled.Person, "Accounts and settings", Modifier.size(size * 0.55f), tint = L1neColors.Brand)
    }
}

/** Popup under the avatar, like the profile menu in Messages: "Accounts", then "Settings". */
@Composable
private fun ProfileMenu(expanded: Boolean, onDismiss: () -> Unit, onAccounts: () -> Unit, onSettings: () -> Unit) {
    DropdownMenu(expanded, onDismiss, shape = MaterialTheme.shapes.extraLarge, containerColor = L1neColors.Surface, modifier = Modifier.width(260.dp)) {
        DropdownMenuItem(text = { Text("Accounts", modifier = Modifier.padding(start = 6.dp)) }, leadingIcon = { Icon(Icons.Filled.AccountCircle, null, Modifier.width(44.dp)) }, onClick = onAccounts, contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp))
        HorizontalDivider(color = L1neColors.Border)
        DropdownMenuItem(text = { Text("Settings", modifier = Modifier.padding(start = 6.dp)) }, leadingIcon = { Icon(Icons.Filled.Settings, null, Modifier.width(44.dp)) }, onClick = onSettings, contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp))
    }
}
