package com.remoteeverything.app.web

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.webkit.GeolocationPermissions
import android.webkit.PermissionRequest
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts

internal class WebPermissions(
    private val activity: ComponentActivity,
    private val allowedOrigin: (String) -> Boolean,
) {
    private val mediaPermissions = mapOf(
        PermissionRequest.RESOURCE_VIDEO_CAPTURE to Manifest.permission.CAMERA,
        PermissionRequest.RESOURCE_AUDIO_CAPTURE to Manifest.permission.RECORD_AUDIO,
    )
    private val locationPermissions = arrayOf(
        Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION,
    )
    private var media: PermissionRequest? = null
    private var location: Pair<String, GeolocationPermissions.Callback>? = null

    private val mediaPrompt = activity.registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        val request = media ?: return@registerForActivityResult
        media = null
        val resources = request.resources.filter(mediaPermissions::containsKey)
        if (allowedOrigin(request.origin.toString()) && resources.all { granted(mediaPermissions.getValue(it)) }) {
            request.grant(resources.toTypedArray())
        } else request.deny()
    }

    private val locationPrompt = activity.registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
        val (origin, reply) = location ?: return@registerForActivityResult
        location = null
        reply.invoke(origin, grants.values.any { it } && allowedOrigin(origin), false)
    }

    private val notificationPrompt = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {}

    private fun granted(permission: String) =
        activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun requestMedia(request: PermissionRequest) {
        val resources = request.resources.filter(mediaPermissions::containsKey)
        if (media != null || resources.isEmpty() || !allowedOrigin(request.origin.toString())) {
            request.deny()
            return
        }
        val missing = resources.map(mediaPermissions::getValue).filterNot(::granted)
        if (missing.isEmpty()) request.grant(resources.toTypedArray())
        else {
            media = request
            mediaPrompt.launch(missing.toTypedArray())
        }
    }

    fun cancelMedia(request: PermissionRequest) {
        if (media === request) media = null
    }

    fun requestLocation(origin: String, reply: GeolocationPermissions.Callback) {
        when {
            location != null || !allowedOrigin(origin) -> reply.invoke(origin, false, false)
            locationPermissions.any(::granted) -> reply.invoke(origin, true, false)
            else -> {
                location = origin to reply
                locationPrompt.launch(locationPermissions)
            }
        }
    }

    fun requestDownloadNotifications() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !granted(Manifest.permission.POST_NOTIFICATIONS)) {
            notificationPrompt.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    fun cancel() {
        media?.deny()
        media = null
        location?.let { (origin, reply) -> reply.invoke(origin, false, false) }
        location = null
    }
}
