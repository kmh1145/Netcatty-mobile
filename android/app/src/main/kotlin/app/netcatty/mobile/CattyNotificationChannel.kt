package app.netcatty.mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Bridges Catty Agent background notifications (with inline Allow / Deny actions
 * for command approval) between Android and Flutter.
 */
class CattyNotificationChannel(
    private val activity: MainActivity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val CHANNEL_NAME = "app.netcatty.mobile/catty_notifications"
        const val ALERT_CHANNEL_ID = "netcatty_catty_alerts"
        const val ACTION_ALLOW = "app.netcatty.mobile.CATTY_ALLOW"
        const val ACTION_DENY = "app.netcatty.mobile.CATTY_DENY"
        const val EXTRA_SESSION_ID = "session_id"
        const val EXTRA_OPEN_CATTY = "open_catty"
        const val NOTIFICATION_ID = 702

        @Volatile
        private var activeChannel: MethodChannel? = null

        @Volatile
        private var activeContext: Context? = null

        fun handleAction(context: Context, action: String?, sessionId: String?) {
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            manager?.cancel(NOTIFICATION_ID)
            if (sessionId.isNullOrEmpty()) return
            when (action) {
                ACTION_ALLOW -> activeChannel?.invokeMethod(
                    "approvalDecision",
                    mapOf("sessionId" to sessionId, "allowed" to true),
                )
                ACTION_DENY -> activeChannel?.invokeMethod(
                    "approvalDecision",
                    mapOf("sessionId" to sessionId, "allowed" to false),
                )
            }
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private var pendingOpenSessionId: String? = null

    init {
        activeChannel = channel
        activeContext = activity.applicationContext
        createChannel()
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "notify" -> {
                    val kind = call.argument<String>("kind") ?: "done"
                    val title = call.argument<String>("title") ?: "Catty Agent"
                    val body = call.argument<String>("body") ?: ""
                    val sessionId = call.argument<String>("sessionId") ?: ""
                    val allowLabel = call.argument<String>("allowLabel") ?: "允许执行"
                    val denyLabel = call.argument<String>("denyLabel") ?: "拒绝"
                    showNotification(
                        kind = kind,
                        title = title,
                        body = body,
                        sessionId = sessionId,
                        allowLabel = allowLabel,
                        denyLabel = denyLabel,
                    )
                    result.success(null)
                }
                "clearNotifications" -> {
                    cancelNotification()
                    result.success(null)
                }
                "consumePendingOpenSession" -> {
                    val id = pendingOpenSessionId
                    pendingOpenSessionId = null
                    result.success(id)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun handleIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.getBooleanExtra(EXTRA_OPEN_CATTY, false)) {
            val sessionId = intent.getStringExtra(EXTRA_SESSION_ID) ?: return
            pendingOpenSessionId = sessionId
            channel.invokeMethod("openSession", mapOf("sessionId" to sessionId))
            intent.removeExtra(EXTRA_OPEN_CATTY)
        }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = activity.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                ALERT_CHANNEL_ID,
                "Catty Agent 提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "Catty Agent 待确认命令、完成与失败提醒"
                enableVibration(true)
            },
        )
    }

    private fun showNotification(
        kind: String,
        title: String,
        body: String,
        sessionId: String,
        allowLabel: String,
        denyLabel: String,
    ) {
        val manager =
            activity.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
        val openIntent = Intent(activity, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_CATTY, true)
            putExtra(EXTRA_SESSION_ID, sessionId)
        }
        val contentIntent = PendingIntent.getActivity(
            activity,
            7020,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(activity, ALERT_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(activity).setPriority(Notification.PRIORITY_HIGH)
        }
        builder
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentIntent(contentIntent)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)

        if (body.isNotEmpty()) {
            builder.setContentText(body)
            builder.setStyle(Notification.BigTextStyle().bigText(body))
        }

        if (kind == "approval" && sessionId.isNotEmpty()) {
            val allowIntent = Intent(activity, CattyNotificationReceiver::class.java).apply {
                action = ACTION_ALLOW
                putExtra(EXTRA_SESSION_ID, sessionId)
            }
            val denyIntent = Intent(activity, CattyNotificationReceiver::class.java).apply {
                action = ACTION_DENY
                putExtra(EXTRA_SESSION_ID, sessionId)
            }
            val allowPending = PendingIntent.getBroadcast(
                activity,
                7021,
                allowIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val denyPending = PendingIntent.getBroadcast(
                activity,
                7022,
                denyIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(
                Notification.Action.Builder(null, allowLabel, allowPending).build(),
            )
            builder.addAction(
                Notification.Action.Builder(null, denyLabel, denyPending).build(),
            )
        }

        try {
            manager.notify(NOTIFICATION_ID, builder.build())
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS not granted on Android 13+.
        }
    }

    private fun cancelNotification() {
        val manager =
            activity.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        manager?.cancel(NOTIFICATION_ID)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        if (activeChannel === channel) {
            activeChannel = null
            activeContext = null
        }
    }
}
