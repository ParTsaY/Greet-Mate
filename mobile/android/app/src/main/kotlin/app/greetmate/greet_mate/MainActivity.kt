package app.greetmate.greet_mate

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val sessionPrefs by lazy { getSharedPreferences("greet_session", MODE_PRIVATE) }
    private val notificationManager by lazy { getSystemService(NOTIFICATION_SERVICE) as NotificationManager }
    private var permissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "greet/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "readSession" -> result.success(readSession())
                    "saveSession" -> try {
                        saveSession(call.arguments as String?)
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("SESSION_STORAGE", "Не удалось сохранить вход на устройстве.", null)
                    }
                    "enableNotifications" -> enableNotifications(result)
                    "showNotification" -> {
                        showNotification(call.argument<String>("id")!!, call.argument<String>("title")!!)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun sessionKey(): SecretKey {
        val alias = "greet_session"
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(alias, null) as? SecretKey
        if (existing != null) return existing
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
        }.generateKey()
    }

    private fun saveSession(token: String?) {
        val editor = sessionPrefs.edit().clear()
        if (token != null) {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, sessionKey())
            editor.putString("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            editor.putString("token", Base64.encodeToString(
                cipher.doFinal(token.toByteArray(Charsets.UTF_8)), Base64.NO_WRAP,
            ))
        }
        check(editor.commit())
    }

    private fun readSession(): String? {
        val encrypted = sessionPrefs.getString("token", null) ?: return null
        return try {
            val iv = Base64.decode(sessionPrefs.getString("iv", ""), Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, sessionKey(), GCMParameterSpec(128, iv))
            cipher.doFinal(Base64.decode(encrypted, Base64.NO_WRAP)).toString(Charsets.UTF_8)
        } catch (_: Exception) {
            sessionPrefs.edit().clear().apply()
            null
        }
    }

    private fun enableNotifications(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            if (permissionResult != null) {
                result.success(false)
                return
            }
            permissionResult = result
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 81)
        } else {
            result.success(notificationManager.areNotificationsEnabled())
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grants: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grants)
        if (requestCode == 81) {
            permissionResult?.success(grants.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            permissionResult = null
        }
    }

    private fun showNotification(id: String, title: String) {
        if (!notificationManager.areNotificationsEnabled() || hasWindowFocus()) return
        notificationManager.createNotificationChannel(
            NotificationChannel("greet_inbox", "Мэтчи и сообщения", NotificationManager.IMPORTANCE_DEFAULT),
        )
        val notice = Notification.Builder(this, "greet_inbox")
            .setSmallIcon(android.R.drawable.ic_dialog_email)
            .setContentTitle(title)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .build()
        notificationManager.notify(id.hashCode(), notice)
    }
}
