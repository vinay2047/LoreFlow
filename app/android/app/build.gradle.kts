import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val privateKeyFile = rootProject.file("key.properties")
val privateKey = Properties().apply {
    if (privateKeyFile.isFile) privateKeyFile.inputStream().use(::load)
}

android {
    namespace = "io.loreflow.loreflow"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "io.loreflow.loreflow"
        minSdk = 31
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appLabel"] = "LoreFlow"
    }

    if (privateKeyFile.isFile) {
        signingConfigs.create("privateRelease") {
            storeFile = rootProject.file(privateKey.getProperty("storeFile"))
            storePassword = privateKey.getProperty("storePassword")
            keyAlias = privateKey.getProperty("keyAlias")
            keyPassword = privateKey.getProperty("keyPassword")
        }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".dev"
            manifestPlaceholders["appLabel"] = "LoreFlow Dev"
        }
        release {
            signingConfig = signingConfigs.findByName("privateRelease")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.media3:media3-exoplayer:1.10.1")
    implementation("androidx.media3:media3-session:1.10.1")
}

flutter {
    source = "../.."
}
