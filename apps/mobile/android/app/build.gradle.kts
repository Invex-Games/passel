plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    // The application id is permanent: docs/decisions/0001-android-application-id.md
    namespace = "link.passel.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "link.passel.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The release key comes from the environment, which `dotnet atom BuildMobileRelease` and `PublishApk`
    // set: the keystore is never in the repository (apps/mobile/README.md). Without it a release build is
    // left unsigned, never signed with the debug key.
    val releaseKeystore = System.getenv("PASSEL_ANDROID_KEYSTORE")

    if (releaseKeystore != null) {
        signingConfigs {
            create("release") {
                storeFile = file(releaseKeystore)
                storePassword = System.getenv("PASSEL_ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("PASSEL_ANDROID_KEY_ALIAS")
                // One password for the keystore and the key, as a PKCS12 keystore has
                keyPassword = System.getenv("PASSEL_ANDROID_KEYSTORE_PASSWORD")
            }
        }

        buildTypes {
            getByName("release") {
                signingConfig = signingConfigs.getByName("release")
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
