package com.koestream

import android.Manifest
import android.app.Activity
import android.app.DownloadManager
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import com.koestream.media.NativeMediaBridge
import com.koestream.media.NativeMediaEngine
import com.koestream.security.AndroidKeystoreHelper
import com.koestream.server.StreamingForegroundService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.koestream.server/native"
    private val mediaEventChannelName = "com.koestream.server/media_stream"
    private var mediaEngine: NativeMediaEngine? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var pendingPickFilesResult: MethodChannel.Result? = null
    private var pendingPickDirResult: MethodChannel.Result? = null

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingForegroundResult: MethodChannel.Result? = null
    private var pendingCaptureArgs: Map<String, Any?>? = null
    private var pendingCaptureResult: MethodChannel.Result? = null
    private var pendingQrResult: MethodChannel.Result? = null

    private val sharedLock = Any()
    private val pendingSharedPaths = mutableListOf<String>()
    private var pendingSharedText: String? = null
    private var pendingPairUri: String? = null

    companion object {
        private const val REQ_PERMISSIONS = 1001
        private const val REQ_PICK_FILES = 2001
        private const val REQ_PICK_DIRECTORY = 2002
        private const val STALE_CACHE_MS = 60L * 60L * 1000L // 1 hour
        private const val FILE_COPY_BUFFER_SIZE = 256 * 1024 // 256 KB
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

        // Wire Android Keystore wrapping key + dynamic filesDir into Rust before init_node runs.
        try {
            val keystoreHelper = AndroidKeystoreHelper(applicationContext)
            val wrappingKeyHex = keystoreHelper.getOrCreateWrappingKeyHex()
            NativeMediaBridge.configureStorage(
                applicationContext.filesDir.absolutePath,
                wrappingKeyHex
            )
        } catch (_: Exception) {}

        // Clean stale outgoing share cache files asynchronously.
        ioExecutor.execute { cleanupOutgoingCache(maxAgeMs = STALE_CACHE_MS) }

        val engine = NativeMediaEngine(applicationContext, flutterEngine.renderer)
        mediaEngine = engine

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, mediaEventChannelName)
            .setStreamHandler(engine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getAppFilesDir" -> {
                        result.success(applicationContext.filesDir.absolutePath)
                    }
                    "getAppCacheDir" -> {
                        result.success(applicationContext.cacheDir.absolutePath)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success("error")
                        } else {
                            val apkFile = File(path)
                            if (!apkFile.exists()) {
                                result.success("error")
                            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                                !packageManager.canRequestPackageInstalls()
                            ) {
                                try {
                                    val permIntent = Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                                    startActivity(permIntent)
                                } catch (_: Exception) {}
                                result.success("permission_required")
                            } else {
                                try {
                                    val apkUri = FileProvider.getUriForFile(
                                        this,
                                        "$packageName.fileprovider",
                                        apkFile
                                    )
                                    val installIntent = Intent(Intent.ACTION_VIEW).apply {
                                        setDataAndType(
                                            apkUri,
                                            "application/vnd.android.package-archive"
                                        )
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                    }
                                    startActivity(installIntent)
                                    result.success("launched")
                                } catch (_: Exception) {
                                    result.success("error")
                                }
                            }
                        }
                    }
                    "requestPermissions" -> {
                        val missing = missingMediaPermissions(needCamera = true, needAudio = true)
                        if (missing.isEmpty()) {
                            result.success(true)
                        } else {
                            pendingPermissionResult = result
                            requestPermissions(missing.toTypedArray(), REQ_PERMISSIONS)
                        }
                    }
                    "startForegroundStreamService" -> {
                        val missing = missingMediaPermissions(needCamera = true, needAudio = true)
                        if (missing.isEmpty()) {
                            startForegroundServiceNow()
                            result.success(true)
                        } else {
                            pendingForegroundResult = result
                            requestPermissions(missing.toTypedArray(), REQ_PERMISSIONS)
                        }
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
                        @Suppress("UNCHECKED_CAST")
                        val args = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                        val audioOnly = args["audioOnly"] as? Boolean ?: false
                        val micEnabled = args["micEnabled"] as? Boolean ?: true
                        val missing = missingMediaPermissions(
                            needCamera = !audioOnly,
                            needAudio = micEnabled || audioOnly
                        )
                        if (missing.isEmpty()) {
                            engine.startStreamCapture(args)
                            result.success(true)
                        } else {
                            pendingCaptureArgs = args
                            pendingCaptureResult = result
                            requestPermissions(missing.toTypedArray(), REQ_PERMISSIONS)
                        }
                    }
                    "stopNativeCapture" -> {
                        engine.stopStreamCapture()
                        result.success(true)
                    }
                    "requestKeyFrame" -> {
                        engine.requestKeyFrame()
                        result.success(true)
                    }
                    "getSupportedCodecs", "getSupportedVideoCodecs" -> {
                        val codecs = engine.getSupportedVideoCodecs()
                        result.success(codecs)
                    }
                    "setDynamicBitrate" -> {
                        val bitrate = (call.argument<Number>("videoBitrateBps"))?.toInt() ?: 5_000_000
                        engine.setDynamicBitrate(bitrate)
                        result.success(true)
                    }
                    "startQrScanner" -> {
                        val missing = missingMediaPermissions(needCamera = true, needAudio = false)
                        if (missing.isEmpty()) {
                            val textureId = engine.startQrScanner()
                            result.success(textureId)
                        } else {
                            pendingQrResult = result
                            requestPermissions(missing.toTypedArray(), REQ_PERMISSIONS)
                        }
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
                    "saveFileToDownloads" -> {
                        val path = call.argument<String>("path")
                        val fileName = call.argument<String>("fileName")
                        if (path.isNullOrBlank()) {
                            result.success(null)
                        } else {
                            ioExecutor.execute {
                                val savedLabel = exportFileToPublicDownloads(path, fileName)
                                runOnUiThread { result.success(savedLabel) }
                            }
                        }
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
                        val map = synchronized(sharedLock) {
                            val out = mapOf(
                                "files" to pendingSharedPaths.toList(),
                                "text" to (pendingSharedText ?: "")
                            )
                            pendingSharedPaths.clear()
                            pendingSharedText = null
                            out
                        }
                        result.success(map)
                    }
                    "consumePendingPairUri" -> {
                        val uri = synchronized(sharedLock) {
                            val out = pendingPairUri
                            pendingPairUri = null
                            out
                        }
                        result.success(uri)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startForegroundServiceNow() {
        val intent = Intent(this, StreamingForegroundService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (_: Exception) {}
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_PERMISSIONS) return

        val engine = mediaEngine
        val hasCam = hasCameraPermission()
        val hasMic = hasAudioPermission()

        pendingPermissionResult?.let { cb ->
            pendingPermissionResult = null
            cb.success(hasCam && hasMic)
        }

        pendingForegroundResult?.let { cb ->
            pendingForegroundResult = null
            if (hasCam || hasMic) {
                startForegroundServiceNow()
                cb.success(true)
            } else {
                cb.success(false)
            }
        }

        pendingCaptureResult?.let { cb ->
            val args = pendingCaptureArgs ?: emptyMap()
            pendingCaptureResult = null
            pendingCaptureArgs = null
            val audioOnly = args["audioOnly"] as? Boolean ?: false
            val micEnabled = args["micEnabled"] as? Boolean ?: true
            val canStart = (if (!audioOnly) hasCam else true) && (if (micEnabled || audioOnly) hasMic else true)
            if (canStart && engine != null) {
                engine.startStreamCapture(args)
                cb.success(true)
            } else {
                cb.success(false)
            }
        }

        pendingQrResult?.let { cb ->
            pendingQrResult = null
            if (hasCam && engine != null) {
                val textureId = engine.startQrScanner()
                cb.success(textureId)
            } else {
                cb.success(-1L)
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
            val uris = mutableListOf<Uri>()
            val clipData = data.clipData
            if (clipData != null) {
                for (i in 0 until clipData.itemCount) {
                    uris.add(clipData.getItemAt(i).uri)
                }
            } else {
                data.data?.let { uris.add(it) }
            }
            ioExecutor.execute {
                cleanupOutgoingCache(maxAgeMs = 0L)
                val resolvedPaths = mutableListOf<String>()
                for (uri in uris) {
                    copyUriToTempFile(uri)?.let { resolvedPaths.add(it) }
                }
                runOnUiThread { cb.success(resolvedPaths) }
            }
        } else if (requestCode == REQ_PICK_DIRECTORY) {
            val cb = pendingPickDirResult
            pendingPickDirResult = null
            if (cb == null) return
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                cb.success(null)
                return
            }
            val treeUri = data.data!!
            ioExecutor.execute {
                cleanupOutgoingCache(maxAgeMs = 0L)
                val materializedPath = materializeDocumentTree(treeUri)
                runOnUiThread { cb.success(materializedPath) }
            }
        }
    }

    private fun extractSharedIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action ?: return
        if (action == Intent.ACTION_VIEW) {
            val uri = intent.data?.toString()
            if (!uri.isNullOrBlank() &&
                (uri.startsWith("koestream://pair") ||
                    uri.startsWith("https://koestream.flm33p.com/pair"))
            ) {
                synchronized(sharedLock) { pendingPairUri = uri }
            }
            return
        }
        if (action == Intent.ACTION_SEND) {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT)
            if (!text.isNullOrBlank()) {
                synchronized(sharedLock) { pendingSharedText = text }
            }
            @Suppress("DEPRECATION")
            val streamUri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (streamUri != null) {
                ioExecutor.execute {
                    copyUriToTempFile(streamUri)?.let { path ->
                        synchronized(sharedLock) { pendingSharedPaths.add(path) }
                    }
                }
            }
        } else if (action == Intent.ACTION_SEND_MULTIPLE) {
            @Suppress("DEPRECATION")
            val uris = intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.toList() ?: return
            ioExecutor.execute {
                for (uri in uris) {
                    copyUriToTempFile(uri)?.let { path ->
                        synchronized(sharedLock) { pendingSharedPaths.add(path) }
                    }
                }
            }
        }
    }

    private fun sanitizeFileName(raw: String?, fallback: String = "item"): String {
        val base = raw
            ?.substringAfterLast('/')
            ?.substringAfterLast('\\')
            ?.replace("\u0000", "")
            ?.replace("..", "_")
            ?.replace(Regex("[\\r\\n\\t]"), "_")
            ?.trim()
        return if (base.isNullOrBlank() || base == "." || base == "..") fallback else base
    }

    private fun cleanupOutgoingCache(maxAgeMs: Long) {
        val now = System.currentTimeMillis()
        for (sub in listOf("koe_outgoing_share", "koe_outgoing_tree")) {
            val dir = File(cacheDir, sub)
            if (!dir.exists()) continue
            if (maxAgeMs == 0L) {
                dir.deleteRecursively()
            } else {
                dir.listFiles()?.forEach { child ->
                    if (now - child.lastModified() > maxAgeMs) {
                        child.deleteRecursively()
                    }
                }
            }
        }
    }

    private fun exportFileToPublicDownloads(stagingPath: String, requestedName: String?): String? {
        val source = File(stagingPath)
        if (!source.exists()) return null
        val fileName = sanitizeFileName(requestedName, fallback = sanitizeFileName(source.name, "file.bin"))
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                    put(
                        MediaStore.Downloads.RELATIVE_PATH,
                        "${Environment.DIRECTORY_DOWNLOADS}/KoeStream"
                    )
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    values
                ) ?: return stagingPath
                contentResolver.openOutputStream(uri)?.use { out ->
                    source.inputStream().use { inp -> inp.copyTo(out, bufferSize = FILE_COPY_BUFFER_SIZE) }
                }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                source.delete()
                "Downloads/KoeStream/$fileName"
            } else {
                @Suppress("DEPRECATION")
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS),
                    "KoeStream"
                ).apply { mkdirs() }
                val dest = File(dir, fileName)
                source.inputStream().use { inp ->
                    FileOutputStream(dest).use { out -> inp.copyTo(out, bufferSize = FILE_COPY_BUFFER_SIZE) }
                }
                source.delete()
                MediaScannerConnection.scanFile(
                    applicationContext,
                    arrayOf(dest.absolutePath),
                    null,
                    null
                )
                "Downloads/KoeStream/$fileName"
            }
        } catch (_: Exception) {
            stagingPath
        }
    }

    private fun copyUriToTempFile(uri: Uri): String? {
        return try {
            val fileName = sanitizeFileName(queryDisplayName(uri), fallback = "shared_${System.currentTimeMillis()}")
            val shareCacheDir = File(cacheDir, "koe_outgoing_share").apply { mkdirs() }
            val destFile = File(shareCacheDir, fileName)
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(destFile).use { output ->
                    input.copyTo(output, bufferSize = FILE_COPY_BUFFER_SIZE)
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
            val folderName = sanitizeFileName(docId.substringAfterLast(':'), fallback = "SharedFolder")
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
                val displayName = sanitizeFileName(cursor.getString(1), fallback = "item")
                val mimeType = cursor.getString(2) ?: ""
                if (mimeType == DocumentsContract.Document.MIME_TYPE_DIR) {
                    val subDir = File(targetDir, displayName).apply { mkdirs() }
                    copyDocumentTreeChildren(treeUri, childDocId, subDir)
                } else {
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childDocId)
                    val destFile = File(targetDir, displayName)
                    contentResolver.openInputStream(docUri)?.use { input ->
                        FileOutputStream(destFile).use { output ->
                            input.copyTo(output, bufferSize = FILE_COPY_BUFFER_SIZE)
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
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun hasCameraPermission(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasAudioPermission(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun missingMediaPermissions(needCamera: Boolean, needAudio: Boolean): List<String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return emptyList()
        val permissions = mutableListOf<String>()
        if (needCamera && !hasCameraPermission()) {
            permissions.add(Manifest.permission.CAMERA)
        }
        if (needAudio && !hasAudioPermission()) {
            permissions.add(Manifest.permission.RECORD_AUDIO)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                permissions.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }
        return permissions
    }
}
