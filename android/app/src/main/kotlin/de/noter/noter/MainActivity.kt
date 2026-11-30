package de.noter.noter

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException

class MainActivity : FlutterActivity() {
    private var media: MediaBridge? = null
    private var fileChannel: MethodChannel? = null
    private var sharedText: String? = null
    private var shareReceiverReady = false
    private var shareRequest = 0
    private var readingSharedFile = false
    private var exportReply: MethodChannel.Result? = null
    private var exportFile: File? = null
    private var pickingExportLocation = false

    @Suppress("DEPRECATION")
    private fun sharedFile(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)

    private fun receiveShare(intent: Intent?) {
        if (intent?.action != Intent.ACTION_SEND) return
        val mime = intent.type ?: return
        if (!mime.startsWith("text/") && mime != "application/markdown") return
        val request = ++shareRequest
        readingSharedFile = false
        val uri = runCatching { sharedFile(intent) }.getOrNull()?.takeIf { it.scheme == "content" }
        if (uri == null) {
            val text = runCatching { intent.getCharSequenceExtra(Intent.EXTRA_TEXT) }.getOrNull()
            text?.toString()?.take(SHARED_TEXT_LIMIT)?.let(::deliverShare)
            return
        }
        readingSharedFile = true
        Thread {
            val text = runCatching {
                val bytes = ByteArrayOutputStream()
                val input = contentResolver.openInputStream(uri) ?: throw IOException("Could not open the shared file.")
                input.use {
                    val buffer = ByteArray(16 * 1024)
                    while (true) {
                        val length = it.read(buffer)
                        if (length < 0) break
                        if (length > SHARED_TEXT_LIMIT - bytes.size()) {
                            throw IOException("The shared text file exceeds 1 MB.")
                        }
                        bytes.write(buffer, 0, length)
                    }
                }
                bytes.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF")
            }
            runOnUiThread {
                if (isDestroyed || request != shareRequest) return@runOnUiThread
                readingSharedFile = false
                text.onSuccess(::deliverShare).onFailure {
                    Toast.makeText(this, it.message ?: "Could not read the shared text file.", Toast.LENGTH_LONG).show()
                }
            }
        }.start()
    }

    private fun deliverShare(text: String) {
        val channel = fileChannel
        if (shareReceiverReady && channel != null) {
            sharedText = null
            channel.invokeMethod("sharedText", text)
        } else {
            sharedText = text
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        if (savedInstanceState == null || savedInstanceState.getBoolean("unreadShare")) {
            receiveShare(intent)
        }
        savedInstanceState?.getString("pendingExport")?.let { name ->
            exportFile = stagedExport(name)
            pickingExportLocation = exportFile != null
        }
        val activeExport = exportFile
        Thread {
            val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            stagingDirectory.listFiles()?.forEach { file ->
                if (file != activeExport && exportName.matches(file.name) && file.lastModified() < cutoff) {
                    file.delete()
                }
            }
            filesDir.listFiles()?.forEach { file ->
                if (legacyExportName.matches(file.name) && file.lastModified() < cutoff) file.delete()
            }
        }.start()
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean("unreadShare", sharedText != null || readingSharedFile)
        if (pickingExportLocation) outState.putString("pendingExport", exportFile?.name)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receiveShare(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        media = MediaBridge(this, messenger)
        val channel = MethodChannel(messenger, "de.noter/files")
        fileChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getSharedText" -> {
                    shareReceiverReady = true
                    val text = sharedText
                    sharedText = null
                    result.success(text)
                }
                "save" -> {
                    val file = call.argument<String>("source")?.let(::stagedExport)
                    when {
                        exportFile != null -> result.error("BUSY", "An export is already in progress.", null)
                        file == null -> result.error("DATA", "No staged export data.", null)
                        else -> selectExportLocation(
                            result, file,
                            call.argument<String>("mime") ?: "application/octet-stream",
                            call.argument<String>("name") ?: "Note.pdf",
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private val stagingDirectory get() = File(cacheDir, "saf-exports")

    private fun stagedExport(name: String): File? {
        if (!exportName.matches(name)) return null
        return runCatching {
            val directory = stagingDirectory.canonicalFile
            val file = File(directory, name)
            file.takeIf { it.isFile && it.canonicalFile == it }
        }.getOrNull()
    }

    private fun selectExportLocation(
        reply: MethodChannel.Result,
        file: File,
        mime: String,
        name: String,
    ) {
        exportFile = file
        exportReply = reply
        try {
            val picker = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, name)
            }
            pickingExportLocation = true
            startActivityForResult(picker, EXPORT_REQUEST)
        } catch (error: Exception) {
            pickingExportLocation = false
            exportFile = null
            exportReply = null
            file.delete()
            reply.error("SAVE", error.message, null)
        }
    }

    @Deprecated("Activity result bridge for Flutter")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (media?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode != EXPORT_REQUEST) return
        val file = exportFile
        val reply = exportReply
        val channel = fileChannel
        pickingExportLocation = false
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            exportFile = null
            exportReply = null
            file?.delete()
            reply?.success(false)
            return
        }
        val context = applicationContext
        Thread {
            val failure = runCatching {
                // Open the staged file first so a missing payload cannot truncate the destination.
                (file ?: throw IOException("The export data is no longer available."))
                    .inputStream().use { input ->
                        val stream = context.contentResolver.openOutputStream(uri, "wt")
                            ?: throw IOException("Could not open the file.")
                        stream.use { input.copyTo(it) }
                    }
            }.exceptionOrNull()
            file?.delete()
            runOnUiThread {
                if (exportFile == file) {
                    exportFile = null
                    exportReply = null
                }
                if (isDestroyed || isFinishing || fileChannel !== channel) return@runOnUiThread
                if (reply != null) {
                    if (failure == null) reply.success(true)
                    else reply.error("SAVE", failure.message, null)
                } else {
                    val message = if (failure == null) "File saved."
                        else "Could not save the file: ${failure.message}"
                    Toast.makeText(context, message, Toast.LENGTH_LONG).show()
                }
            }
        }.start()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        media?.onPermissionsResult(requestCode, grantResults)
    }

    override fun onStop() {
        media?.onStop()
        super.onStop()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        media?.dispose()
        media = null
        fileChannel?.setMethodCallHandler(null)
        fileChannel = null
        shareReceiverReady = false
        exportReply = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        if (pickingExportLocation && isFinishing) exportFile?.delete()
        super.onDestroy()
    }

    private companion object {
        const val EXPORT_REQUEST = 701
        const val SHARED_TEXT_LIMIT = 1024 * 1024
        val legacyExportName = Regex("saf-export-[a-f0-9-]{36}")
        val exportName = Regex("""export-[a-z0-9]+-[a-z0-9]+\.tmp""")
    }
}
