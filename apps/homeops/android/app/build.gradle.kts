import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (task 3.5): if android/key.properties exists (git-ignored,
// never committed) use it; otherwise fall back to the debug key so
// `flutter build apk --release` still works for CI flips/devices you own.
// key.properties keys: storePassword, keyPassword, keyAlias, storeFile
// (storeFile may be relative to the android/ directory).
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasKeystore = keystorePropertiesFile.exists()
if (hasKeystore) {
    keystoreProperties.load(keystorePropertiesFile.inputStream())
}

android {
    namespace = "app.homeops.homeops"
    // flutter_local_notifications requires compileSdk >= 37 (its AAR metadata
    // check fails the release build otherwise). targetSdk stays at Flutter's.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // Required by flutter_local_notifications (scheduled notifications
        // use java.time APIs backported via desugaring).
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.homeops.homeops"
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

    signingConfigs {
        if (hasKeystore) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Signed with android/key.properties when present (see above);
            // debug-signed fallback keeps CI/dev builds working.
            signingConfig = signingConfigs.getByName(if (hasKeystore) "release" else "debug")
        }
    }
}

dependencies {
    // Embedded Tailscale node built by `gomobile bind` (see native/homeops-net).
    // Optional: without it the app builds and the tunnel reports unavailable.
    val homeopsnet = file("libs/homeopsnet.aar")
    if (homeopsnet.exists()) implementation(files(homeopsnet))
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
