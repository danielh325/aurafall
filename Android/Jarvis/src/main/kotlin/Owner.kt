package local.aurafall.phone

import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine

/** Whether the phone's owner is holding it: by fingerprint, face, or the phone's PIN, pattern or password. */
object Owner {
    /** Null if it is them; otherwise what to tell, which is empty if they have only changed their mind. */
    suspend fun check(context: Context, title: String): String? {
        if (!context.getSystemService(KeyguardManager::class.java).isDeviceSecure) return context.getString(R.string.owner_no_lock)
        return suspendCancellableCoroutine { done ->
            fun finish(why: String?) { if (done.isActive) done.resume(why) }
            val prompt = BiometricPrompt.Builder(context).setTitle(title).setDescription(context.getString(R.string.owner_text)).run {
                if (Build.VERSION.SDK_INT >= 30) setAllowedAuthenticators(Authenticators.BIOMETRIC_WEAK or Authenticators.DEVICE_CREDENTIAL)
                else @Suppress("DEPRECATION") setDeviceCredentialAllowed(true)
                build()
            }
            val signal = CancellationSignal()
            done.invokeOnCancellation { signal.cancel() }
            prompt.authenticate(signal, context.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = finish(null)
                override fun onAuthenticationError(code: Int, text: CharSequence?) =
                    finish(if (code == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED || code == BiometricPrompt.BIOMETRIC_ERROR_CANCELED) "" else text?.toString().orEmpty())
            })
        }
    }
}
