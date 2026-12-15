plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.nanomolydev.vzor"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.nanomolydev.vzor"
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

    // Vzor's own key (GitHub secrets ANDROID_KEYSTORE_B64 / _PASSWORD, put in VZOR_KEYSTORE by the
    // builds): every release with the same key, so a new version installs over the old one. Before,
    // each build signed with a new debug key and Android refused the update.
    val vzorKeystore = System.getenv("VZOR_KEYSTORE")
    signingConfigs {
        if (vzorKeystore != null && file(vzorKeystore).exists()) {
            create("vzor") {
                storeFile = file(vzorKeystore)
                storeType = "pkcs12"
                storePassword = System.getenv("VZOR_KEYSTORE_PASSWORD")
                keyAlias = "vzor"
                keyPassword = System.getenv("VZOR_KEYSTORE_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Without the key (a build on a computer of one's own): the debug key, as before.
            signingConfig = signingConfigs.findByName("vzor") ?: signingConfigs.getByName("debug")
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
