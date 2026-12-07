package com.lxi.kanade

import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    private var bubble: RecognizeBubble? = null
    private var pendingCapture: MethodChannel.Result? = null
    private var captureTitle = ""
    private var downloads: MethodChannel? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingImportFiles: MethodChannel.Result? = null
    private var pendingImportFolder: MethodChannel.Result? = null
    /** 从下载通知冷启动，等 Dart 起来后来取。 */
    private var openDownloads = false

    override fun onCreate(savedInstanceState: Bundle?) {
        openDownloads = savedInstanceState == null && intent?.action == DownloadService.ACTION_OPEN
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == DownloadService.ACTION_OPEN) downloads?.invokeMethod("open", null)
    }

    override fun onStart() {
        super.onStart()
        FloatingLyrics.uiVisible(this, true)
    }

    override fun onStop() {
        FloatingLyrics.uiVisible(this, false)
        super.onStop()
    }

    override fun onDestroy() {
        bubble?.hide()
        stopService(Intent(this, RecognizeService::class.java))
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_FOLDER) {
            val tree = data?.data.takeIf { resultCode == RESULT_OK }
            if (tree != null) {
                contentResolver.takePersistableUriPermission(
                    tree,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
                MediaStoreBridge.setTree(tree)
            }
            pendingFolder?.success(tree != null)
            pendingFolder = null
            return
        }
        if (requestCode == REQUEST_IMPORT_FILES) {
            val out = pendingImportFiles
            pendingImportFiles = null
            if (resultCode != RESULT_OK || data == null) {
                out?.success(null)
                return
            }
            val uris = mutableListOf<Uri>()
            data.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i)?.uri?.let(uris::add)
                }
            } ?: data.data?.let(uris::add)
            Thread {
                val entries = collectPickedUris(uris)
                runOnUiThread { out?.success(entries) }
            }.start()
            return
        }
        if (requestCode == REQUEST_IMPORT_FOLDER) {
            val out = pendingImportFolder
            pendingImportFolder = null
            val tree = data?.data.takeIf { resultCode == RESULT_OK }
            if (tree == null) {
                out?.success(null)
                return
            }
            try {
                contentResolver.takePersistableUriPermission(
                    tree,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            } catch (_: Exception) {}
            Thread {
                val entries = collectTreeEntries(tree)
                runOnUiThread { out?.success(entries) }
            }.start()
            return
        }
        if (requestCode != REQUEST_CAPTURE) return
        val result = pendingCapture ?: return
        pendingCapture = null
        if (resultCode != RESULT_OK || data == null) {
            result.success(false)
            return
        }
        RecognizeService.onProjection = { ok -> result.success(ok) }
        try {
            startForegroundService(
                Intent(this, RecognizeService::class.java)
                    .putExtra(RecognizeService.EXTRA_TITLE, captureTitle)
                    .putExtra(RecognizeService.EXTRA_RESULT_CODE, resultCode)
                    .putExtra(RecognizeService.EXTRA_PROJECTION, data),
            )
        } catch (_: Exception) {
            RecognizeService.onProjection = null
            result.success(false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val recognize = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kanade/recognize")
        val bubble = RecognizeBubble(applicationContext) { action ->
            if (action == "open") {
                // 有悬浮窗权限，系统允许从后台把自己切回前台
                startActivity(
                    Intent(this, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                )
            } else {
                recognize.invokeMethod("action", action)
            }
        }
        this.bubble = bubble
        recognize.setMethodCallHandler { call, result ->
            when (call.method) {
                "canOverlay" -> result.success(Settings.canDrawOverlays(this))
                "openOverlaySettings" -> {
                    startActivity(
                        Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")),
                    )
                    result.success(null)
                }
                // 服务真进了前台才回 true；回 false 时 Dart 下次回到前台再试。
                // 起不来只是切走后录不了音，界面里照常识曲
                "startService" -> {
                    RecognizeService.onStarted = { ok -> result.success(ok) }
                    try {
                        startForegroundService(
                            Intent(this, RecognizeService::class.java)
                                .putExtra(RecognizeService.EXTRA_TITLE, call.argument<String>("title")),
                        )
                    } catch (_: Exception) {
                        RecognizeService.onStarted = null
                        result.success(false)
                    }
                }
                "canCaptureDevice" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
                // 已有录屏授权就直接复用；没有时弹系统授权框，同意后由服务拿授权
                "requestCapture" -> when {
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.Q -> result.success(false)
                    RecognizeService.projection != null -> result.success(true)
                    else -> {
                        pendingCapture?.success(false)
                        pendingCapture = result
                        captureTitle = call.argument<String>("title").orEmpty()
                        @Suppress("DEPRECATION")
                        startActivityForResult(
                            getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(),
                            REQUEST_CAPTURE,
                        )
                    }
                }
                "stopService" -> {
                    stopService(Intent(this, RecognizeService::class.java))
                    result.success(null)
                }
                "show" -> {
                    bubble.show()
                    result.success(null)
                }
                "hide" -> {
                    bubble.hide()
                    result.success(null)
                }
                "update" -> {
                    bubble.update(call.arguments<Map<String, Any?>>()!!)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val main = Handler(Looper.getMainLooper())
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "kanade/recognize/pcm").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val unavailable = { events.error("capture", "playback capture unavailable", null) }
                    val started = RecognizeService.startCapture(
                        onData = { pcm -> main.post { events.success(pcm) } },
                        onError = { main.post(unavailable) },
                    )
                    if (!started) unavailable()
                }

                override fun onCancel(arguments: Any?) {
                    RecognizeService.stopCapture()
                }
            },
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kanade/app_login").setMethodCallHandler { call, result ->
            when (call.method) {
                // 必须指定包名：QQ 音乐也注册了 wtloginmqq://，不指定可能被它接走
                "open" -> result.success(
                    try {
                        startActivity(
                            Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")))
                                .addCategory(Intent.CATEGORY_BROWSABLE)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                .setPackage(call.argument<String>("package")),
                        )
                        true
                    } catch (_: Exception) {
                        false
                    },
                )
                else -> result.notImplemented()
            }
        }
        downloads = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kanade/downloads").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "launched" -> {
                        result.success(openDownloads)
                        openDownloads = false
                    }
                    // 恢复下载：让用户授权下载文件夹，重装后的旧文件和 .lrc 才读得到
                    "pickFolder" -> {
                        pendingFolder?.success(false)
                        pendingFolder = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, MediaStoreBridge.initialFolder())
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQUEST_FOLDER)
                        } catch (_: Exception) {
                            pendingFolder = null
                            result.success(false)
                        }
                    }
                    "pickAudioFiles" -> {
                        pendingImportFiles?.success(null)
                        pendingImportFiles = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                            )
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQUEST_IMPORT_FILES)
                        } catch (_: Exception) {
                            pendingImportFiles = null
                            result.success(null)
                        }
                    }
                    "pickLocalFolder" -> {
                        pendingImportFolder?.success(null)
                        pendingImportFolder = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                            )
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQUEST_IMPORT_FOLDER)
                        } catch (_: Exception) {
                            pendingImportFolder = null
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kanade/update").setMethodCallHandler { call, result ->
            when (call.method) {
                // 没开「安装未知应用」权限时，系统安装器会自己引导去打开
                "install" -> result.success(
                    try {
                        val uri = FileProvider.getUriForFile(
                            this,
                            "$packageName.update",
                            File(call.argument<String>("path")!!),
                        )
                        startActivity(
                            Intent(Intent.ACTION_VIEW)
                                .setDataAndType(uri, "application/vnd.android.package-archive")
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        true
                    } catch (_: Exception) {
                        false
                    },
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun collectPickedUris(uris: List<Uri>): List<String> {
        val entries = mutableListOf<String>()
        val fallbackDir = File(filesDir, "local_music")
        for (uri in uris) {
            var name = uri.lastPathSegment?.substringAfterLast('/') ?: "track.mp3"
            var size = 0L
            try {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )?.use { c ->
                    if (c.moveToFirst()) {
                        c.getString(0)?.takeIf { it.isNotBlank() }?.let { name = it }
                        if (!c.isNull(1)) size = c.getLong(1)
                    }
                }
            } catch (_: Exception) {}
            val persisted = try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
                true
            } catch (_: Exception) {
                false
            }
            val location = if (persisted) {
                uri.toString()
            } else {
                // 部分第三方文件管理器不支持长期 URI 授权，拷入应用目录保证重启后仍能播放
                try {
                    fallbackDir.mkdirs()
                    val safeName = name.replace(Regex("[\\\\/:*?\"<>|]"), "_")
                    val dest = File(fallbackDir, safeName)
                    contentResolver.openInputStream(uri)?.use { input ->
                        dest.outputStream().use { output -> input.copyTo(output) }
                    } ?: continue
                    size = dest.length()
                    dest.absolutePath
                } catch (_: Exception) {
                    continue
                }
            }
            entries.add("$location\t$name\t$size\t")
        }
        return entries
    }

    private fun collectTreeEntries(tree: Uri): List<String> {
        val out = mutableListOf<String>()
        fun walk(docId: String, depth: Int) {
            if (depth > 4) return
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
            try {
                contentResolver.query(
                    children,
                    arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_SIZE,
                        DocumentsContract.Document.COLUMN_MIME_TYPE,
                    ),
                    null,
                    null,
                    null,
                )?.use { c ->
                    while (c.moveToNext()) {
                        val childId = c.getString(0) ?: continue
                        val name = c.getString(1) ?: continue
                        val mime = c.getString(3)
                        if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                            walk(childId, depth + 1)
                            continue
                        }
                        val doc = DocumentsContract.buildDocumentUriUsingTree(tree, childId)
                        val alias = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            try {
                                MediaStore.getMediaUri(this, doc)?.let { "media:${ContentUris.parseId(it)}" }
                            } catch (_: Exception) {
                                null
                            }
                        } else {
                            null
                        }
                        out.add("$doc\t$name\t${c.getLong(2)}\t${alias.orEmpty()}")
                    }
                }
            } catch (_: Exception) {}
        }
        walk(DocumentsContract.getTreeDocumentId(tree), 0)
        return out
    }

    companion object {
        private const val REQUEST_CAPTURE = 7301
        private const val REQUEST_FOLDER = 7302
        private const val REQUEST_IMPORT_FILES = 7303
        private const val REQUEST_IMPORT_FOLDER = 7304
    }
}
