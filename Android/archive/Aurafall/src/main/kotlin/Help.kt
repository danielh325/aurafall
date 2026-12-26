package local.aurafall.phone

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/** Phones that close background apps by themselves, and where to stop that. */
enum class Brand(val title: String, private val makers: List<String>, val steps: String, val autostart: ComponentName) {
    XIAOMI("Xiaomi, Redmi, Poco", listOf("xiaomi", "redmi", "poco"),
        "Battery saver: No restrictions. Then switch on Autostart.",
        ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")),
    OPPO("Oppo, OnePlus, Realme", listOf("oppo", "oneplus", "realme"),
        "Battery usage: allow background activity and auto launch.",
        ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity")),
    VIVO("Vivo, iQOO", listOf("vivo", "iqoo"),
        "Battery: allow high background power use. Then switch on Autostart.",
        ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")),
    HUAWEI("Huawei", listOf("huawei"),
        "App launch: turn off “Manage automatically” and switch on all three options.",
        ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")),
    HONOR("Honor", listOf("honor"),
        "App launch: turn off “Manage automatically” and switch on all three options.",
        ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"));

    companion object {
        fun of(maker: String): Brand? = entries.firstOrNull { maker.lowercase() in it.makers }
    }
}

private const val TAILSCALE = "com.tailscale.ipn"

/** Opens an app's own settings page, which every Android has. */
private fun Context.openSettings(app: String) =
    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app, null)))

private fun Context.openAutostart(brand: Brand) = try {
    startActivity(Intent().setComponent(brand.autostart))
} catch (_: ActivityNotFoundException) { openSettings(packageName) } catch (_: SecurityException) { openSettings(packageName) }   // it moves between versions

@Composable
fun Help(onBack: () -> Unit) {
    val context = LocalContext.current
    val brand = Brand.of(Build.MANUFACTURER)
    val hasTailscale = context.packageManager.getLaunchIntentForPackage(TAILSCALE) != null
    BackHandler(onBack = onBack)
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onBack) { Icon(painterResource(R.drawable.ic_back), "Back") }
            Text("Help", Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 16.dp), Arrangement.spacedBy(12.dp)) {
            Topic("The headset button")
            Body("Press it once. Two soft notes mean it's listening. Stop talking, or press again, and it's sent.")
            Body("It belongs to the app that played sound last, so while music plays, it pauses the music. After that, open Aurafall or tap Talk in its notification once.")
            Topic("It stops working in your pocket")
            Body("Some phones close apps to save battery. Allow Aurafall and Tailscale to keep running:")
            if (brand != null) Body(brand.steps) else {
                Body("In both apps' settings, open Battery and choose Unrestricted.")
                Brand.entries.forEach {
                    Column {
                        Text(it.title, style = MaterialTheme.typography.titleSmall)
                        Body(it.steps)
                    }
                }
            }
            OpenButton("Settings for Aurafall") { context.openSettings(context.packageName) }
            if (brand != null) OpenButton("Autostart") { context.openAutostart(brand) }
            if (hasTailscale) OpenButton("Settings for Tailscale") { context.openSettings(TAILSCALE) }
            Topic("It can't find your Mac")
            Body("Tailscale has to be on, here and on the Mac. The Mac has to be awake, with Aurafall open.")
        }
    }
}

@Composable
private fun Topic(text: String) =
    Text(text, Modifier.padding(top = 12.dp).semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)

@Composable
private fun Body(text: String) = Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)

@Composable
private fun OpenButton(text: String, onClick: () -> Unit) =
    FilledTonalButton(onClick, Modifier.fillMaxWidth().heightIn(min = 56.dp)) { Text(text, style = MaterialTheme.typography.titleMedium) }
