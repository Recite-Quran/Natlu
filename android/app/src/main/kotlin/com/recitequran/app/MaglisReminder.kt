package com.recitequran.app

import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * Says that a meeting is still open while the app is minimized. An ordinary
 * notification: it keeps nothing running, so Google Play asks for no foreground
 * service declaration (MaglisCallService would need one).
 *
 * Android removes the notification of a foreground service that ends, but not this
 * one, and does not always tell an app that it is being closed. So an alarm looks
 * every minute or so whether the app is still there.
 */
class MaglisReminder : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            LEAVE -> {
                hide(context)
                onLeave?.invoke()
            }
            // Without the app there is no meeting; without the reminder, nothing to watch.
            CHECK -> if (onLeave != null && isShown(context)) checkLater(context) else hide(context)
        }
    }

    companion object {
        private const val CHANNEL_ID = "maglis_reminder"
        private const val NOTIFICATION_ID = 2002
        private const val LEAVE = "com.recitequran.app.MAGLIS_LEAVE"
        private const val CHECK = "com.recitequran.app.MAGLIS_CHECK"
        private const val CHECK_MS = 60 * 1000L

        /** Should even the alarm fail, Android itself removes the reminder. */
        private const val LONGEST_MS = 60 * 60 * 1000L

        /** Leaves the meeting. Only set while the app is running. */
        var onLeave: (() -> Unit)? = null

        // Without the permission Android just does not show it.
        @SuppressLint("MissingPermission")
        fun show(context: Context, channel: String, title: String, text: String, leave: String) {
            // The same intent as the app's icon, which brings the open app back
            // instead of starting it a second time.
            val open = context.packageManager
                .getLaunchIntentForPackage(context.packageName)?.setPackage(null) ?: return
            val manager = NotificationManagerCompat.from(context)
            manager.createNotificationChannel(
                NotificationChannelCompat.Builder(CHANNEL_ID, NotificationManagerCompat.IMPORTANCE_LOW)
                    .setName(channel).setShowBadge(false).build()
            )
            // Not "ongoing": the user may swipe it away.
            manager.notify(
                NOTIFICATION_ID,
                NotificationCompat.Builder(context, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_notification)
                    .setColor(0xFF047857.toInt())
                    .setContentTitle(title)
                    .setContentText(text)
                    .setContentIntent(PendingIntent.getActivity(context, 0, open, FLAGS))
                    .setAutoCancel(true)
                    .addAction(0, leave, broadcast(context, LEAVE))
                    .setCategory(NotificationCompat.CATEGORY_STATUS)
                    .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                    .setShowWhen(false)
                    .setTimeoutAfter(LONGEST_MS)
                    .build()
            )
            checkLater(context)
        }

        fun hide(context: Context) {
            NotificationManagerCompat.from(context).cancel(NOTIFICATION_ID)
            alarms(context).cancel(broadcast(context, CHECK))
        }

        private const val FLAGS =
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT

        private fun isShown(context: Context) =
            context.getSystemService(NotificationManager::class.java)
                .activeNotifications.any { it.id == NOTIFICATION_ID }

        /** Inexact and without waking the phone, so it needs no permission. */
        private fun checkLater(context: Context) = alarms(context).set(
            AlarmManager.ELAPSED_REALTIME,
            SystemClock.elapsedRealtime() + CHECK_MS,
            broadcast(context, CHECK)
        )

        private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)

        private fun broadcast(context: Context, action: String) = PendingIntent.getBroadcast(
            context, 0, Intent(context, MaglisReminder::class.java).setAction(action), FLAGS
        )
    }
}
