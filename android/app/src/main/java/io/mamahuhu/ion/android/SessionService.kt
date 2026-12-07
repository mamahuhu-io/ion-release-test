package io.mamahuhu.ion.android

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** User-visible, opt-in interactive SSH retention. Process death ends all sessions. */
class SessionService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val app = application as IonApplication
        if (intent?.action == "disconnect") {
            app.sessions.toList().forEach { it.close() }
            app.sessions.clear()
            stopSelf()
            return START_NOT_STICKY
        }
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel("ssh-sessions", tr("活动 SSH 会话"), NotificationManager.IMPORTANCE_LOW)
        )
        val open =
            PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        val stop =
            PendingIntent.getService(
                this,
                1,
                Intent(this, SessionService::class.java).setAction("disconnect"),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        val notification =
            Notification.Builder(this, "ssh-sessions")
                .setSmallIcon(io.mamahuhu.ion.android.R.drawable.ic_ion_notification)
                .setContentTitle(tr("Ion · SSH 会话运行中"))
                .setContentText(trf("%1\$s 个会话。点此返回终端。", app.sessions.count { it.alive.value }))
                .setContentIntent(open)
                .setOngoing(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .addAction(Notification.Action.Builder(null, tr("断开全部"), stop).build())
                .build()
        if (Build.VERSION.SDK_INT >= 34)
            startForeground(1, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, notification)
        return START_NOT_STICKY
    }
}
