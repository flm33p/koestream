package com.koestream

import android.Manifest
import android.app.Activity
import android.app.DownloadManager
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.WindowManager
import com.koestream.media.NativeMediaEngine
import com.koestream.server.StreamingForegroundService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val channelName = "com.koestream.server/native"
    private val mediaEventChannelName = "com.koestream.server/media_stream"
    private var mediaEngine: NativeMediaEngine? = null
    private var pendingPickFilesResult: MethodChannel.Result? = null
    private var pendingPickDirResult: MethodChannel.Result? = null
    private val pendingSharedPaths = mutableListOf<String>()
    private var pendingSharedText: String? = null

    companion object {
        private const val REQ_PERMISSIONS = 1001
        private const val REQ_PICK_FILES = 2001
        private const val REQ_PICK_DIRECTORY = 2002
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        extractSharedIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractSharedIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val engine = NativeMediaEngine(applicationContext, flutterEngine.renderer)
        mediaEngine = engine

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, mediaEventChannelName)
            .setStreamHandler(engine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestPermissions" -> {
                        askMediaPermissions()
                        result.success(true)
                    }
                    "startForegroundStreamService" -> {
                        askMediaPermissions()
                        val intent = Intent(this, StreamingForegroundService::class.java)
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                        } catch (_: Exception) {}
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(true)
                    }
                    "stopForegroundStreamService" -> {
                        engine.stopStreamCapture()
                        val intent = Intent(this, StreamingForegroundService::class.java)
                        try {
                            stopService(intent)
                        } catch (_: Exception) {}
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(true)
                    }
                    "startNativeCapture" -> {
                        askMediaPermissions()
                        @Suppress("UNCHECKED_CAST")
                        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        engine.startStreamCapture(args)
                        result.success(true)
                    }
                    "stopNativeCapture" -> {
                        engine.stopStreamCapture()
                        result.success(true)
                    }
                    "requestKeyFrame" -> {
                        engine.requestKeyFrame()
                        result.success(true)
                    }
                    "getSupportedCodecs" -> {
                        val codecs = engine.getSupportedVideoCodecs()
                        result.success(codecs)
                    }
                    "setDynamicBitrate" -> {
                        val bitrate = (call.argument<Number>("videoBitrateBps"))?.toInt() ?: 5_000_000
                        engine.setDynamicBitrate(bitrate)
                        result.success(true)
                    }
                    "startQrScanner" -> {
                        askMediaPermissions()
                        val textureId = engine.startQrScanner()
                        result.success(textureId)
                    }
                    "stopQrScanner" -> {
                        engine.stopQrScanner()
                        result.success(true)
                    }
                    "toggleScannerTorch" -> {
                        val torchOn = engine.toggleScannerTorch()
                        result.success(torchOn)
                    }
                    "switchScannerCamera" -> {
                        val facing = engine.switchScannerCamera()
                        result.success(facing)
                    }
                    "setOledDimmer" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        val params = window.attributes
                        params.screenBrightness = if (enabled) 0.01f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                        window.attributes = params
                        result.success(true)
                    }
                    "pickFiles" -> {
                        pendingPickFilesResult = result
                        try {
                            val pickIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                            }
                            startActivityForResult(pickIntent, REQ_PICK_FILES)
                        } catch (_: Exception) {
                            pendingPickFilesResult = null
                            result.success(emptyList<String>())
                        }
                    }
                    "pickDirectory" -> {
                        pendingPickDirResult = result
                        try {
                            val treeIntent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                            startActivityForResult(treeIntent, REQ_PICK_DIRECTORY)
                        } catch (_: Exception) {
                            pendingPickDirResult = null
                            result.success(null)
                        }
                    }
                    "scanFileInMediaStore" -> {
                        val path = call.argument<String>("path")
                        if (!path.isNullOrBlank()) {
                            try {
                                MediaScannerConnection.scanFile(
                                    applicationContext,
                                    arrayOf(path),
                                    null,
                                    null
                                )
                            } catch (_: Exception) {}
                        }
                        result.success(true)
                    }
                    "openDownloadsFolder" -> {
                        try {
                            val dlIntent = Intent(DownloadManager.ACTION_VIEW_DOWNLOADS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(dlIntent)
                        } catch (_: Exception) {}
                        result.success(true)
                    }
                    "consumeSharedItems" -> {
                        val map = mapOf(
                            "files" to pendingSharedPaths.toList(),
                            "text" to (pendingSharedText ?: "")
                        )
                        pendingSharedPaths.clear()
                        pendingSharedText = null
                        result.success(map)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_FILES) {
            val cb = pendingPickFilesResult
            pendingPickFilesResult = null
            if (cb == null) return
            if (resultCode != Activity.RESULT_OK || data == null) {
                cb.success(emptyList<String>())
                return
            }
            val resolvedPaths = mutableListOf<String>()
            val clipData = data.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    val uri = clipData.getItemAt(i).uri
                    copyUriToTempFile(uri)?.let { resolvedPaths.add(it) }
                }
            } else {
                data.data?.let { uri ->
                    copyUriToTempFile(uri)?.let { resolvedPaths.add(it) }
                }
            }
            cb.success(resolvedPaths)
        } else if (requestCode == REQ_PICK_DIRECTORY) {
            val cb = pendingPickDirResult
            pendingPickDirResult = null
            if (cb == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb.success(null)
                return
            }
            val treeUri = data.data!!
            val materializedPath = materializeDocumentTree(treeUri)
            cb.success(materializedPath)
        }
    }

    private fun extractSharedIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action == Intent.ACTION_SEND) {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT)
            if (!text.isNullOrBlank()) {
                pendingSharedText = text
            }
            @Suppress("DEPRECATION")
            val streamUri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (streamUri != null) {
                copyUriToTempFile(streamUri)?.let { pendingSharedPaths.add(it) }
            }
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            val uris = intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            uris?.forEach { uri ->
                copyUriToTempFile(uri)?.let { pendingSharedPaths.add(it) }
            }
        }
    }

    private fun copyUriToTempFile(uri: Uri): String? {
        return try {
            val fileName = queryDisplayName(uri) ?: "shared_${System.currentTimeMillis()}"
            val shareCacheDir = File(cacheDir, "koe_outgoing_share").apply { mkdirs() }
            val destFile = File(shareCacheDir, fileName)
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output)
                }
            }
            destFile.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun materializeDocumentTree(treeUri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            val folderName = docId.substringAfterLast(':').substringAfterLast('/').ifBlank { "SharedFolder" }
            val rootCache = File(File(cacheDir, "koe_outgoing_tree"), folderName).apply {
                deleteRecursively()
                mkdirs()
            }
            copyDocumentTreeChildren(treeUri, docId, rootCache)
            rootCache.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun copyDocumentTreeChildren(treeUri: Uri, parentDocId: String, targetDir: File) {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val childDocId = cursor.getString(0) ?: continue
                val displayName = cursor.getString(1) ?: "item"
                val mimeType = cursor.getString(2) ?: ""
                if (mimeType == DocumentsContract.Document.MIME_TYPE_DIR) {
                    val subDir = File(targetDir, displayName).apply { mkdirs() }
                    copyDocumentTreeChildren(treeUri, childDocId, subDir)
                } else {
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childDocId)
                    val destFile = File(targetDir, displayName)
                    contentResolver.openInputStream(docUri)?.use { input ->
                        FileOutputStream(destFile).use { output ->
                            input.copyTo(output)
                        }
                    }
                }
            }
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        var cursor: Cursor? = null
        return try {
            cursor = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            if (cursor != null && cursor.moveToFirst()) {
                cursor.getString(0)
            } else {
                uri.lastPathSegment?.substringAfterLast('/')
            }
        } catch (_: Exception) {
            uri.lastPathSegment?.substringAfterLast('/')
        } finally {
            cursor?.close()
        }
    }

    override fun onDestroy() {
        mediaEngine?.release()
        mediaEngine = null
        super.onDestroy()
    }

    private fun askMediaPermissions() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val permissions = mutableListOf<String>()
            if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                permissions.add(Manifest.permission.CAMERA)
            }
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                permissions.add(Manifest.permission.RECORD_AUDIO)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                    permissions.add(Manifest.permission.POST_NOTIFICATIONS)
                }
            }
            if (permissions.isNotEmpty()) {
                requestPermissions(permissions.toTypedArray(), REQ_PERMISSIONS)
            }
        }
    }
}
