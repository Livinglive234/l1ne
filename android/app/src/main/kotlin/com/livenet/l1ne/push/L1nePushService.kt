package com.livenet.l1ne.push

import com.livenet.l1ne.L1neApplication
import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

/** Receives what the UnifiedPush distributor (ntfy and the like) delivers: the phone's endpoint, and the wake-ups. */
class L1nePushService : PushService() {
    private val push get() = (application as L1neApplication).push
    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) { push.onAddress(endpoint.url) }
    override fun onMessage(message: PushMessage, instance: String) { push.onWake(com.livenet.l1ne.push.Push.eventOf(message.content)) }       // any message is a wake-up: the relay puts nothing in it that L1ne needs
    override fun onRegistrationFailed(reason: FailedReason, instance: String) { com.livenet.l1ne.core.SipLog.add("[push] the push app refused: $reason") }
    override fun onUnregistered(instance: String) { push.onUnregistered() }
}
