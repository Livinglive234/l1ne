package com.livenet.l1ne.ui

import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.livenet.l1ne.L1neApplication
import com.livenet.l1ne.core.Account as CoreAccount
import com.livenet.l1ne.core.Account

val LocalApp = compositionLocalOf<L1neApplication> { error("no app") }

/** A person to show: a name, a SIP address (user@domain) and the account that dials them. */
data class PersonTarget(val name: String, val address: String, val accountID: String?)

/** Where a full-screen page sits on top of the tabs. */
sealed interface Dest {
    data class Person(val p: PersonTarget) : Dest
    data class Thread(val accountID: String, val peer: String) : Dest
    data object NewMessage : Dest
    data object Settings : Dest
    data object Accounts : Dest
    data class Account(val id: String?) : Dest
    data object AdvancedCalls : Dest
    data object SipLog : Dest
    data object ContactsSync : Dest
}

@Composable
fun Avatar(size: Dp, initials: String = "", bg: androidx.compose.ui.graphics.Color = L1neColors.Surface) {
    Box(Modifier.clearAndSetSemantics {}.size(size).clip(CircleShape).background(bg), contentAlignment = Alignment.Center) {
        if (initials.isEmpty()) Icon(Icons.Filled.Person, null, Modifier.size(size * 0.5f), tint = L1neColors.Muted)
        else Text(initials, fontSize = with(androidx.compose.ui.platform.LocalDensity.current) { (size * 0.36f).toSp() }, fontWeight = FontWeight.SemiBold, color = L1neColors.Brand)
    }
}

fun initialsOf(name: String): String =
    if (name.firstOrNull()?.isLetter() == true) name.split(' ').filter { it.isNotEmpty() }.take(2).map { it.first() }.joinToString("").uppercase() else ""

/** The round green call button used in Recents, Contacts and Voicemail. */
@Composable
fun CallCircleButton(name: String, video: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.size(40.dp).clip(CircleShape).background(L1neColors.Brand.copy(alpha = 0.16f)).border(1.dp, L1neColors.Brand.copy(alpha = 0.5f), CircleShape).clickable(onClick = onClick),
        contentAlignment = Alignment.Center) { Icon(if (video) Icons.Filled.Videocam else Icons.Filled.Call, if (video) "Video call $name" else "Call $name", Modifier.size(20.dp), tint = L1neColors.Brand) }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageScaffold(title: String, onBack: (() -> Unit)?, actions: @Composable RowScope.() -> Unit = {}, content: @Composable (PaddingValues) -> Unit) {
    Scaffold(containerColor = L1neColors.Bg, topBar = {
        TopAppBar(title = { Text(title) }, navigationIcon = { if (onBack != null) IconButton(onBack) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back") } },       // none beside a list (the wide layout)
           
            actions = actions, colors = TopAppBarDefaults.topAppBarColors(containerColor = L1neColors.Bg))
    }, content = content)
}

@Composable
fun SectionHeader(text: String) = Text(text, style = MaterialTheme.typography.labelLarge, color = L1neColors.Muted, modifier = Modifier.padding(start = 16.dp, top = 20.dp, bottom = 6.dp))

/** A rounded card holding rows, like a grouped list section on iOS. */
@Composable
fun Card(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Column(modifier.fillMaxWidth().padding(horizontal = 16.dp).clip(MaterialTheme.shapes.large).background(L1neColors.Surface), content = content)

@Composable
fun FooterText(text: String) = Text(text, style = MaterialTheme.typography.bodySmall, color = L1neColors.Muted, modifier = Modifier.padding(start = 32.dp, end = 32.dp, top = 6.dp))

@Composable
fun SwitchRow(title: String, checked: Boolean, enabled: Boolean = true, subtitle: String? = null, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled) { onChange(!checked) }.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { Text(title); if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = L1neColors.Muted) }
        Switch(checked, onChange, enabled = enabled)
    }
}

@Composable
fun NavRow(title: String, value: String? = null, icon: ImageVector? = null, danger: Boolean = false, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
        if (icon != null) { Icon(icon, null, tint = if (danger) L1neColors.Danger else L1neColors.Brand); Spacer(Modifier.width(12.dp)) }
        Text(title, Modifier.weight(1f), color = if (danger) L1neColors.Danger else L1neColors.Text)
        if (value != null) Text(value, Modifier.widthIn(max = 150.dp).padding(start = 8.dp), color = L1neColors.Muted, textAlign = androidx.compose.ui.text.style.TextAlign.End)
        if (!danger && icon == null) Icon(Icons.Filled.ChevronRight, null, tint = L1neColors.Muted)
    }
}

@Composable fun RowDivider() = HorizontalDivider(Modifier.padding(start = 16.dp), color = L1neColors.Border)

/** Who a call is with: the contact's name, else what the caller sent as their name, else the number. */
fun com.livenet.l1ne.data.ContactsStore.nameFor(call: com.livenet.l1ne.sip.CallInfo): String =
    name(call.number, call.peerAddress.substringAfter('@', "")) ?: call.sentName

/** Names the account only when there is more than one, so a single-account phone never sees "which line" labels. */
fun accountTitle(accounts: List<CoreAccount>, id: String?) = if (accounts.size > 1) accounts.firstOrNull { it.id == id }?.title else null

/** Swipe a row to the left to delete it, like the swipe actions on iOS. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SwipeToDelete(onDelete: () -> Unit, snapBack: Boolean = false, content: @Composable () -> Unit) {
    // snapBack: the row slides back and stays (a question is asked first); otherwise it is dismissed as soon as it is swiped
    val state = rememberSwipeToDismissBoxState(confirmValueChange = { if (it == SwipeToDismissBoxValue.EndToStart) { onDelete(); !snapBack } else false })
    SwipeToDismissBox(state, enableDismissFromStartToEnd = false, backgroundContent = {
        Box(Modifier.fillMaxSize().background(L1neColors.Danger).padding(end = 24.dp), contentAlignment = Alignment.CenterEnd) {
            Icon(Icons.Filled.Delete, "Delete", tint = androidx.compose.ui.graphics.Color.White)
        }
    }) { Box(Modifier.background(L1neColors.Bg)) { content() } }
}

/** The picture, title and optional line shown where a list is empty. */
@Composable
fun EmptyState(icon: ImageVector, title: String, body: String? = null, modifier: Modifier = Modifier.fillMaxSize().padding(32.dp)) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
        Icon(icon, null, Modifier.size(56.dp), tint = L1neColors.Muted)
        Spacer(Modifier.height(12.dp))
        Text(title, style = MaterialTheme.typography.titleLarge)
        body?.let { Text(it, color = L1neColors.Muted, modifier = Modifier.padding(top = 8.dp)) }
    }
}
