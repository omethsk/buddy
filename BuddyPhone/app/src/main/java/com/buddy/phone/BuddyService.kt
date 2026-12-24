package com.buddy.phone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.IBinder

/**
 * Stays connected to your Mac in the background. When Buddy answers something you sent from the phone,
 * it rings you with a full-screen call and reads the answer out loud.
 */
class BuddyService : Service() {
    companion object {
        const val CH_STATUS = "status"; const val CH_CALL = "call2"
        @Volatile var latest: State? = null
        @Volatile var online = false
        @Volatile var problem = ""
        @Volatile var appVisible = false
        val listeners = mutableSetOf<() -> Unit>()

        fun start(ctx: Context) {
            val i = Intent(ctx, BuddyService::class.java)
            if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
        }

        fun channels(ctx: Context) {
            val nm = ctx.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(NotificationChannel(CH_STATUS, "Connected to Mac", NotificationManager.IMPORTANCE_MIN))
            nm.createNotificationChannel(NotificationChannel(CH_CALL, "Buddy calls", NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build())
                enableVibration(true); vibrationPattern = longArrayOf(0, 800, 600, 800, 600, 800)
            })
        }
    }

    @Volatile private var running = true
    private var announced = mutableSetOf<String>()

    override fun onBind(i: Intent?): IBinder? = null
    override fun onStartCommand(i: Intent?, flags: Int, id: Int) = START_STICKY

    override fun onCreate() {
        super.onCreate()
        channels(this)
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CH_STATUS).setSmallIcon(R.drawable.ic_stat)
            .setContentTitle("Buddy").setContentText("Connected to ${Api(this).macName}").setContentIntent(open).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE) else startForeground(1, n)
        Thread { loop() }.start()
    }

    override fun onDestroy() { running = false; super.onDestroy() }

    private fun loop() {
        val api = Api(this)
        var first = true
        while (running) {
            try {
                val s = api.state()
                online = true
                if (first) { s.turns.forEach { announced.add(it.id) }; first = false }
                latest = s
                check(api, s)
            } catch (e: Exception) { online = false; problem = e.message ?: e.javaClass.simpleName }
            synchronized(listeners) { listeners.toList() }.forEach { it() }
            Thread.sleep(if (appVisible) 1500 else 4000)
        }
    }

    /** Rings once Buddy has finished answering what you sent from the phone. */
    private fun check(api: Api, s: State) {
        val fresh = s.turns.filter { it.id !in announced }
        fresh.forEach { announced.add(it.id) }
        val waiting = api.waitingSince
        if (waiting.isEmpty() || s.busy) return
        val askedAt = s.turns.indexOfLast { it.fromUser && it.text == waiting }
        if (askedAt < 0) return
        val replies = s.turns.drop(askedAt + 1).filter { !it.fromUser }
        if (replies.isEmpty()) return
        api.waitingSince = ""
        if (appVisible || !api.callsOn) return
        ring(replies)
    }

    private fun ring(replies: List<Turn>) {
        val last = replies.last()
        val i = Intent(this, CallActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("text", replies.joinToString("\n\n") { it.text })
            .putExtra("choices", last.choices.toTypedArray())
            .putExtra("fileId", replies.lastOrNull { it.file != null }?.id)
            .putExtra("fileName", replies.lastOrNull { it.file != null }?.file)
        val full = PendingIntent.getActivity(this, 2, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val n = Notification.Builder(this, CH_CALL).setSmallIcon(R.drawable.ic_stat)
            .setContentTitle(if (last.choices.isNotEmpty()) "Buddy has a question" else "Buddy is calling")
            .setContentText(last.text.take(120))
            .setCategory(Notification.CATEGORY_CALL).setFullScreenIntent(full, true).setContentIntent(full)
            .setAutoCancel(true).setOngoing(false).build()
        n.flags = n.flags or Notification.FLAG_INSISTENT
        getSystemService(NotificationManager::class.java).notify(7, n)
    }
}
