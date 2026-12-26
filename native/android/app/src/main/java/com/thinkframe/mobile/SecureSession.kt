package com.thinkframe.mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class Session(val access: String, val refresh: String, val expiresAt: Long)

class SecureSession(context: Context) {
    private val prefs = context.getSharedPreferences("thinkframe_secure_session", Context.MODE_PRIVATE)
    private val alias = "thinkframe-session-v1"
    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return generator.generateKey()
    }
    fun save(session: Session) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(alias.toByteArray())
        val json = JSONObject().put("access", session.access).put("refresh", session.refresh)
            .put("expiresAt", session.expiresAt).toString().toByteArray()
        val payload = JSONObject().put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("body", Base64.encodeToString(cipher.doFinal(json), Base64.NO_WRAP))
        check(prefs.edit().putString("encrypted", payload.toString()).commit())
    }
    fun load(): Session? {
        val stored = prefs.getString("encrypted", null) ?: return null
        val payload = JSONObject(stored)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(payload.getString("iv"), Base64.NO_WRAP)))
        cipher.updateAAD(alias.toByteArray())
        val value = JSONObject(cipher.doFinal(Base64.decode(payload.getString("body"), Base64.NO_WRAP)).decodeToString())
        return Session(value.getString("access"), value.getString("refresh"), value.getLong("expiresAt"))
    }
    fun clear() { check(prefs.edit().remove("encrypted").commit()) }
}
