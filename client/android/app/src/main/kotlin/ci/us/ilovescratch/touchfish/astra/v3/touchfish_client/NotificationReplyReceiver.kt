package ci.us.ilovescratch.touchfish.astra.v3.touchfish_client

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.app.RemoteInput

class NotificationReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val text = RemoteInput.getResultsFromIntent(intent)
            ?.getCharSequence(BackgroundNotificationService.REPLY_INPUT_KEY)
            ?.toString()
            ?.trim()
        val target = NotificationTarget.parse(intent.dataString) ?: return
        val notificationId = intent.getIntExtra(
            BackgroundNotificationService.EXTRA_NOTIFICATION_ID,
            -1,
        )
        if (text.isNullOrEmpty() || notificationId < 0) return
        val config = NativeNotificationConfig.load(context, target.scope) ?: return

        val pendingResult = goAsync()
        Thread {
            val sent = try {
                TouchFishApiClient(config).sendMessage(target.roomId, text, "c${System.nanoTime()}")
            } catch (_: Exception) {
                false
            }
            Handler(Looper.getMainLooper()).post {
                try {
                    if (!config.isCurrent()) return@post
                    val manager = context.getSystemService(NotificationManager::class.java)
                    if (sent) {
                        manager.cancel(target.tag, notificationId)
                    } else {
                        manager.notify(
                            target.tag,
                            notificationId,
                            BackgroundNotificationService.buildReplyFailedNotification(
                                context,
                                target,
                                notificationId,
                            ),
                        )
                    }
                } finally {
                    pendingResult.finish()
                }
            }
        }.start()
    }
}
