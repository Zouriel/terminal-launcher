import java.util.Properties

// Release signing key normally lives outside the repo at
// ~/.config/terminal-launcher/key.properties. TL_KEY_PROPERTIES can select a
// different file for CI. It contains storeFile, storePassword, keyAlias and
// keyPassword; never commit it.
val releaseKeyPath = System.getenv("TL_KEY_PROPERTIES")
val releaseKeyFile = if (releaseKeyPath.isNullOrBlank()) {
    file(System.getProperty("user.home") + "/.config/terminal-launcher/key.properties")
} else {
    file(releaseKeyPath)
}
val releaseKey = Properties().apply { if (releaseKeyFile.exists()) releaseKeyFile.inputStream().use { load(it) } }

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.zouriel.terminal_launcher"
    // Unit tests resolve the loopback address as Android does (::1, IPv6
    // first), not as a desktop JVM does (127.0.0.1): the phone bridge once
    // listened on ::1 while the phone command dialled 127.0.0.1, which every
    // test on this computer missed.
    testOptions {
        unitTests.all { it.systemProperty("java.net.preferIPv6Addresses", "true") }
    }
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.zouriel.terminal_launcher"
        minSdk = 26
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["aslSpecialUseSubtype"] = "Keeps the user's open terminal sessions (shells, ssh) running, like a terminal emulator"
    }

    signingConfigs {
        create("release") {
            if (releaseKeyFile.exists()) {
                storeFile = file(releaseKey.getProperty("storeFile"))
                storePassword = releaseKey.getProperty("storePassword")
                keyAlias = releaseKey.getProperty("keyAlias")
                keyPassword = releaseKey.getProperty("keyPassword")
            }
        }
    }

    // Compress native libraries inside the APK so the arm64 build fits Telegram's
    // 20 MB file limit (it is sideloaded, not installed from the Play Store).
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // Libraries that come ready-made for every ABI (text recognition, pdfium): only
            // those of the platforms being built (flutter build apk --target-platform ...).
            val abis = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x86" to "x86", "android-x64" to "x86_64")
            val wanted = (project.findProperty("target-platform") as String?)?.split(',')?.mapNotNull { abis[it.trim()] }.orEmpty()
            if (wanted.isNotEmpty()) for (abi in abis.values - wanted.toSet()) excludes += "lib/$abi/**"
        }
    }

    buildTypes {
        release {
            if (!releaseKeyFile.exists()) {
                throw GradleException("Missing ${releaseKeyFile.path}: release builds need the private signing key")
            }
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation(project(":asl_core"))
    implementation(project(":asl_phone"))
    testImplementation("junit:junit:4.13.2")
    // Android's org.json is a stub in JVM unit tests; the real one for tests.
    testImplementation("org.json:json:20250517")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.swiperefreshlayout:swiperefreshlayout:1.1.0")
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("androidx.recyclerview:recyclerview:1.3.2")
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    implementation("androidx.activity:activity-ktx:1.9.3")
    implementation("com.google.android.material:material:1.12.0")
    // The image task's full-screen camera (CameraTask.kt).
    implementation("androidx.camera:camera-core:1.6.2")
    implementation("androidx.camera:camera-camera2:1.6.2")
    implementation("androidx.camera:camera-lifecycle:1.6.2")
    implementation("androidx.camera:camera-view:1.6.2")
    // `phone show` videos: local files and streams (HLS, DASH, merged video + audio).
    implementation("androidx.media3:media3-exoplayer:1.9.2")
    implementation("androidx.media3:media3-exoplayer-hls:1.9.2")
    implementation("androidx.media3:media3-exoplayer-dash:1.9.2")
    implementation("androidx.media3:media3-datasource:1.9.2")
    // Text recognition for `phone screen labels` where the accessibility tree is silent
    // (games, canvases): the bundled Latin model, on the phone, no Play Services.
    implementation("com.google.mlkit:text-recognition:16.0.1")
}

flutter {
    source = "../.."
}
