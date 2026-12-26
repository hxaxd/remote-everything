package com.remoteeverything.app.web

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.MediaStore
import android.webkit.ValueCallback
import android.webkit.WebChromeClient.FileChooserParams
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import com.remoteeverything.app.R
import java.io.File

internal class WebFileChooser(private val activity: ComponentActivity) {
    private var callback: ValueCallback<Array<Uri>>? = null
    private var capture: Uri? = null

    private val launcher = activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        // A camera writing to EXTRA_OUTPUT may return no intent. Cancellation also returns no intent.
        val files = if (result.resultCode == Activity.RESULT_OK) {
            FileChooserParams.parseResult(result.resultCode, result.data) ?: capture?.let { arrayOf(it) }
        } else null
        finish(files)
    }

    fun show(params: FileChooserParams, reply: ValueCallback<Array<Uri>>): Boolean {
        cancel()
        val accepted = params.acceptTypes.filter(String::isNotBlank)
        val content = Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            if (accepted.isNotEmpty()) putExtra(Intent.EXTRA_MIME_TYPES, accepted.toTypedArray())
            if (params.mode == FileChooserParams.MODE_OPEN_MULTIPLE) putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        val chooser = Intent.createChooser(content, activity.getString(R.string.web_choose_file))
        if (accepted.isEmpty() || accepted.any { it == "*/*" || it.startsWith("image/") }) {
            val directory = File(activity.cacheDir, "uploads").apply { mkdirs() }
            val photo = File(directory, "capture-${System.currentTimeMillis()}.jpg")
            capture = FileProvider.getUriForFile(activity, "${activity.packageName}.webfiles", photo)
            val camera = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                .putExtra(MediaStore.EXTRA_OUTPUT, capture)
                .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            chooser.putExtra(Intent.EXTRA_INITIAL_INTENTS, arrayOf(camera))
        }
        return try {
            launcher.launch(chooser)
            callback = reply
            true
        } catch (_: ActivityNotFoundException) {
            capture = null
            false
        }
    }

    fun cancel() = finish(null)

    private fun finish(files: Array<Uri>?) {
        val reply = callback
        callback = null
        capture = null
        reply?.onReceiveValue(files)
    }
}
