import java.util.Base64
import org.gradle.api.tasks.testing.logging.TestExceptionFormat

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The Android that the Kotlin tests (src/test) run on. Robolectric would fetch this jar itself while the tests run, past
// Gradle's retries and CI's cache. It has to be the one Robolectric's version has for the sdk that
// src/test/resources/robolectric.properties names: with another one, the tests fail and name the jar they want
val robolectricAndroid = configurations.create("robolectricAndroid") {
    isCanBeConsumed = false
    isTransitive = false
}

android {
    // The application id is permanent: docs/decisions/0001-android-application-id.md
    namespace = "link.passel.app"
    // flutter_local_notifications needs 37, above Flutter's default
    compileSdk = maxOf(flutter.compileSdkVersion, 37)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications needs Java 8+ APIs on older Android versions
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "link.passel.app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // The Firebase options, as the string resources the google-services plugin would write, so that
        // Firebase starts with the process and a push can wake an app that isn't running. They come from
        // the build's --dart-define values, the repository variables (decision 0014), so neither
        // google-services.json nor flutterfire's files are needed. Without them push is off.
        firebaseOptions()?.forEach { (name, value) -> resValue("string", name, value) }
    }

    buildFeatures {
        // AGP 9 turns resValue off by default
        resValues = true
    }

    testOptions {
        unitTests {
            // They run with the app's own manifest and resources, such as its FileProvider's
            isIncludeAndroidResources = true

            all { tests ->
                tests.inputs.files(robolectricAndroid)
                tests.jvmArgumentProviders.add(CommandLineArgumentProvider {
                    listOf("-Drobolectric.dependency.dir=${robolectricAndroid.singleFile.parent}")
                })
                // CI keeps only the log, not the report
                tests.testLogging.exceptionFormat = TestExceptionFormat.FULL
            }
        }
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.18.1") {
        // 165 MB of native libraries for Android's drawing and databases, which robolectric.properties does without
        exclude(module = "nativeruntime-dist-compat")
    }
    robolectricAndroid("org.robolectric:android-all-instrumented:16-robolectric-13921718-2-i7")
}

/**
 * The Firebase string resources from the build's `--dart-define` values, which Flutter hands Gradle as the
 * `dart-defines` property, each one base64; null when none is set. Some but not all of them fails the build,
 * since the app would then start Firebase with options that can't work.
 */
fun firebaseOptions(): Map<String, String>? {
    val defines = (project.findProperty("dart-defines") as String?)
        .orEmpty()
        .split(',')
        .filter { it.isNotEmpty() }
        .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
        .mapNotNull { define -> define.indexOf('=').takeIf { it > 0 }?.let { define.substring(0, it) to define.substring(it + 1) } }
        .toMap()

    // Each resource and the --dart-define it comes from
    val sources = mapOf(
        "google_app_id" to "PASSEL_FIREBASE_APP_ID",
        "google_api_key" to "PASSEL_FIREBASE_API_KEY",
        "gcm_defaultSenderId" to "PASSEL_FIREBASE_SENDER_ID",
        "project_id" to "PASSEL_FIREBASE_PROJECT_ID",
    )
    val resources = sources.mapValues { (_, define) -> defines[define]?.trim().orEmpty() }

    val missing = sources.filterKeys { resources[it].isNullOrEmpty() }.values
    if (missing.size == sources.size) return null

    require(missing.isEmpty()) {
        "Push needs all four PASSEL_FIREBASE_* values; not set: ${missing.joinToString()} (apps/mobile/README.md)"
    }

    return resources
}
