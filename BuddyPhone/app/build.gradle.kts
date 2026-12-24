import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}
// The signing password lives in keystore.properties, which is never committed.
val keystore = Properties().apply {
    rootProject.file("keystore.properties").takeIf { it.exists() }?.inputStream()?.use { load(it) }
}

android {
    namespace = "com.buddy.phone"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.buddy.phone"
        minSdk = 26
        targetSdk = 35
        versionCode = 9
        versionName = "1.8"
    }
    // Its own key (kept in this folder) so future updates install over the old app.
    signingConfigs { create("buddy") { storeFile = rootProject.file("buddy-release.jks"); storePassword = keystore.getProperty("storePassword"); keyAlias = keystore.getProperty("keyAlias"); keyPassword = keystore.getProperty("keyPassword") } }
    buildTypes { release { isMinifyEnabled = false; signingConfig = signingConfigs.getByName("buddy") } }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}
