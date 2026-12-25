plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.gemmakitt.butler"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.gemmakitt.butler"
        // Black Shark 4 ships Android 11; LiteRT-LM and Portal need 10+.
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Sideload-only build; signed with the debug keys on purpose.
            signingConfig = signingConfigs.getByName("debug")
            // R8 chokes on MediaPipe's optional proto classes; skipping
            // minification costs ~40 MB of APK we don't need to pay.
            isMinifyEnabled = false
            isShrinkResources = false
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
    // Sherpa-ONNX streaming Zipformer STT (accurate, fast, ~70 MB INT8 on-device)
    implementation(files("libs/sherpa-onnx-2.0.4.aar"))
    // Vosk kept solely for the tiny 40 MB grammar-pinned "copilot" wake word.
    implementation("com.alphacephei:vosk-android:0.3.47")
    implementation("net.java.dev.jna:jna:5.13.0@aar")
    implementation("androidx.core:core-ktx:1.13.1")
}
