package dev.imranr.obtainium

import android.os.Handler
import android.os.Looper
import android.util.Base64
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Off-main-thread handler for `dev.imranr.obtainium/user_ca_store`.
 *
 * Reads user-installed CA certificates from Android's `AndroidCAStore`
 * KeyStore and returns them as a concatenated UTF-8 PEM bundle so Dart's
 * `dart:io` `HttpClient` can opt into trusting user CAs without Cronet.
 */
object UserCaStoreChannel {
    const val CHANNEL_NAME = "dev.imranr.obtainium/user_ca_store"

    private val certStoreExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun attach(flutterEngine: FlutterEngine): MethodChannel {
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getUserCaCertificatesPem" -> {
                    certStoreExecutor.execute {
                        val pemBytes = readUserCaCertificatesPem()
                        mainHandler.post { result.success(pemBytes) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        return channel
    }

    private fun readUserCaCertificatesPem(): ByteArray {
        return try {
            val keyStore = KeyStore.getInstance("AndroidCAStore")
            keyStore.load(null)
            val pemBuilder = StringBuilder()
            val aliases = keyStore.aliases()
            while (aliases.hasMoreElements()) {
                val alias = aliases.nextElement()
                if (!alias.startsWith("user:")) continue
                try {
                    val certificate = keyStore.getCertificate(alias) as? X509Certificate ?: continue
                    val encodedBase64 = Base64.encodeToString(certificate.encoded, Base64.NO_WRAP)
                    pemBuilder.append("-----BEGIN CERTIFICATE-----\n")
                    var offset = 0
                    while (offset < encodedBase64.length) {
                        val end = minOf(offset + 64, encodedBase64.length)
                        pemBuilder.append(encodedBase64, offset, end)
                        pemBuilder.append('\n')
                        offset = end
                    }
                    pemBuilder.append("-----END CERTIFICATE-----\n")
                } catch (_: Exception) {
                    // Skip a malformed user certificate rather than failing the whole store.
                }
            }
            pemBuilder.toString().toByteArray(Charsets.UTF_8)
        } catch (_: Exception) {
            ByteArray(0)
        }
    }
}
