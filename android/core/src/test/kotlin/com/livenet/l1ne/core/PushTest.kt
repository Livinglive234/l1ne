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
    @Test fun pushIsOffForANewAccountAndTheOldModeNamesMeanOn() {
        assertEquals(PushMode.ON, PushMode.of("on")); for (old in listOf("webhook", "proxy", "key")) assertEquals(PushMode.ON, PushMode.of(old), old)
        for (off in listOf("none", "", null, "whatever")) assertEquals(PushMode.NONE, PushMode.of(off), "$off")
        assertTrue(Account().pushMode == PushMode.NONE && Account().pushRelay.isEmpty() && Account().pushId.isEmpty(), "a new account has push off and nothing registered")
    }
    @Test fun theIdAndSecretOfAnExtensionAreDerivedFromThePbxKey() {
        val k = "pbx-push-key-0123456789abcdef"            // the same vectors are checked in Python (the relay test), Swift and the dialplan snippet
        assertEquals("3221b074d0777cf1e8d75c107dd58845cbbea58f", PushKey.pushId(k, "7100")); assertEquals("ea8209b49a1e942a5d143f47379b68519614612a", PushKey.secret(k, "7100"))
        assertEquals("84d7837748758ee770cf78c2911cad49fa8f62b9", PushKey.pushId(k, "1001")); assertEquals("992078fd1babc3235fe32508ce531a21f1185ded", PushKey.secret(k, "1001"))
        assertEquals(PushKey.pushId(k, "7100"), PushKey.pushId("  $k ", " 7100 "), "spaces around the key or the extension do not matter")
        assertTrue(PushKey.pushId(k, "7100") != PushKey.secret(k, "7100") && PushKey.pushId(k, "7100") != PushKey.pushId(k, "7101"))
    }
    @Test fun aShortKeyIsNotUsable() { assertTrue(!PushKey.usable("short") && !PushKey.usable("   a b c   ") && PushKey.usable("pbx-push-key-0123456789abcdef")) }
}
