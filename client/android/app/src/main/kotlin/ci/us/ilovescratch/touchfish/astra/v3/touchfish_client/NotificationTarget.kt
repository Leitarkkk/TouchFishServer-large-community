package ci.us.ilovescratch.touchfish.astra.v3.touchfish_client

import java.net.URLDecoder
import java.net.URLEncoder

data class NotificationScope(val communityId: String, val uid: Long) {
    // Android uses the full tag + ID, not just a collision-prone hash of the account.
    val tag = "communityId=${URLEncoder.encode(communityId, "UTF-8").replace("+", "%20")}&uid=$uid"
}

data class NotificationTarget(val scope: NotificationScope, val roomId: String, val mid: Long?) {
    val route = "/chat/$roomId?${scope.tag}" + (mid?.let { "&mid=$it" } ?: "")
    val uri = "touchfish://$route"
    val tag = "${scope.tag}:$roomId"

    companion object {
        val roomPattern = Regex("[UG](?:0|[1-9][0-9]*)")
        private val link = Regex(
            """touchfish:///chat/(${roomPattern.pattern})\?communityId=([^&]+)&uid=(0|[1-9][0-9]*)(?:&mid=([1-9][0-9]*))?""",
        )

        // Only accept the canonical link produced above. In particular, don't apply
        // legacy unscoped notifications to whichever account happens to be active.
        fun parse(uri: String?): NotificationTarget? {
            val match = link.matchEntire(uri ?: return null) ?: return null
            val (room, encoded, uid, mid) = match.destructured
            val communityId = try {
                URLDecoder.decode(encoded, "UTF-8")
            } catch (_: IllegalArgumentException) {
                return null
            }
            if (communityId.isBlank()) return null
            val scope = NotificationScope(communityId, uid.toLongOrNull() ?: return null)
            return NotificationTarget(scope, room, mid.toLongOrNull()).takeIf { it.uri == uri }
        }
    }
}
