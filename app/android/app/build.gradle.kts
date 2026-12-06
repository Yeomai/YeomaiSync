plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val androidCiKeystorePath = System.getenv("ANDROID_KEYSTORE_PATH")

android {
    namespace = "site.yeomai.yeomai_sync"
    // API 37 is installed as android-37.0, which CargoKit in
    // irondash_engine_context 0.5.5 cannot parse. Keep Flutter's API 36 baseline.
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "site.yeomai.yeomai_sync"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (androidCiKeystorePath != null) {
            create("ci") {
                storeFile = file(androidCiKeystorePath)
                storePassword = "androidtest123"
                keyAlias = "androidtest"
                keyPassword = "androidtest123"
                storeType = "PKCS12"
            }
        }
    }

    buildTypes {
        release {
            // CI uses a persistent test-signing key. Local builds keep the debug fallback.
            signingConfig =
                if (androidCiKeystorePath != null) {
                    signingConfigs.getByName("ci")
                } else {
                    signingConfigs.getByName("debug")
                }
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
