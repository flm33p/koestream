package com.koestream.media

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.*
import android.media.*
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Range
import android.view.Surface
import com.google.zxing.*
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import io.flutter.plugin.common.EventChannel
import io.flutter.view.TextureRegistry
import java.nio.ByteBuffer
import java.util.EnumMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * KoeStream Native Hardware Media Engine & Lightweight QR Scanner for Android.
 *
 * Replaces `flutter_webrtc` and `mobile_scanner` with zero heavy external plugins:
 * 1. Hardware-accelerated Camera2 -> MediaCodec Surface encoder (H.264, H.265/HEVC, AV1).
 * 2. Low-latency AudioRecord 48kHz 16-bit PCM capture with hardware NoiseSuppressor/AEC.
 * 3. Native 60 FPS Camera2 preview texture + ZXing Y-plane QR code scanner.
 */
class NativeMediaEngine(
    private val context: Context,
    private val textureRegistry: TextureRegistry
) : EventChannel.StreamHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    // Streaming state
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null

    private var videoCodec: MediaCodec? = null
    private var encoderInputSurface: Surface? = null
    private val isVideoRunning = AtomicBoolean(false)
    private var videoDrainThread: Thread? = null
    private var cachedCodecConfig: ByteArray? = null
    private var videoDirectBuffer: ByteBuffer? = null
    private var activeGopSeconds: Int = 1
    private var activeAudioFrameMs: Int = 20

    private var audioRecord: AudioRecord? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private val isAudioRunning = AtomicBoolean(false)
    private var audioThread: Thread? = null

    // QR Scanner state
    private var scannerTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var scannerPreviewSurface: Surface? = null
    private var scannerImageReader: ImageReader? = null
    private val isScannerActive = AtomicBoolean(false)
    private var scannerLensFacing = CameraCharacteristics.LENS_FACING_BACK
    private var scannerTorchEnabled = false
    private val zxingReader = MultiFormatReader().apply {
        val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java)
        hints[DecodeHintType.POSSIBLE_FORMATS] = listOf(BarcodeFormat.QR_CODE)
        hints[DecodeHintType.TRY_HARDER] = true
        setHints(hints)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        val sink = eventSink ?: return
        mainHandler.post {
            try {
                sink.success(payload)
            } catch (_: Exception) {}
        }
    }

    /**
     * Starts or reconfigures hardware video/audio capture for streaming.
     */
    @SuppressLint("MissingPermission")
    fun startStreamCapture(args: Map<String, Any?>) {
        stopQrScanner()
        stopStreamCapture()

        val audioOnly = args["audioOnly"] as? Boolean ?: false
        val micEnabled = args["micEnabled"] as? Boolean ?: true
        val noiseSupp = args["noiseSuppression"] as? Boolean ?: true
        val codecId = (args["videoCodec"] as? String ?: "h264").lowercase()
        val width = (args["width"] as? Number)?.toInt() ?: 1280
        val height = (args["height"] as? Number)?.toInt() ?: 720
        val fps = (args["fps"] as? Number)?.toInt() ?: 30
        val bitrateBps = (args["videoBitrateBps"] as? Number)?.toInt() ?: 4_000_000
        val cameraLens = args["cameraLens"] as? String ?: "back_main"
        val torchEnabled = args["torchEnabled"] as? Boolean ?: false
        activeGopSeconds = ((args["gopSeconds"] as? Number)?.toInt() ?: 1).coerceIn(1, 5)
        activeAudioFrameMs = if ((args["audioFrameMs"] as? Number)?.toInt() == 10) 10 else 20

        if (!audioOnly) {
            startHardwareVideoPipeline(
                codecId = codecId,
                width = width,
                height = height,
                fps = fps,
                bitrateBps = bitrateBps,
                cameraLens = cameraLens,
                torchEnabled = torchEnabled
            )
        }

        if (micEnabled || audioOnly) {
            startHardwareAudioPipeline(enableNoiseSuppression = noiseSupp)
        }
    }

    fun stopStreamCapture() {
        isVideoRunning.set(false)
        isAudioRunning.set(false)

        try {
            videoDrainThread?.join(350)
        } catch (_: Exception) {}
        videoDrainThread = null

        try {
            audioThread?.join(350)
        } catch (_: Exception) {}
        audioThread = null

        closeCameraSession()

        try {
            videoCodec?.stop()
        } catch (_: Exception) {}
        try {
            videoCodec?.release()
        } catch (_: Exception) {}
        videoCodec = null

        try {
            encoderInputSurface?.release()
        } catch (_: Exception) {}
        encoderInputSurface = null
        cachedCodecConfig = null

        try {
            noiseSuppressor?.release()
        } catch (_: Exception) {}
        noiseSuppressor = null
        try {
            echoCanceler?.release()
        } catch (_: Exception) {}
        echoCanceler = null
        try {
            audioRecord?.stop()
        } catch (_: Exception) {}
        try {
            audioRecord?.release()
        } catch (_: Exception) {}
        audioRecord = null
    }

    /**
     * Dynamically updates the video encoder bitrate without restarting the session.
     */
    fun setDynamicBitrate(bitrateBps: Int) {
        try {
            val codec = videoCodec ?: return
            val params = Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrateBps)
            }
            codec.setParameters(params)
        } catch (_: Exception) {}
    }

    /**
     * Requests an immediate IDR Keyframe from the active hardware encoder.
     */
    fun requestKeyFrame() {
        try {
            val codec = videoCodec ?: return
            val params = Bundle().apply {
                putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            }
            codec.setParameters(params)
        } catch (_: Exception) {}
    }

    /**
     * Queries the Android device's hardware MediaCodec capabilities to determine
     * which video encoders (H.264, H.265/HEVC, AV1) are supported.
     */
    fun getSupportedVideoCodecs(): List<String> {
        val result = mutableListOf("h264") // Baseline H.264 is always supported on Android
        try {
            if (checkCodecEncoderSupport(MediaFormat.MIMETYPE_VIDEO_HEVC)) {
                result.add("h265")
            }
        } catch (_: Exception) {}

        try {
            if (checkCodecEncoderSupport("video/av01")) {
                result.add("av1")
            }
        } catch (_: Exception) {}

        return result
    }

    private fun checkCodecEncoderSupport(mime: String): Boolean {
        try {
            val codecList = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in codecList.codecInfos) {
                if (!info.isEncoder) continue
                for (type in info.supportedTypes) {
                    if (type.equals(mime, ignoreCase = true)) {
                        // Check if it's hardware accelerated on API 29+
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            if (info.isHardwareAccelerated) return true
                            // If it's software (like c2.android.av1.encoder), reject for real-time camera
                            if (mime == "video/av01") return false
                        }
                        val name = info.name.lowercase()
                        if (name.startsWith("omx.google.") || name.startsWith("c2.android.") || name.contains(".sw.")) {
                            if (mime == "video/av01") return false
                        }
                        return true
                    }
                }
            }
        } catch (_: Exception) {}
        return false
    }

    @SuppressLint("MissingPermission")
    private fun startHardwareVideoPipeline(
        codecId: String,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int,
        cameraLens: String,
        torchEnabled: Boolean
    ) {
        ensureCameraThread()
        val requestedMime = when (codecId) {
            "h265", "hevc" -> MediaFormat.MIMETYPE_VIDEO_HEVC
            "av1" -> "video/av01"
            else -> MediaFormat.MIMETYPE_VIDEO_AVC
        }

        var activeMime = requestedMime
        var activeCodecId = codecId
        var encWidth = width
        var encHeight = height
        var effectiveFps = fps
        var effectiveBitrate = bitrateBps

        // AV1 / software encoder safety guardrails: clamp to 720p 30fps 2.5Mbps to prevent camera buffer overflow
        if (codecId == "av1" || codecId == "av01") {
            encWidth = encWidth.coerceAtMost(1280)
            encHeight = encHeight.coerceAtMost(720)
            effectiveFps = effectiveFps.coerceAtMost(30)
            effectiveBitrate = effectiveBitrate.coerceAtMost(2_500_000)
        }

        var codec: MediaCodec? = null
        var inputSurface: Surface? = null

        try {
            codec = MediaCodec.createEncoderByType(activeMime)
            val isSoftware = try {
                val cInfo = codec.codecInfo
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    !cInfo.isHardwareAccelerated
                } else {
                    val name = cInfo.name.lowercase()
                    name.startsWith("omx.google.") || name.startsWith("c2.android.") || name.contains(".sw.")
                }
            } catch (_: Exception) {
                false
            }
            if (isSoftware) {
                encWidth = encWidth.coerceAtMost(1280)
                encHeight = encHeight.coerceAtMost(720)
                effectiveFps = effectiveFps.coerceAtMost(30)
                effectiveBitrate = effectiveBitrate.coerceAtMost(2_500_000)
            }
            val format = buildVideoMediaFormat(activeMime, encWidth, encHeight, effectiveFps, effectiveBitrate)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            inputSurface = codec.createInputSurface()
        } catch (_: Exception) {
            try {
                inputSurface?.release()
            } catch (_: Exception) {}
            try {
                codec?.release()
            } catch (_: Exception) {}
            // Graceful fallback to H.264 hardware encoder if device lacks AV1/HEVC hardware encoder
            activeMime = MediaFormat.MIMETYPE_VIDEO_AVC
            activeCodecId = "h264"
            encWidth = width
            encHeight = height
            effectiveFps = fps
            effectiveBitrate = bitrateBps
            try {
                codec = MediaCodec.createEncoderByType(activeMime)
                val format = buildVideoMediaFormat(activeMime, encWidth, encHeight, effectiveFps, effectiveBitrate)
                codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                inputSurface = codec.createInputSurface()
            } catch (_: Exception) {
                return
            }
        }

        val initializedCodec = codec ?: return
        val validSurface = inputSurface ?: return

        videoCodec = initializedCodec
        encoderInputSurface = validSurface
        isVideoRunning.set(true)

        try {
            initializedCodec.start()
        } catch (_: Exception) {
            isVideoRunning.set(false)
            return
        }

        // Start encoded NALU drain thread
        videoDrainThread = Thread({
            drainEncodedVideoLoop(initializedCodec, activeCodecId, encWidth, encHeight)
        }, "KoeStreamVideoDrain").apply {
            priority = Thread.MAX_PRIORITY
            start()
        }

        // Open Camera2 and attach encoderInputSurface
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        val targetFacing = if (cameraLens == "front") {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        val cameraId = selectCameraId(manager, targetFacing) ?: return

        try {
            manager.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    createStreamingCaptureSession(manager, cameraId, camera, validSurface, effectiveFps, torchEnabled)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    cameraDevice = null
                }
            }, cameraHandler)
        } catch (_: Exception) {}
    }

    private fun getBestFpsRange(manager: CameraManager, cameraId: String, targetFps: Int): Range<Int> {
        try {
            val chars = manager.getCameraCharacteristics(cameraId)
            val available = chars.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            if (!available.isNullOrEmpty()) {
                val exact = available.firstOrNull { it.lower == targetFps && it.upper == targetFps }
                if (exact != null) return exact

                val matchingUpper = available.filter { it.upper == targetFps }.maxByOrNull { it.lower }
                if (matchingUpper != null) return matchingUpper

                val closest = available.minByOrNull { Math.abs(it.upper - targetFps) }
                if (closest != null) return closest
            }
        } catch (_: Exception) {}
        return Range(targetFps, targetFps)
    }

    private fun buildVideoMediaFormat(
        mime: String,
        width: Int,
        height: Int,
        fps: Int,
        bitrateBps: Int
    ): MediaFormat {
        return MediaFormat.createVideoFormat(mime, width, height).apply {
            setInteger(
                MediaFormat.KEY_COLOR_FORMAT,
                MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface
            )
            setInteger(MediaFormat.KEY_BIT_RATE, bitrateBps)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, activeGopSeconds)
            setInteger(
                MediaFormat.KEY_BITRATE_MODE,
                MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR
            )
            // Profile & Level configurations
            if (mime == MediaFormat.MIMETYPE_VIDEO_HEVC) {
                try {
                    setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain)
                } catch (_: Exception) {}
            } else if (mime == MediaFormat.MIMETYPE_VIDEO_AVC) {
                try {
                    setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
                } catch (_: Exception) {}
            }
            try {
                setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
                setInteger(MediaFormat.KEY_PRIORITY, 0)
            } catch (_: Exception) {}
            // Avoid setting KEY_LOW_LATENCY on HEVC as it causes CodecException on many Samsung/MediaTek encoders
            if (mime == MediaFormat.MIMETYPE_VIDEO_AVC && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                try {
                    setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                } catch (_: Exception) {}
            }
        }
    }

    private fun createStreamingCaptureSession(
        manager: CameraManager,
        cameraId: String,
        camera: CameraDevice,
        targetSurface: Surface,
        fps: Int,
        torchEnabled: Boolean
    ) {
        try {
            val fpsRange = getBestFpsRange(manager, cameraId, fps)
            val requestBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                addTarget(targetSurface)
                set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fpsRange)
                set(
                    CaptureRequest.FLASH_MODE,
                    if (torchEnabled) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
                )
            }

            camera.createCaptureSession(
                listOf(targetSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        captureSession = session
                        try {
                            session.setRepeatingRequest(
                                requestBuilder.build(),
                                null,
                                cameraHandler
                            )
                        } catch (_: Exception) {}
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {}
                },
                cameraHandler
            )
        } catch (_: Exception) {}
    }

    private fun drainEncodedVideoLoop(
        codec: MediaCodec,
        codecId: String,
        width: Int,
        height: Int
    ) {
        val bufferInfo = MediaCodec.BufferInfo()
        while (isVideoRunning.get()) {
            try {
                val outIndex = codec.dequeueOutputBuffer(bufferInfo, 15_000)
                if (outIndex >= 0) {
                    val outBuffer: ByteBuffer? = codec.getOutputBuffer(outIndex)
                    if (outBuffer != null && bufferInfo.size > 0) {
                        outBuffer.position(bufferInfo.offset)
                        outBuffer.limit(bufferInfo.offset + bufferInfo.size)
                        val chunk = ByteArray(bufferInfo.size)
                        outBuffer.get(chunk)

                        val isConfig = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
                        val isKey = (bufferInfo.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0

                        if (isConfig) {
                            val existing = cachedCodecConfig
                            cachedCodecConfig = if (existing == null) {
                                chunk
                            } else {
                                ByteArray(existing.size + chunk.size).also { combined ->
                                    System.arraycopy(existing, 0, combined, 0, existing.size)
                                    System.arraycopy(chunk, 0, combined, existing.size, chunk.size)
                                }
                            }
                            if (!isKey) {
                                codec.releaseOutputBuffer(outIndex, false)
                                continue
                            }
                        }

                        val payloadBytes = if (isKey && cachedCodecConfig != null) {
                            val cfg = cachedCodecConfig!!
                            // Avoid duplicating SPS/PPS if chunk already contains it
                            if (chunk.size >= cfg.size && chunk.take(cfg.size).toByteArray().contentEquals(cfg)) {
                                chunk
                            } else {
                                ByteArray(cfg.size + chunk.size).also { combined ->
                                    System.arraycopy(cfg, 0, combined, 0, cfg.size)
                                    System.arraycopy(chunk, 0, combined, cfg.size, chunk.size)
                                }
                            }
                        } else {
                            chunk
                        }

                        if (NativeMediaBridge.isNativeLoaded) {
                            val existing = videoDirectBuffer
                            val direct = if (existing == null || existing.capacity() < payloadBytes.size) {
                                ByteBuffer.allocateDirect(payloadBytes.size.coerceAtLeast(65536)).also {
                                    videoDirectBuffer = it
                                }
                            } else {
                                existing
                            }
                            direct.clear()
                            direct.put(payloadBytes)
                            direct.flip()
                            val numericCodecId = when (codecId) {
                                "h265", "hevc" -> 1
                                "av1" -> 2
                                else -> 0
                            }
                            NativeMediaBridge.nativePushVideoNalu(
                                direct,
                                payloadBytes.size,
                                bufferInfo.presentationTimeUs,
                                isKey,
                                numericCodecId,
                                width,
                                height
                            )
                        } else {
                            emitEvent(
                                mapOf(
                                    "type" to "video_nalu",
                                    "codec" to codecId,
                                    "isKeyframe" to isKey,
                                    "timestampUs" to bufferInfo.presentationTimeUs,
                                    "width" to width,
                                    "height" to height,
                                    "bytes" to payloadBytes
                                )
                            )
                        }
                    }
                    codec.releaseOutputBuffer(outIndex, false)
                }
            } catch (_: Exception) {
                break
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun startHardwareAudioPipeline(enableNoiseSuppression: Boolean) {
        val sampleRate = 48000
        val channelConfig = AudioFormat.CHANNEL_IN_MONO
        val audioFormat = AudioFormat.ENCODING_PCM_16BIT
        val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)
            .coerceAtLeast(3840)

        val audioSource = if (enableNoiseSuppression) {
            MediaRecorder.AudioSource.VOICE_COMMUNICATION
        } else {
            MediaRecorder.AudioSource.MIC
        }

        val recorder = try {
            AudioRecord(
                audioSource,
                sampleRate,
                channelConfig,
                audioFormat,
                minBuf * 2
            )
        } catch (_: Exception) {
            return
        }

        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            return
        }

        if (enableNoiseSuppression) {
            try {
                if (NoiseSuppressor.isAvailable()) {
                    noiseSuppressor = NoiseSuppressor.create(recorder.audioSessionId)?.apply {
                        enabled = true
                    }
                }
            } catch (_: Exception) {}
            try {
                if (AcousticEchoCanceler.isAvailable()) {
                    echoCanceler = AcousticEchoCanceler.create(recorder.audioSessionId)?.apply {
                        enabled = true
                    }
                }
            } catch (_: Exception) {}
        }

        audioRecord = recorder
        isAudioRunning.set(true)

        try {
            recorder.startRecording()
        } catch (_: Exception) {
            isAudioRunning.set(false)
            return
        }

        // 10 ms (480 samples = 960 B) or 20 ms (960 samples = 1920 B) at 48 kHz mono 16-bit
        val frameByteSize = if (activeAudioFrameMs == 10) 960 else 1920
        val audioDirectBuffer = ByteBuffer.allocateDirect(frameByteSize)
        audioThread = Thread({
            val buf = ByteArray(frameByteSize)
            while (isAudioRunning.get()) {
                try {
                    val read = recorder.read(buf, 0, frameByteSize)
                    if (read > 0) {
                        val ptsUs = System.nanoTime() / 1000L
                        if (NativeMediaBridge.isNativeLoaded) {
                            audioDirectBuffer.clear()
                            audioDirectBuffer.put(buf, 0, read)
                            audioDirectBuffer.flip()
                            NativeMediaBridge.nativePushAudioPcm(
                                audioDirectBuffer,
                                read,
                                ptsUs,
                                sampleRate,
                                1
                            )
                        } else {
                            val copy = buf.copyOf(read)
                            emitEvent(
                                mapOf(
                                    "type" to "audio_pcm",
                                    "sampleRate" to sampleRate,
                                    "channels" to 1,
                                    "timestampUs" to ptsUs,
                                    "bytes" to copy
                                )
                            )
                        }
                    }
                } catch (_: Exception) {
                    break
                }
            }
        }, "KoeStreamAudioCapture").apply {
            priority = Thread.MAX_PRIORITY
            start()
        }
    }

    // =========================================================================
    // Native Lightweight QR Code Scanner (Camera2 Texture + ZXing Y-Plane)
    // =========================================================================

    @SuppressLint("MissingPermission")
    fun startQrScanner(): Long {
        stopQrScanner()
        ensureCameraThread()

        val textureEntry = textureRegistry.createSurfaceTexture()
        val surfaceTexture: SurfaceTexture = textureEntry.surfaceTexture()
        surfaceTexture.setDefaultBufferSize(1280, 720)
        val previewSurface = Surface(surfaceTexture)

        val reader = ImageReader.newInstance(1280, 720, ImageFormat.YUV_420_888, 2)
        reader.setOnImageAvailableListener({ imgReader ->
            val image = try {
                imgReader.acquireLatestImage()
            } catch (_: Exception) {
                null
            } ?: return@setOnImageAvailableListener

            try {
                if (isScannerActive.get() && image.planes.isNotEmpty()) {
                    val yPlane = image.planes[0]
                    val yBuffer = yPlane.buffer
                    val rowStride = yPlane.rowStride
                    val w = image.width
                    val h = image.height
                    val yBytes = ByteArray(rowStride * h)
                    val rem = yBuffer.remaining().coerceAtMost(yBytes.size)
                    yBuffer.get(yBytes, 0, rem)

                    val frameW = w.coerceAtMost(rowStride)
                    val cropLeft = (frameW * 16) / 100
                    val cropTop = (h * 16) / 100
                    val cropW = ((frameW * 68) / 100).coerceAtLeast(1)
                    val cropH = ((h * 68) / 100).coerceAtLeast(1)

                    val centerSource = PlanarYUVLuminanceSource(
                        yBytes,
                        rowStride,
                        h,
                        cropLeft,
                        cropTop,
                        cropW,
                        cropH,
                        false
                    )
                    val fullSource = PlanarYUVLuminanceSource(
                        yBytes,
                        rowStride,
                        h,
                        0,
                        0,
                        frameW,
                        h,
                        false
                    )
                    val result = try {
                        zxingReader.decodeWithState(
                            BinaryBitmap(HybridBinarizer(centerSource))
                        )
                    } catch (_: NotFoundException) {
                        zxingReader.reset()
                        try {
                            zxingReader.decodeWithState(
                                BinaryBitmap(HybridBinarizer(fullSource))
                            )
                        } catch (_: NotFoundException) {
                            zxingReader.reset()
                            try {
                                zxingReader.decodeWithState(
                                    BinaryBitmap(GlobalHistogramBinarizer(fullSource))
                                )
                            } catch (_: NotFoundException) {
                                null
                            }
                        }
                    } finally {
                        zxingReader.reset()
                    }

                    if (result != null && !result.text.isNullOrBlank()) {
                        emitEvent(
                            mapOf(
                                "type" to "qr_detected",
                                "rawValue" to result.text.trim()
                            )
                        )
                    }
                }
            } catch (_: Exception) {
            } finally {
                image.close()
            }
        }, cameraHandler)

        scannerTextureEntry = textureEntry
        scannerPreviewSurface = previewSurface
        scannerImageReader = reader
        isScannerActive.set(true)

        openScannerCameraSession()
        return textureEntry.id()
    }

    @SuppressLint("MissingPermission")
    private fun openScannerCameraSession() {
        closeCameraSession()
        val previewSurface = scannerPreviewSurface ?: return
        val readerSurface = scannerImageReader?.surface ?: return
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return
        val cameraId = selectCameraId(manager, scannerLensFacing) ?: return

        try {
            manager.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    updateScannerRepeatingRequest()
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    cameraDevice = null
                }
            }, cameraHandler)
        } catch (_: Exception) {}
    }

    private fun updateScannerRepeatingRequest() {
        val camera = cameraDevice ?: return
        val previewSurface = scannerPreviewSurface ?: return
        val readerSurface = scannerImageReader?.surface ?: return

        try {
            val requestBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(previewSurface)
                addTarget(readerSurface)
                set(
                    CaptureRequest.CONTROL_AF_MODE,
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                )
                set(
                    CaptureRequest.CONTROL_AE_MODE,
                    CaptureRequest.CONTROL_AE_MODE_ON
                )
                set(
                    CaptureRequest.CONTROL_AWB_MODE,
                    CaptureRequest.CONTROL_AWB_MODE_AUTO
                )
                set(
                    CaptureRequest.FLASH_MODE,
                    if (scannerTorchEnabled) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
                )
            }

            if (captureSession == null) {
                camera.createCaptureSession(
                    listOf(previewSurface, readerSurface),
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            try {
                                session.setRepeatingRequest(
                                    requestBuilder.build(),
                                    null,
                                    cameraHandler
                                )
                            } catch (_: Exception) {}
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {}
                    },
                    cameraHandler
                )
            } else {
                captureSession?.setRepeatingRequest(requestBuilder.build(), null, cameraHandler)
            }
        } catch (_: Exception) {}
    }

    fun toggleScannerTorch(): Boolean {
        scannerTorchEnabled = !scannerTorchEnabled
        if (isScannerActive.get()) {
            updateScannerRepeatingRequest()
        }
        return scannerTorchEnabled
    }

    fun switchScannerCamera(): String {
        scannerLensFacing = if (scannerLensFacing == CameraCharacteristics.LENS_FACING_BACK) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        scannerTorchEnabled = false
        if (isScannerActive.get()) {
            openScannerCameraSession()
        }
        return if (scannerLensFacing == CameraCharacteristics.LENS_FACING_FRONT) "front" else "back"
    }

    fun stopQrScanner() {
        isScannerActive.set(false)
        scannerTorchEnabled = false
        closeCameraSession()
        try {
            scannerImageReader?.close()
        } catch (_: Exception) {}
        scannerImageReader = null
        try {
            scannerPreviewSurface?.release()
        } catch (_: Exception) {}
        scannerPreviewSurface = null
        try {
            scannerTextureEntry?.release()
        } catch (_: Exception) {}
        scannerTextureEntry = null
    }

    private fun selectCameraId(manager: CameraManager, desiredFacing: Int): String? {
        try {
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing == desiredFacing) return id
            }
            return manager.cameraIdList.firstOrNull()
        } catch (_: Exception) {
            return null
        }
    }

    private fun ensureCameraThread() {
        if (cameraThread == null) {
            cameraThread = HandlerThread("KoeStreamCameraThread").apply {
                start()
                cameraHandler = Handler(looper)
            }
        }
    }

    private fun closeCameraSession() {
        try {
            captureSession?.stopRepeating()
            captureSession?.abortCaptures()
        } catch (_: Exception) {}
        try {
            captureSession?.close()
        } catch (_: Exception) {}
        captureSession = null

        try {
            cameraDevice?.close()
        } catch (_: Exception) {}
        cameraDevice = null
    }

    fun release() {
        stopQrScanner()
        stopStreamCapture()
        try {
            cameraThread?.quitSafely()
        } catch (_: Exception) {}
        cameraThread = null
        cameraHandler = null
    }
}
