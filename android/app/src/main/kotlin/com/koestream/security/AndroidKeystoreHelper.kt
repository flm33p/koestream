package com.koestream.security

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Manages a 32-byte wrapping key sealed by the hardware-backed Android Keystore
 * (`AES/GCM/NoPadding`) so Rust's `EncryptedFileSecretStore` persists PQC identity
 * and trusted peers safely across app restarts.
 */
class AndroidKeystoreHelper(private val context: Context) {

    companion object {
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "koestream_master_wrapping_key_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_LEN = 12
        private const val GCM_TAG_BITS = 128
        private const val WRAPPING_KEY_LEN = 32
        private const val KEY_FILE_NAME = "wrapping.key.enc"
    }

    fun getOrCreateWrappingKeyHex(): String {
        val dir = File(context.filesDir, "keystore").apply { mkdirs() }
        val keyFile = File(dir, KEY_FILE_NAME)
        val masterKey = getOrCreateMasterKey()

        val rawKey: ByteArray = if (keyFile.exists()) {
            try {
                decryptWithMasterKey(masterKey, keyFile.readBytes())
            } catch (_: Exception) {
                createAndSealWrappingKey(masterKey, keyFile)
            }
        } else {
            createAndSealWrappingKey(masterKey, keyFile)
        }

        val finalKey = if (rawKey.size == WRAPPING_KEY_LEN) {
            rawKey
        } else {
            createAndSealWrappingKey(masterKey, keyFile)
        }

        return finalKey.joinToString("") { "%02x".format(it) }
    }

    private fun getOrCreateMasterKey(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val existing = ks.getKey(KEY_ALIAS, null)
        if (existing is SecretKey) return existing

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun createAndSealWrappingKey(masterKey: SecretKey, target: File): ByteArray {
        val raw = ByteArray(WRAPPING_KEY_LEN)
        SecureRandom().nextBytes(raw)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, masterKey)
        val iv = cipher.iv
        val ct = cipher.doFinal(raw)
        val blob = ByteArray(iv.size + ct.size)
        System.arraycopy(iv, 0, blob, 0, iv.size)
        System.arraycopy(ct, 0, blob, iv.size, ct.size)

        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeBytes(blob)
        if (!tmp.renameTo(target)) {
            target.writeBytes(blob)
            tmp.delete()
        }
        return raw
    }

    private fun decryptWithMasterKey(masterKey: SecretKey, blob: ByteArray): ByteArray {
        require(blob.size > GCM_IV_LEN) { "Corrupted wrapped key blob" }
        val iv = blob.copyOfRange(0, GCM_IV_LEN)
        val ct = blob.copyOfRange(GCM_IV_LEN, blob.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, masterKey, GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ct)
    }
}
