import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

val releaseStoreFile: String? =
    (keystoreProperties.getProperty("storeFile") ?: System.getenv("KOESTREAM_KEYSTORE_PATH"))
        ?.takeIf { it.isNotBlank() }
val releaseStorePassword: String? =
    (keystoreProperties.getProperty("storePassword") ?: System.getenv("KOESTREAM_KEYSTORE_PASSWORD"))
        ?.takeIf { it.isNotBlank() }
val releaseKeyAlias: String? =
    (keystoreProperties.getProperty("keyAlias") ?: System.getenv("KOESTREAM_KEY_ALIAS"))
        ?.takeIf { it.isNotBlank() }
val releaseKeyPassword: String? =
    (keystoreProperties.getProperty("keyPassword") ?: System.getenv("KOESTREAM_KEY_PASSWORD"))
        ?.takeIf { it.isNotBlank() }

val hasReleaseSigning =
    releaseStoreFile != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null

android {
    namespace = "com.koestream"
    compileSdk = flutter.compileSdkVersion ?: 35
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
        }
    }

    sourceSets {
        getByName("main").java.srcDirs("src/main/kotlin")
    }

    defaultConfig {
        applicationId = "com.koestream"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion ?: 35
        versionCode = flutter.versionCode ?: 1
        versionName = flutter.versionName ?: "1.0"

        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            excludes += setOf("**/libcnativeapi.so")
        }
    }
}

gradle.taskGraph.whenReady {
    val isReleaseTask = allTasks.any {
        it.name.contains("Release", ignoreCase = true) &&
            (it.name.contains("assemble", ignoreCase = true) ||
                it.name.contains("bundle", ignoreCase = true) ||
                it.name.contains("package", ignoreCase = true))
    }
    if (isReleaseTask && !hasReleaseSigning) {
        throw GradleException(
            "Android release signing is not configured. Create android/key.properties " +
                "(see android/key.properties.example) or set KOESTREAM_KEYSTORE_PATH, " +
                "KOESTREAM_KEYSTORE_PASSWORD, KOESTREAM_KEY_ALIAS, and KOESTREAM_KEY_PASSWORD."
        )
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("com.google.zxing:core:3.5.3")
}
