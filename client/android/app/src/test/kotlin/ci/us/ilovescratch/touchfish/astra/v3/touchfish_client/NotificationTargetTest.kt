package ci.us.ilovescratch.touchfish.astra.v3.touchfish_client

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class NotificationTargetTest {
    @Test
    fun firstUserHasAValidRecipientAndPrivateRoom() {
        val scope = NotificationScope("first", 0)
        val target = NotificationTarget(scope, "U0", 1)
        assertEquals(target, NotificationTarget.parse(target.uri))
        val prefs = mapOf("uid" to 0L, "community_id" to "first",
            "password" to "p", "base_url" to "https://example.test")
        assertEquals(scope, NativeNotificationConfig.from(prefs, scope)?.scope)
    }

    @Test
    fun routePreservesOpaqueCommunityAndLongIdentifiers() {
        val target = NotificationTarget(NotificationScope("a &+/☃?#", 5000000000), "G123", 6000000000)
        assertEquals(
            "/chat/G123?communityId=a%20%26%2B%2F%E2%98%83%3F%23&uid=5000000000&mid=6000000000",
            target.route,
        )
    }

    @Test
    fun onlyScopedChatLinksCanBeOpenedOrRepliedTo() {
        val target = NotificationTarget(NotificationScope("汉&/%+", 42), "U5", 9007199254740993)
        assertEquals(target, NotificationTarget.parse(target.uri))
        val legacyMessage = target.copy(mid = null)
        assertEquals(legacyMessage, NotificationTarget.parse(legacyMessage.uri))
        for (uri in listOf(
            null,
            "touchfish:///chat/U5",
            "touchfish:///chat/U5?communityId=&uid=42",
            "touchfish:///chat/U5?communityId=%20&uid=42",
            "touchfish:///chat/U5?communityId=x&uid=42&mid=9223372036854775808",
            "touchfish:///chat/U5?communityId=other&uid=-1",
            "touchfish:///chat/U5?communityId=other&uid=42&mid=not-a-mid",
            "touchfish:///chat/U5?communityId=other&uid=42&uid=43",
            "touchfish:///chat/U5?communityId=bad%&uid=42",
            "touchfish:///chat/U5/extra?communityId=other&uid=42",
        )) assertEquals(uri, null, NotificationTarget.parse(uri))
    }

    @Test
    fun staleReplyNeverGetsCredentialsForADifferentAccountOrCommunity() {
        val values = mapOf("uid" to 7L, "password" to "p", "base_url" to "https://example.test/")
        val requested = NotificationScope("Aa", 7)
        val prefs = values + ("community_id" to "Aa")
        val current = NativeNotificationConfig.from(prefs, requested)
        assertEquals(requested, current?.scope)
        assertEquals("https://example.test", current?.baseUrl)
        assertEquals(null, NativeNotificationConfig.from(values, requested))
        assertEquals(null, NativeNotificationConfig.from(values + ("community_id" to ""), requested))
        assertEquals(null, NativeNotificationConfig.from(prefs, requested.copy(uid = 8)))
        // Aa and BB collide under String.hashCode: the Android notification tags must not.
        val switched = requested.copy(communityId = "BB")
        assertEquals(null, NativeNotificationConfig.from(prefs, switched))
        assertNotEquals(requested.tag, switched.tag)
        assertNotEquals(requested.tag, requested.copy(uid = 8).tag)
    }

    @Test
    fun pendingResultsStayInvalidEvenAfterReturningToTheSameScope() {
        val prefs = mapOf(
            "community_id" to "A", "uid" to 7L,
            "password" to "p", "base_url" to "https://example.test",
        )
        val old = requireNotNull(NativeNotificationConfig.from(prefs, null))
        assertEquals(true, old.isCurrent())
        NativeNotificationConfig.invalidatePendingRequests()
        val restored = requireNotNull(NativeNotificationConfig.from(prefs, null))
        assertEquals(false, old.isCurrent())
        assertEquals(true, restored.isCurrent())
    }

    @Test
    fun roomAggregationAndPendingIntentsDoNotAliasAcrossScopes() {
        val first = NotificationTarget(NotificationScope("Aa", 7), "G123", 1)
        val later = first.copy(mid = 2)
        assertEquals(first.tag, later.tag)
        assertNotEquals(first.uri, later.uri)
        for (different in listOf(
            first.copy(scope = NotificationScope("BB", 7)),
            first.copy(scope = NotificationScope("Aa", 8)),
            first.copy(roomId = "G124"),
        )) {
            assertNotEquals(first.tag, different.tag)
            assertNotEquals(first.uri, different.uri)
        }
    }
}
