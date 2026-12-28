package local.aurafall.phone

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.KeyStoreException
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The Mac this phone belongs to: where it is on Tailscale, unless [host] is empty, and with a [ticket], how to get there without. */
class Paired(val host: String, val name: String, val token: String, val ticket: String? = null)

/** Keeps the token encrypted with a key that can't leave this phone. Never part of a backup (see backup.xml). Trouble with the key is a [GeneralSecurityException]. */
class Vault(context: Context) {
    private val prefs = context.getSharedPreferences("mac", Context.MODE_PRIVATE)

    fun load(): Paired? {
        val host = prefs.getString("host", null) ?: return null
        val name = prefs.getString("name", null) ?: return null
        return try {
            Paired(host, name, String(open("token") ?: return null), prefs.getString("ticket", null))
        } catch (e: GeneralSecurityException) {   // if the key is gone for good, the user pairs again
            Log.w("Aurafall", "Can't read the token", e)
            null
        }
    }

    var consented: Boolean
        get() = prefs.getBoolean("aiConsentV2", false)
        set(value) = prefs.edit().putBoolean("aiConsentV2", value).apply()

    fun save(paired: Paired) {
        prefs.edit().putBoolean("aiConsentV2", true).putString("host", paired.host).putString("name", paired.name)
            .putString("token", seal(paired.token.toByteArray())).putString("ticket", paired.ticket).apply()
    }

    /** What this phone proves with that it is itself. It stays the same, so a Mac knows it again when it is paired once more. */
    fun device(make: () -> ByteArray): ByteArray = try { open("device") } catch (e: GeneralSecurityException) {
        Log.w("Aurafall", "Can't read this phone's key, so it gets a new one", e)
        null
    } ?: make().also { prefs.edit().putString("device", seal(it)).apply() }

    private fun seal(secret: ByteArray): String {
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(cipher.iv + cipher.doFinal(secret), Base64.NO_WRAP)
    }

    private fun open(name: String): ByteArray? {
        val sealed = Base64.decode(prefs.getString(name, null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, IV_BYTES))
        return cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)
    }

    /** Keep the connection while the app isn't on the screen, or alerts arrive late. */
    var staysConnected: Boolean
        get() = prefs.getBoolean("staysConnected", true)
        set(value) = prefs.edit().putBoolean("staysConnected", value).apply()

    /** Android can hand over the link that opened the app again much later. */
    var usedCode: String?
        get() = prefs.getString("code", null)
        set(code) = prefs.edit().putString("code", code).apply()

    fun clear() = prefs.edit().remove("aiConsentV2").remove("host").remove("name").remove("token").remove("ticket").apply()

    private fun key(): SecretKey {
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).run {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            try { generateKey() } catch (e: ProviderException) { throw KeyStoreException("No new key", e) }
        }
    }

    private companion object {
        const val STORE = "AndroidKeyStore"
        const val ALIAS = "mac-token"
        const val CIPHER = "AES/GCM/NoPadding"
        const val IV_BYTES = 12
    }
}
