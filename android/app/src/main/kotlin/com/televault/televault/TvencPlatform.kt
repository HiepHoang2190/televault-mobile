package com.televault.televault

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec

internal class TvencPlatform(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    private val prefs = activity.getSharedPreferences("tvenc_biometric", Context.MODE_PRIVATE)
    private val main = ContextCompat.getMainExecutor(activity)
    private val strong = BiometricManager.Authenticators.BIOMETRIC_STRONG
    private var prompting = false

    init {
        MethodChannel(messenger, "com.televault.televault/tvenc").setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "derive" -> {
                if (Build.VERSION.SDK_INT < 26) return result.success(null)
                Thread {
                    val bytes = runCatching {
                        val spec = PBEKeySpec(call.argument<String>("password")!!.toCharArray(),
                            call.argument<ByteArray>("salt")!!, call.argument<Int>("iterations")!!, 256)
                        try {
                            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
                        } finally { spec.clearPassword() }
                    }.getOrNull()
                    main.execute { result.success(bytes) }
                }.start()
            }
            "available" -> result.success(BiometricManager.from(activity).canAuthenticate(strong)
                == BiometricManager.BIOMETRIC_SUCCESS)
            "store", "read", "remove" -> {
                if (prompting) return result.error("busy", null, null)
                try {
                    credential(call, result)
                } catch (_: Exception) {
                    result.error("invalidated", null, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun credential(call: MethodCall, result: MethodChannel.Result) {
        val alias = call.argument<String>("id")!!
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (call.method == "remove") {
            store.deleteEntry(alias)
            check(prefs.edit().remove(alias).commit())
            return result.success(null)
        }
        val writing = call.method == "store"
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val input: ByteArray
        if (writing) {
            val spec = KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
            if (Build.VERSION.SDK_INT >= 30) {
                spec.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
            }
            val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
            generator.init(spec.build())
            cipher.init(Cipher.ENCRYPT_MODE, generator.generateKey())
            input = call.argument<ByteArray>("key")!!
        } else {
            val data = Base64.decode(prefs.getString(alias, null)!!, Base64.NO_WRAP)
            val key = store.getKey(alias, null) as SecretKey
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, 12))
            input = data.copyOfRange(12, data.size)
        }
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(call.argument<String>("reason")!!)
            .setNegativeButtonText(call.argument<String>("cancel")!!)
            .setAllowedAuthenticators(strong).build()
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationError(code: Int, message: CharSequence) {
                prompting = false
                if (writing) input.fill(0)
                result.success(null)
            }

            override fun onAuthenticationSucceeded(auth: BiometricPrompt.AuthenticationResult) {
                prompting = false
                try {
                    val approved = auth.cryptoObject!!.cipher!!
                    val output = approved.doFinal(input)
                    if (writing) {
                        check(approved.iv.size == 12)
                        val blob = Base64.encodeToString(approved.iv + output, Base64.NO_WRAP)
                        check(prefs.edit().putString(alias, blob).commit())
                        result.success(true)
                    } else {
                        result.success(output)
                        output.fill(0)
                    }
                } catch (_: Exception) {
                    result.error("invalidated", null, null)
                } finally { input.fill(0) }
            }
        }
        val prompt = BiometricPrompt(activity, main, callback)
        prompting = true
        try {
            prompt.authenticate(info, BiometricPrompt.CryptoObject(cipher))
        } catch (e: Exception) {
            prompting = false
            throw e
        }
    }
}
