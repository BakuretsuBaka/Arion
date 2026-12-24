import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing key: android/key.properties (local builds) or written by CI
// from repository secrets. Never commit the keystore or key.properties.
val keyProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val hasReleaseKey = keyProperties.getProperty("storeFile") != null

android {
    namespace = "io.github.bakuretsubaka.arion"
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.github.bakuretsubaka.arion"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        // The bundled Python must be extracted to disk to run.
        jniLibs {
            useLegacyPackaging = true
            // Flutter has no 32-bit x86 build, so youtubedl-android's x86 copy is dead weight.
            excludes += "lib/x86/**"
            // These are zip archives named .so, not ELF files: don't try to strip them.
            keepDebugSymbols += listOf("**/libpython.zip.so", "**/libffmpeg.zip.so")
        }
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    // Android's lint crashes on the camera plugin's Java (an error in lint
    // itself), which would stop the release build.
    lint {
        checkReleaseBuilds = false
    }

    buildTypes {
        release {
            // Without key.properties (e.g. `flutter run --release` on a dev
            // machine) the debug key is used; CI refuses to publish such builds.
            signingConfig = signingConfigs.getByName(if (hasReleaseKey) "release" else "debug")
            // Keeps youtubedl-android (yt-dlp) from being renamed by R8.
            proguardFiles("proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // yt-dlp + Python for YouTube Music / SoundCloud (github.com/JunkFood02/youtubedl-android)
    implementation("io.github.junkfood02.youtubedl-android:library:0.18.1")
}
