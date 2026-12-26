package com.remoteeverything.app.web

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.remoteeverything.app.R

class WebDownloadNotice(private val context: Context) {
    private val manager = NotificationManagerCompat.from(context)

    fun notify(name: String, uri: Uri, mime: String) {
        ensureChannel()
        val request = name.hashCode()
        val open = PendingIntent.getActivity(context, request, openIntent(uri, mime), PendingIntentFlags)
        val notification = NotificationCompat.Builder(context, ChannelId)
            .setSmallIcon(R.drawable.ic_notification_download)
            .setContentTitle(name)
            .setContentText(context.getString(R.string.web_download_saved, displayedPath(name)))
            .setContentIntent(open)
            .addAction(0, context.getString(R.string.web_download_open), open)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        manager.notify(request, notification)
    }

    private fun displayedPath(name: String): String =
        "${context.getString(R.string.web_downloads)}/$name"

    private fun openIntent(uri: Uri, mime: String): Intent =
        Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    private fun ensureChannel() {
        val channel = NotificationChannel(
            ChannelId,
            context.getString(R.string.web_downloads),
            NotificationManager.IMPORTANCE_DEFAULT,
        )
        manager.createNotificationChannel(channel)
    }

    private companion object {
        const val ChannelId = "downloads"
        const val PendingIntentFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
    }
}
