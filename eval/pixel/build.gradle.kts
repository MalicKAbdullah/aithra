plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// The runtime Aithra ships (android/app/build.gradle.kts), unless another is
// under test: -PliteRtLm=0.21.0.
val liteRtLm = providers.gradleProperty("liteRtLm").getOrElse("0.20.1")

android {
    namespace = "dev.abdullah.aithra.probe"
    compileSdk = 36
    defaultConfig {
        applicationId = "dev.abdullah.aithra.probe"
        minSdk = 31
        targetSdk = 36
        versionCode = 1
        versionName = liteRtLm
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies { implementation("com.google.ai.edge.litertlm:litertlm-android:$liteRtLm") }
