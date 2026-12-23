package bshv.mangaloader.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val CHANNEL = "bshv.mangaloader.app/installer"

    private var filesChannel: MethodChannel? = null
    private var filesDartReady = false
    private val pendingFiles = mutableListOf<String>()
    private var widgetChannel: MethodChannel? = null
    private var widgetDartReady = false
    private var pendingWidgetOpen = false
    private val fileExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var suppressDeepLinkHandling = false
    private var handledFileIntentKey: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // A recreated activity restores the original launch intent. Remember which
        // archive intent was already imported so it is not imported twice, while a
        // fresh intent delivered before the process died is still handled.
        handledFileIntentKey = savedInstanceState?.getString(STATE_HANDLED_FILE_INTENT)
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putString(STATE_HANDLED_FILE_INTENT, handledFileIntentKey)
        super.onSaveInstanceState(outState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "installApk") {
                val filePath = call.argument<String>("filePath")
                if (filePath != null) {
                    try {
                        val file = File(filePath)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                            return@setMethodCallHandler
                        }
                        val intent = Intent(Intent.ACTION_VIEW)
                        val uri: Uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                            FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", file)
                        } else {
                            Uri.fromFile(file)
                        }
                        intent.setDataAndType(uri, "application/vnd.android.package-archive")
                        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.localizedMessage, null)
                    }
                } else {
                    result.error("INVALID_PATH", "File path is null", null)
                }
            } else {
                result.notImplemented()
            }
        }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILES_CHANNEL)
        filesChannel = channel
        channel.setMethodCallHandler { call, result ->
            if (call.method == "consumePendingOpenFiles") {
                filesDartReady = true
                val paths = pendingFiles.toList()
                pendingFiles.clear()
                result.success(paths)
            } else {
                result.notImplemented()
            }
        }

        val widgetChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WIDGET_CHANNEL)
        this.widgetChannel = widgetChannel
        widgetChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumePendingOpen" -> {
                    widgetDartReady = true
                    val target = if (pendingWidgetOpen) {
                        pendingWidgetOpen = false
                        ContinueReadingWidgetStore.target(this)
                    } else {
                        null
                    }
                    result.success(target)
                }
                "updateContinueWidget" -> {
                    val args = call.arguments as? Map<*, *>
                    ContinueReadingWidgetStore.save(this, args)
                    ContinueReadingWidgetProvider.updateAll(this)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        if (isArchiveFileIntent(intent)) {
            val key = fileIntentKey(intent)
            if (key != handledFileIntentKey) {
                handleFileIntent(intent)
            }
        }
        // Widget taps are idempotent and must still be handled after recreation.
        handleWidgetIntent(intent)
    }

    override fun getInitialRoute(): String? {
        val startupIntent = intent
        if (startupIntent != null && isArchiveFileIntent(startupIntent)) return "/"
        return super.getInitialRoute()
    }

    override fun onNewIntent(intent: Intent) {
        if (isArchiveFileIntent(intent)) {
            suppressDeepLinkHandling = true
            super.onNewIntent(intent)
            suppressDeepLinkHandling = false
            handleFileIntent(intent)
            return
        }
        super.onNewIntent(intent)
        handleWidgetIntent(intent)
    }

    override fun shouldHandleDeeplinking(): Boolean {
        if (suppressDeepLinkHandling) return false
        return super.shouldHandleDeeplinking()
    }

    override fun onDestroy() {
        fileExecutor.shutdown()
        super.onDestroy()
    }

    private fun isArchiveFileIntent(intent: Intent): Boolean {
        if (intent.action == Intent.ACTION_VIEW) {
            val data = intent.data ?: return false
            return data.scheme == "content" || data.scheme == "file"
        }
        if (intent.action == Intent.ACTION_SEND) {
            return intent.hasExtra(Intent.EXTRA_STREAM) || (intent.clipData?.itemCount ?: 0) > 0
        }
        return false
    }

    private fun fileIntentKey(intent: Intent): String {
        val source = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.toString() ?: ""
            Intent.ACTION_SEND -> extractStreamUri(intent)?.toString() ?: ""
            else -> ""
        }
        return "${intent.action}|${intent.type ?: ""}|$source"
    }

    private fun handleWidgetIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN_CONTINUE_READING) return
        if (widgetDartReady) {
            widgetChannel?.invokeMethod("openContinueReading", ContinueReadingWidgetStore.target(this))
        } else {
            pendingWidgetOpen = true
        }
    }

    private fun handleFileIntent(intent: Intent?) {
        if (intent == null) return
        val uri: Uri?
        val mimeType: String?
        when (intent.action) {
            Intent.ACTION_VIEW -> {
                uri = intent.data
                mimeType = intent.type ?: uri?.let { safeResolveMime(it) }
            }
            Intent.ACTION_SEND -> {
                uri = extractStreamUri(intent)
                mimeType = intent.type
            }
            else -> return
        }
        if (uri == null) return
        handledFileIntentKey = fileIntentKey(intent)

        fileExecutor.execute {
            val imported = try {
                copyArchiveToStorage(uri, mimeType)
            } catch (error: Exception) {
                Log.w(TAG, "Unable to import shared archive: ${error.message}")
                null
            }
            if (imported != null) {
                mainHandler.post {
                    if (filesDartReady) {
                        filesChannel?.invokeMethod("openFile", imported)
                    } else {
                        pendingFiles.add(imported)
                    }
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun extractStreamUri(intent: Intent): Uri? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)?.let { return it }
        } else {
            val legacy: Uri? = intent.getParcelableExtra(Intent.EXTRA_STREAM)
            if (legacy != null) return legacy
        }
        val clip = intent.clipData
        if (clip != null && clip.itemCount > 0) {
            return clip.getItemAt(0).uri
        }
        return null
    }

    private fun copyArchiveToStorage(uri: Uri, mimeType: String?): String? {
        val resolvedMime = (mimeType ?: safeResolveMime(uri))?.lowercase()
        val displayName = queryDisplayName(uri)
            ?: uri.lastPathSegment?.substringAfterLast('/')
            ?: "imported.cbz"
        val lowerName = displayName.lowercase()
        val hasArchiveExtension = lowerName.endsWith(".cbz") || lowerName.endsWith(".zip")
        val strictArchiveMime = resolvedMime != null && resolvedMime in STRICT_ARCHIVE_MIME_TYPES
        if (!hasArchiveExtension && !strictArchiveMime) {
            Log.w(TAG, "Ignoring unsupported shared file: $displayName ($resolvedMime)")
            return null
        }

        val dir = File(filesDir, IMPORTED_DIR_NAME)
        if (!dir.exists() && !dir.mkdirs()) return null
        val fileName = sanitizeFileName(
            displayName,
            appendExtension = !hasArchiveExtension && strictArchiveMime,
        )
        val target = uniqueFile(dir, fileName)
        val input = contentResolver.openInputStream(uri) ?: return null
        input.use { source ->
            FileOutputStream(target).use { output ->
                source.copyTo(output)
            }
        }
        return target.absolutePath
    }

    private fun safeResolveMime(uri: Uri): String? {
        return try {
            contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (column >= 0) cursor.getString(column) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun sanitizeFileName(name: String, appendExtension: Boolean): String {
        val cleaned = name.replace(Regex("[\\\\/:*?\"<>|\\u0000]"), "_").trim().trimStart('.')
        var result = if (cleaned.isEmpty()) "imported" else cleaned
        if (result.length > 100) {
            val dot = result.lastIndexOf('.')
            val extension = if (dot > 0 && dot >= result.length - 8) result.substring(dot) else ""
            result = result.take(100 - extension.length) + extension
        }
        val lower = result.lowercase()
        if (appendExtension && !lower.endsWith(".cbz") && !lower.endsWith(".zip")) {
            result = "$result.cbz"
        }
        return result
    }

    private fun uniqueFile(dir: File, fileName: String): File {
        val existing = File(dir, fileName)
        if (!existing.exists()) return existing
        val dot = fileName.lastIndexOf('.')
        val stem = if (dot > 0) fileName.substring(0, dot) else fileName
        val extension = if (dot > 0) fileName.substring(dot) else ""
        for (index in 1..999) {
            val candidate = File(dir, "$stem-$index$extension")
            if (!candidate.exists()) return candidate
        }
        return File(dir, "$stem-${System.currentTimeMillis()}$extension")
    }

    companion object {
        const val ACTION_OPEN_CONTINUE_READING = "bshv.mangaloader.app.action.OPEN_CONTINUE_READING"

        private const val TAG = "MainActivity"
        private const val STATE_HANDLED_FILE_INTENT = "handled_file_intent"
        private const val FILES_CHANNEL = "bshv.mangaloader.app/files"
        private const val WIDGET_CHANNEL = "bshv.mangaloader.app/continue_widget"
        private const val IMPORTED_DIR_NAME = "imported_cbz"
        private val STRICT_ARCHIVE_MIME_TYPES = setOf(
            "application/zip",
            "application/x-cbz",
            "application/vnd.comicbook+zip",
        )
    }
}
