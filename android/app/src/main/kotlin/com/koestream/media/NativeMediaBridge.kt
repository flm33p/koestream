package com.koestream.media

import java.nio.ByteBuffer

/**
 * Direct JNI bridge forwarding Camera2/MediaCodec NALUs and 48 kHz PCM audio
 * straight to `rust/crates/koestream-media` via reusable DirectByteBuffers,
 * bypassing Flutter's Dart isolate and GC entirely.
 */
object NativeMediaBridge {
    @Volatile
    var isNativeLoaded: Boolean = false
        private set

    init {
        isNativeLoaded = try {
            System.loadLibrary("koestream_ffi")
            true
        } catch (_: UnsatisfiedLinkError) {
            false
        }
    }

    @JvmStatic
    external fun nativePushVideoNalu(
        buffer: ByteBuffer,
        len: Int,
        ptsUs: Long,
        isKeyframe: Boolean,
        codecId: Int,
        width: Int,
        height: Int
    )

    @JvmStatic
    external fun nativePushAudioPcm(
        buffer: ByteBuffer,
        len: Int,
        ptsUs: Long,
        sampleRate: Int,
        channels: Int
    )

    @JvmStatic
    external fun nativeConfigureStorage(
        filesDir: String,
        wrappingKeyHex: String
    ): Int

    fun configureStorage(filesDir: String, wrappingKeyHex: String): Boolean {
        if (!isNativeLoaded) return false
        return try {
            nativeConfigureStorage(filesDir, wrappingKeyHex) == 0
        } catch (_: UnsatisfiedLinkError) {
            false
        }
    }
}
