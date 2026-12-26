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

/** The Mac this phone belongs to. */
class Paired(val host: String, val name: String, val token: String)

/** Keeps the token encrypted with a key that can't leave this phone. Never part of a backup (see backup.xml). Trouble with the key is a [GeneralSecurityException]. */
class Vault(context: Context) {
    private val prefs = context.getSharedPreferences("mac", Context.MODE_PRIVATE)

    fun load(): Paired? {
        val host = prefs.getString("host", null) ?: return null
        val name = prefs.getString("name", null) ?: return null
        return try {
            val sealed = Base64.decode(prefs.getString("token", null) ?: return null, Base64.NO_WRAP)
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, IV_BYTES))
            Paired(host, name, String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)))
        } catch (e: GeneralSecurityException) {   // if the key is gone for good, the user pairs again
            Log.w("Aurafall", "Can't read the token", e)
            null
        }
    }

    fun save(paired: Paired) {
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val sealed = cipher.iv + cipher.doFinal(paired.token.toByteArray())
        prefs.edit().putString("host", paired.host).putString("name", paired.name)
            .putString("token", Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
    }

    /** Android can hand over the link that opened the app again much later. */
    var usedCode: String?
        get() = prefs.getString("code", null)
        set(code) = prefs.edit().putString("code", code).apply()

    fun clear() = prefs.edit().remove("host").remove("name").remove("token").apply()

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
