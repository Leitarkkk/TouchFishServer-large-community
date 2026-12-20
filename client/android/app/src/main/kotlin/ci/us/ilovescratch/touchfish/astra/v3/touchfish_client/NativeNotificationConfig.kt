package ci.us.ilovescratch.touchfish.astra.v3.touchfish_client

import android.content.Context

class NativeNotificationConfig private constructor(
    val scope: NotificationScope,
    val password: String,
    val baseUrl: String,
    private val generation: Long,
) {
    // A request may outlive a switch, even A -> B -> A. Never reload a different
    // account's credentials into it or publish a result from the old generation.
    fun isCurrent(): Boolean = generation == currentGeneration

    companion object {
        private const val PREFS = "touchfish_native_notifications"
        private const val COMMUNITY_ID = "community_id"
        private const val UID = "uid"
        private const val PASSWORD = "password"
        private const val BASE_URL = "base_url"
        @Volatile private var currentGeneration = 0L

        @Synchronized
        internal fun invalidatePendingRequests() {
            currentGeneration++
        }

        @Synchronized
        fun load(context: Context, requiredScope: NotificationScope? = null): NativeNotificationConfig? =
            from(context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).all, requiredScope)

        internal fun from(values: Map<String, *>, requiredScope: NotificationScope?): NativeNotificationConfig? {
            val communityId = values[COMMUNITY_ID] as? String
            val uid = values[UID] as? Long ?: return null
            if (communityId.isNullOrBlank() || uid <= 0) return null
            val scope = NotificationScope(communityId, uid)
            if (requiredScope != null && requiredScope != scope) return null
            val password = values[PASSWORD] as? String
            val baseUrl = (values[BASE_URL] as? String)?.trimEnd('/')
            if (password.isNullOrEmpty() || baseUrl.isNullOrBlank()) return null
            return NativeNotificationConfig(scope, password, baseUrl, currentGeneration)
        }

        @Synchronized
        fun save(context: Context, scope: NotificationScope, password: String, baseUrl: String) {
            val normalizedBaseUrl = baseUrl.trimEnd('/')
            val previous = load(context)
            if (previous?.scope != scope || previous.baseUrl != normalizedBaseUrl) {
                clearState(context)
            } else if (previous.password == password) {
                return
            }
            invalidatePendingRequests()
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString(COMMUNITY_ID, scope.communityId)
                .putLong(UID, scope.uid)
                .putString(PASSWORD, password)
                .putString(BASE_URL, normalizedBaseUrl)
                .apply()
        }

        @Synchronized
        fun clear(context: Context) {
            invalidatePendingRequests()
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
            clearState(context)
        }

        private fun clearState(context: Context) {
            context.getSharedPreferences("touchfish_background_state", Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply()
        }
    }
}
