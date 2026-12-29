package app.netcatty.mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class CattyNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val sessionId = intent.getStringExtra(CattyNotificationChannel.EXTRA_SESSION_ID)
        CattyNotificationChannel.handleAction(context, intent.action, sessionId)
    }
}
