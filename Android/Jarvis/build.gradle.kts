import java.net.URI
import java.security.MessageDigest
import javax.inject.Inject

buildscript {
    dependencies { classpath("org.jetbrains.kotlin:kotlin-gradle-plugin:2.4.21") }   // the one bundled with the Android plugin can't run on JDK 25
}

plugins {
    id("com.android.application") version "9.5.3"
    id("org.jetbrains.kotlin.plugin.compose") version "2.4.21"
}

// What makes this Jarvis instead of Aurafall for Android. The texts call the app on the Mac by the same name. The original has "Aurafall", "local.aurafall.phone" and "aurafall".
val appName = "Jarvis"
val appId = "app.jarvis.phone"
val linkScheme = "jarvis"   // links that open this app and no other; aurafall: works too

base.archivesName = appName

android {
    namespace = "local.aurafall.phone"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    buildToolsVersion = "37.0.0"
    defaultConfig {
        applicationId = appId
        resValue("string", "app_name", appName)
        buildConfigField("String", "NAME", "\"$appName\"")
        buildConfigField("String", "SCHEME", "\"$linkScheme\"")
        manifestPlaceholders["scheme"] = linkScheme
        minSdk = 29
        targetSdk = 37
        versionCode = 18
        versionName = "2.6"
        ndk { abiFilters += "arm64-v8a" }   // iroh is large. Phones that are only 32-bit, a few cheap ones, are left out
    }
    buildFeatures {
        compose = true
        buildConfig = true
        resValues = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "src/main/proguard.pro")
            // Unsigned unless the publisher provides the upload key outside the checkout.
            if (System.getenv("JARVIS_UPLOAD_STORE") != null) {
                signingConfig = signingConfigs.create("upload") {
                    storeFile = file(requireNotNull(System.getenv("JARVIS_UPLOAD_STORE")))
                    storePassword = requireNotNull(System.getenv("JARVIS_STORE_PASSWORD"))
                    keyAlias = requireNotNull(System.getenv("JARVIS_UPLOAD_ALIAS"))
                    keyPassword = requireNotNull(System.getenv("JARVIS_KEY_PASSWORD"))
                }
            }
        }
        create("personal") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }
    sourceSets.getByName("personal").setRoot("src/release")
    packaging.jniLibs.useLegacyPackaging = true   // packed, which more than halves the download
    packaging { resources.excludes += listOf("/META-INF/**", "darwin-*/**", "linux-*/**", "win32-*/**", "com/sun/jna/**/*.so", "com/sun/jna/**/*.dll", "com/sun/jna/**/*.jnilib") }   // iroh's for computers
}

/** openWakeWord's models hear the name. They may only be used non-commercially (CC BY-NC-SA 4.0), unlike the code here, so they are fetched and not kept in this repository. */
abstract class WakeModels : DefaultTask() {
    @get:Input val files = mapOf(
        "melspectrogram" to ("melspectrogram" to "ba2b0e0f8b7b875369a2c89cb13360ff53bac436f2895cced9f479fa65eb176f"),
        "embedding_model" to ("embedding_model" to "70d164290c1d095d1d4ee149bc5e00543250a7316b59f31d056cff7bd3075c1f"),
        "hey_jarvis" to ("hey_jarvis_v0.1" to "94a13cfe60075b132f6a472e7e462e8123ee70861bc3fb58434a73712ee0d2cb"),
        "silero_vad" to ("silero_vad" to "a35ebf52fd3ce5f1469b2a36158dba761bc47b973ea3382b3186ca15b1f5af28"),
    )
    @get:OutputDirectory abstract val folder: DirectoryProperty

    @TaskAction fun fetch() = files.forEach { (name, source) ->
        val (file, sum) = source
        val data = URI("https://github.com/dscripka/openWakeWord/releases/download/v0.5.1/$file.onnx").toURL().openStream().use { it.readBytes() }
        check(MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) } == sum) { "$file.onnx isn't the file this app was tested with." }
        folder.file("wake/$name.onnx").get().asFile.run { parentFile.mkdirs(); writeBytes(data) }
    }
}
val wakeModels = tasks.register<WakeModels>("wakeModels")

/** "Hi" and "bye" in the voices a Mac answers Chinese with. Apple allows recordings of them for personal use, so they are made here and not kept in this repository. Elsewhere the app has notes instead. */
abstract class Greetings @Inject constructor(private val exec: ExecOperations) : DefaultTask() {
    @get:Input val lines = mapOf("bye-zh" to ("Tingting" to "再见！"),
        "bye-en" to ("Samantha" to "Bye!"),
        "hi-zh" to ("Tingting" to "你好！"), "hi-en" to ("Samantha" to "Hi!"))
    @get:OutputDirectory abstract val folder: DirectoryProperty

    @TaskAction fun record() {
        val assets = folder.get().asFile
        assets.deleteRecursively()
        lines.forEach { (name, line) ->
            val file = folder.file("greetings/$name.wav").get().asFile.apply { parentFile.mkdirs() }
            val isMade = File("/usr/bin/say").exists() && exec.exec {
                commandLine("/usr/bin/say", "-v", line.first, "-r", "200", "-o", file.path, "--data-format=LEI16@22050", line.second)
                isIgnoreExitValue = true
            }.exitValue == 0
            if (!isMade) file.delete()
        }
    }
}
val greetings = tasks.register<Greetings>("greetings")
androidComponents {
    onVariants {
        it.sources.assets?.addGeneratedSourceDirectory(wakeModels, WakeModels::folder)
        it.sources.assets?.addGeneratedSourceDirectory(greetings, Greetings::folder)
    }
}

dependencies {
    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")   // runs the models that hear the name
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("computer.iroh:iroh-android:2.0.0")   // finds a way to the Mac without Tailscale
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")   // reads the code on the Mac
    testImplementation("junit:junit:4.13.2")
    testImplementation("net.java.dev.jna:jna:5.17.0")   // iroh on this computer
    testImplementation("org.json:json:20261213")   // Android's own is only a stub in unit tests
}
