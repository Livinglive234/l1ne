package com.livenet.l1ne.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PushTest {
    @Test fun relayAddressesAreCleanedAndChecked() {
        assertEquals("https://push.example.org", RelayUrl.clean("  https://push.example.org/ "))
        assertEquals("https://push.example.org:8443/relay", RelayUrl.clean("https://push.example.org:8443/relay/"))
        assertNull(RelayUrl.clean(""), "empty"); assertNull(RelayUrl.clean("push.example.org"), "no scheme"); assertNull(RelayUrl.clean("ftp://push.example.org"), "not http")
        assertNull(RelayUrl.clean("https://"), "no host"); assertNull(RelayUrl.clean("https://push example.org"), "a space"); assertNull(RelayUrl.clean("https://a.org/x?y=1"), "a query")
    }
    @Test fun plainHttpIsOffUnlessAskedForAndThenOnlyForYourOwnNetwork() {
        assertNull(RelayUrl.clean("http://10.0.2.2:8099/relay"), "a release build takes https only: the wake-up secret must not cross a network unprotected")
        assertNull(RelayUrl.clean("http://push.example.org", true), "http on the internet would send the secret in the clear")
        assertNull(RelayUrl.clean("http://8.8.8.8:8080", true), "a public address")
        for (u in listOf("http://localhost:8080", "http://10.0.2.2:8099/relay", "http://192.168.1.20:8080", "http://172.20.0.5", "http://relay.home.arpa", "http://nas.local:8080", "http://[::1]:8080", "http://127.0.0.1:9"))
            assertEquals(u.trimEnd('/'), RelayUrl.clean(u, true), u)
        assertNull(RelayUrl.clean("http://172.32.0.1", true), "172.32 is public")
        assertNull(RelayUrl.clean("http://192.169.1.1", true), "192.169 is public")
    }
    @Test fun theWakeAddressIsTheRelayPlusThePushId() {
        assertEquals("https://push.example.org/v1/wake/abc", RelayUrl.wakeUrl("https://push.example.org/", "abc"))
    }
    @Test fun modesHaveWireNamesAndDefaultToNone() {
        assertEquals(PushMode.WEBHOOK, PushMode.of("webhook")); assertEquals(PushMode.PROXY, PushMode.of("proxy")); assertEquals(PushMode.NONE, PushMode.of(null)); assertEquals(PushMode.NONE, PushMode.of("x"))
        assertTrue(Account().pushMode == PushMode.NONE && Account().pushRelay.isEmpty() && Account().pushId.isEmpty(), "a new account has no push")
    }
}
