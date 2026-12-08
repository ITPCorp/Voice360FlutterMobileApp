package com.appicator.itp_voice

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Voice360 Spaces meeting in progress: a phoneCall | microphone foreground
 * service with a call-style notification (Mute, Speaker, Leave; tap returns
 * to the meeting). Together with the meeting's self-managed Telecom
 * connection (flutter_callkit_incoming outgoing call, AppWake.meetingStart)
 * this keeps the microphone and playback alive with the screen off or the
 * app in the background, and lets Telecom hold the meeting for a cellular
 * call. Separate from CallOngoingService so a SIP call ending never takes the
 * meeting's foreground service down with it.
 */
class MeetingOngoingService : Service() {

    companion object {
        private const val TAG = "MeetingOngoing"
        private const val CHANNEL_ID = "voice360_meeting_active"
        const val NOTIFICATION_ID = 0x0360ACE5

        fun startOrUpdate(context: Context, name: String, muted: Boolean, status: String, startedAt: Long) {
            val i = Intent(context, MeetingOngoingService::class.java).apply {
                putExtra("name", name)
                putExtra("muted", muted)
                putExtra("status", status)
                putExtra("started_at", startedAt)
            }
            try {
                ContextCompat.startForegroundService(context, i)
            } catch (e: Exception) {
                Log.w(TAG, "startForegroundService refused: ${e.message}")
                (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                    .notify(NOTIFICATION_ID, build(context, i, callStyle = false))
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, MeetingOngoingService::class.java))
            (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIFICATION_ID)
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                nm.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "Meetings in progress", NotificationManager.IMPORTANCE_DEFAULT).apply {
                        setSound(null, null)
                        enableVibration(false)
                        setShowBadge(false)
                    }
                )
            }
        }

        private fun flags(): Int =
            PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)

        fun build(context: Context, i: Intent, callStyle: Boolean = true): Notification {
            ensureChannel(context)
            val name = i.getStringExtra("name").orEmpty().ifEmpty { "Voice360 meeting" }
            val muted = i.getBooleanExtra("muted", false)
            val status = i.getStringExtra("status") ?: "In meeting"
            val startedAt = i.getLongExtra("started_at", 0L)

            val open = PendingIntent.getActivity(
                context, 11,
                Intent(context, MainActivity::class.java).apply {
                    action = MainActivity.ACTION_OPEN_MEETING
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                },
                flags()
            )
            fun action(a: String, req: Int) = PendingIntent.getBroadcast(
                context, req, Intent(context, MeetingActionReceiver::class.java).setAction(a), flags()
            )
            val leave = action(MeetingActionReceiver.LEAVE, 14)
            val b = NotificationCompat.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_stat_voice360)
                .setContentTitle(name)
                .setContentText("$status${if (muted) " · muted" else ""} · tap to return")
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setContentIntent(open)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .addAction(0, if (muted) "Unmute" else "Mute", action(MeetingActionReceiver.MUTE, 12))
                .addAction(0, "Speaker", action(MeetingActionReceiver.SPEAKER, 13))
            if (callStyle) {
                val person = androidx.core.app.Person.Builder()
                    .setName(name)
                    .setIcon(androidx.core.graphics.drawable.IconCompat.createWithResource(context, R.drawable.notification_voice360))
                    .setImportant(true)
                    .build()
                b.setStyle(NotificationCompat.CallStyle.forOngoingCall(person, leave))
            } else {
                b.addAction(0, "Leave", leave)
            }
            if (startedAt > 0) b.setWhen(startedAt).setShowWhen(true).setUsesChronometer(true) else b.setShowWhen(false)
            return b.build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val n = try {
            build(this, intent ?: Intent())
        } catch (e: Exception) {
            Log.w(TAG, "CallStyle failed, plain notification: ${e.message}")
            build(this, intent ?: Intent(), callStyle = false)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                    ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                ) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                }
                try {
                    startForeground(NOTIFICATION_ID, n, type)
                } catch (e: Exception) {
                    Log.w(TAG, "startForeground($type) refused: ${e.message}")
                    startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL)
                }
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
        } catch (e: Exception) {
            Log.w(TAG, "foreground refused, plain notification: ${e.message}")
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(NOTIFICATION_ID, n)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    // Swiping the app away keeps the engine (and the meeting) alive.
    override fun onTaskRemoved(rootIntent: Intent?) {}
}

/** Mute / Speaker / Leave on the meeting notification. */
class MeetingActionReceiver : BroadcastReceiver() {
    companion object {
        const val MUTE = "com.appicator.itp_voice.MEETING_MUTE"
        const val SPEAKER = "com.appicator.itp_voice.MEETING_SPEAKER"
        const val LEAVE = "com.appicator.itp_voice.MEETING_LEAVE"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val a = when (intent.action) {
            MUTE -> "mute"
            SPEAKER -> "speaker"
            LEAVE -> "leave"
            else -> return
        }
        AppWake.meetingAction(context, a)
    }
}
