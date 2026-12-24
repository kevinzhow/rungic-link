import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// The Play upload key (https://docs.flutter.dev/deployment/android#configure-signing-in-gradle):
// android/key.properties (storePassword, keyPassword, keyAlias, storeFile), written only for a
// store build and never committed (android/.gitignore). Without it, release is signed with the
// debug key as before: installable for testing, not for a store.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}

android {
    namespace = "com.rungic.link"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.rungic.link"
        // RemoteSurface's floor (its android/app/build.gradle.kts at ef31d89): WinPR in
        // librdpbridge.so needs API 29.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // The remote desktop's native libraries (librdpbridge.so and what it needs) come from
    // RemoteSurface's native/build-android.sh, staged into src/main/jniLibs/<abi>/ by
    // tool/build-android.sh (gitignored). Packaged as RemoteSurface's app packages them: the
    // default jniLibs source set and AGP's default packaging, no extra settings.

    // Only the ABIs the build targets (flutter build --target-platform, handed to Gradle as
    // target-platform). Flutter's Gradle plugin resets abiFilters to all three of its ABIs, so
    // plugins' own libraries (libdartjni.so, libdatastore_shared_counter.so) still brought
    // armeabi-v7a and x86_64 into the arm64-only Play bundle (vc3), and Play would serve it to
    // devices where Flutter and librdpbridge.so are missing. The other ABIs stay out of the package.
    (project.findProperty("target-platform") as String?)?.let { platforms ->
        val targeted = platforms.split(",").map {
            when (it.trim()) {
                "android-arm" -> "armeabi-v7a"
                "android-arm64" -> "arm64-v8a"
                "android-x86" -> "x86"
                "android-x64" -> "x86_64"
                else -> error("unknown target platform: $it")
            }
        }
        packaging {
            jniLibs {
                excludes += listOf("armeabi-v7a", "arm64-v8a", "x86", "x86_64").filter { it !in targeted }.map { "**/$it/*.so" }
            }
        }
    }

    signingConfigs {
        if (!keystoreProperties.isEmpty) {
            create("upload") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                signingConfigs.getByName(if (keystoreProperties.isEmpty) "debug" else "upload")
            // R8 must keep what librdpbridge.so reaches by JNI name (RemoteSurface's rules).
            proguardFiles("proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // FileProvider for revealFile (androidx.core is already in the app through Flutter's embedding).
    implementation("androidx.core:core:1.13.1")
    // The phone's calls in Android's call system (TelecomCalls): self-managed calls through
    // CallsManager (https://developer.android.com/develop/connectivity/telecom/voip-app/telecom).
    implementation("androidx.core:core-telecom:1.1.0")
    // Dispatchers.Main for TelecomCalls' coroutines (core-telecom brings coroutines-core only).
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    // FCM (LinkPush): Firebase's own SDK through its BoM (https://firebase.google.com/docs/cloud-messaging/android/client).
    implementation(platform("com.google.firebase:firebase-bom:35.3.0"))
    implementation("com.google.firebase:firebase-messaging")
    testImplementation("junit:junit:4.13.2")
    // JSONObject for PushMessages on the JVM (android.jar's is a stub there).
    testImplementation("org.json:json:20240303")
}

flutter {
    source = "../.."
}
