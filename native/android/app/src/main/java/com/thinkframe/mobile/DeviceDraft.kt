package com.thinkframe.mobile

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class DraftScope(val actor:String,val workspace:String,val apiOrigin:String,val identityOrigin:String) {
    fun encode()=JSONObject().put("actor",actor).put("workspace",workspace)
        .put("apiOrigin",apiOrigin).put("identityOrigin",identityOrigin)
    companion object {
        fun decode(value:JSONObject)=DraftScope(value.getString("actor"),value.getString("workspace"),
            value.getString("apiOrigin"),value.getString("identityOrigin"))
    }
}

class DeviceDraftStore(context:Context) {
    companion object {
        const val MAX_BYTES=32768
        private const val MAX_RECORD=256*1024
        private const val TTL=7*24*60*60*1000L
        fun validText(value:String)=value.encodeToByteArray().size<=MAX_BYTES &&
            value.none{it.code<32&&it !in listOf('\t','\n','\r')}
        fun readSelectedFile(context:Context,uri:Uri):String {
            require(uri.scheme=="content")
            val metadata=context.contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE),
                null,null,null)?.use{cursor->
                    require(cursor.moveToFirst())
                    val name=cursor.getString(cursor.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME))
                    val sizeIndex=cursor.getColumnIndex(OpenableColumns.SIZE)
                    val size=if(sizeIndex<0||cursor.isNull(sizeIndex))null else cursor.getLong(sizeIndex)
                    name to size
                }?:error("File unavailable")
            require(metadata.first.substringAfterLast('.',"").lowercase() in setOf("txt","md","markdown","csv"))
            require(metadata.second==null||metadata.second!! in 1L..MAX_BYTES.toLong())
            val raw=context.contentResolver.openInputStream(uri)?.use{input->
                val output=ByteArrayOutputStream()
                val buffer=ByteArray(8192)
                while(true){
                    val n=input.read(buffer)
                    if(n<0)break
                    require(output.size()+n<=MAX_BYTES)
                    output.write(buffer,0,n)
                }
                output.toByteArray()
            }?:error("File unavailable")
            require(raw.isNotEmpty())
            return raw.decodeToString(throwOnInvalidSequence=true).also{require(validText(it))}
        }
    }
    private val prefs=context.getSharedPreferences("thinkframe_device_draft",Context.MODE_PRIVATE)
    private val alias="thinkframe-device-draft-v1"
    private fun key(create:Boolean):SecretKey {
        val ks=KeyStore.getInstance("AndroidKeyStore").apply{load(null)}
        (ks.getKey(alias,null) as? SecretKey)?.let{return it}
        require(create)
        val generator=KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES,"AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true).build())
        return generator.generateKey()
    }
    private fun record():Pair<DraftScope,String>? {
        val stored=prefs.getString("encrypted",null)?:return null
        require(stored.length<=MAX_RECORD*2)
        val payload=JSONObject(stored)
        val iv=Base64.decode(payload.getString("iv"),Base64.NO_WRAP)
        val body=Base64.decode(payload.getString("body"),Base64.NO_WRAP)
        require(iv.size==12&&body.size<=MAX_RECORD)
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key(false),GCMParameterSpec(128,iv))
        cipher.updateAAD(alias.encodeToByteArray())
        val value=JSONObject(cipher.doFinal(body).decodeToString(throwOnInvalidSequence=true))
        val expires=value.getLong("expires")
        val now=System.currentTimeMillis()
        if(expires<=now){clearAll();return null}
        require(expires-now<=TTL+60000)
        val text=value.getString("text")
        require(validText(text))
        return DraftScope.decode(value.getJSONObject("scope")) to text
    }
    fun load(scope:DraftScope):String?=record()?.takeIf{it.first==scope}?.second
    fun save(scope:DraftScope,text:String){
        require(text.isNotBlank()&&validText(text))
        val plaintext=JSONObject().put("scope",scope.encode()).put("text",text)
            .put("expires",System.currentTimeMillis()+TTL).toString().encodeToByteArray()
        require(plaintext.size<=MAX_RECORD-16)
        val cipher=Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,key(true))
        cipher.updateAAD(alias.encodeToByteArray())
        val payload=JSONObject().put("iv",Base64.encodeToString(cipher.iv,Base64.NO_WRAP))
            .put("body",Base64.encodeToString(cipher.doFinal(plaintext),Base64.NO_WRAP))
        check(prefs.edit().putString("encrypted",payload.toString()).commit())
    }
    fun clear(scope:DraftScope){if(record()?.first==scope)clearAll()}
    fun clearAll(){
        check(prefs.edit().remove("encrypted").commit())
        KeyStore.getInstance("AndroidKeyStore").apply{load(null)}.deleteEntry(alias)
    }
}
