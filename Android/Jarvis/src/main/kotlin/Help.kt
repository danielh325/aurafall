package local.aurafall.phone

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.annotation.StringRes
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
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/** Phones that close background apps by themselves, and where to stop that. */
enum class Brand(@StringRes val title: Int, private val makers: List<String>, @StringRes val steps: Int, val autostart: ComponentName) {
    XIAOMI(R.string.brand_xiaomi, listOf("xiaomi", "redmi", "poco"),
        R.string.steps_xiaomi,
        ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")),
    OPPO(R.string.brand_oppo, listOf("oppo", "oneplus", "realme"),
        R.string.steps_oppo,
        ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity")),
    VIVO(R.string.brand_vivo, listOf("vivo", "iqoo"),
        R.string.steps_vivo,
        ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")),
    HUAWEI(R.string.brand_huawei, listOf("huawei"),
        R.string.steps_huawei,
        ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity")),
    HONOR(R.string.brand_honor, listOf("honor"),
        R.string.steps_huawei,
        ComponentName("com.hihonor.systemmanager", "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity"));

    companion object {
        fun of(maker: String): Brand? = entries.firstOrNull { maker.lowercase() in it.makers }
    }
}

private const val TAILSCALE = "com.tailscale.ipn"

/** Opens an app's own settings page, which every Android has. */
fun Context.openSettings(app: String) =
    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app, null)))

fun Context.openAutostart(brand: Brand) = try {
    startActivity(Intent().setComponent(brand.autostart))
} catch (_: ActivityNotFoundException) { openSettings(packageName) } catch (_: SecurityException) { openSettings(packageName) }   // it moves between versions

@Composable
fun Help(onBack: () -> Unit) {
    val context = LocalContext.current
    val app = stringResource(R.string.app_name)
    val brand = Brand.of(Build.MANUFACTURER)
    val hasTailscale = context.packageManager.getLaunchIntentForPackage(TAILSCALE) != null
    BackHandler(onBack = onBack)
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onBack) { Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back)) }
            Text(stringResource(R.string.help), Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 16.dp), Arrangement.spacedBy(12.dp)) {
            Topic(stringResource(R.string.privacy))
            Body(stringResource(R.string.disclosure))
            Body(stringResource(R.string.retention))
            Body(stringResource(R.string.headset_notice))
            Topic(stringResource(R.string.name_title))
            Body(stringResource(R.string.name_text))
            Body(stringResource(R.string.help_name_hold))
            Body(stringResource(R.string.help_name_credit))
            Topic(stringResource(R.string.help_button))
            Body(stringResource(R.string.help_button_1))
            Body(stringResource(R.string.help_button_2, app))
            Topic(stringResource(R.string.help_language))
            Body(stringResource(R.string.help_language_text))
            Topic(stringResource(R.string.help_pocket))
            Body(stringResource(R.string.help_pocket_1, app))
            if (brand != null) Body(stringResource(brand.steps)) else {
                Body(stringResource(R.string.help_pocket_2))
                Brand.entries.forEach {
                    Column {
                        Text(stringResource(it.title), style = MaterialTheme.typography.titleSmall)
                        Body(stringResource(it.steps))
                    }
                }
            }
            OpenButton(stringResource(R.string.settings_for, app)) { context.openSettings(context.packageName) }
            if (brand != null) OpenButton(stringResource(R.string.autostart)) { context.openAutostart(brand) }
            if (hasTailscale) OpenButton(stringResource(R.string.settings_for, "Tailscale")) { context.openSettings(TAILSCALE) }
            Topic(stringResource(R.string.help_mac))
            Body(stringResource(R.string.help_mac_text, BuildConfig.NAME))
            if (app != "Aurafall") {
                Topic(stringResource(R.string.help_about, app))
                Body(stringResource(R.string.help_about_text, app))
                Text(remember { context.resources.openRawResource(R.raw.license).bufferedReader().use { it.readText() }.replace(Regex("(?<!\n)\n(?!\n)"), " ") },
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
fun Topic(text: String) =
    Text(text, Modifier.padding(top = 12.dp).semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)

@Composable
fun Body(text: String) = Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)

@Composable
fun OpenButton(text: String, onClick: () -> Unit) =
    FilledTonalButton(onClick, Modifier.fillMaxWidth().heightIn(min = 56.dp)) { Text(text, style = MaterialTheme.typography.titleMedium) }
