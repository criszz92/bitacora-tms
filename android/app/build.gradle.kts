import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

val isReleaseTaskRequested = gradle.startParameter.taskNames.any { task ->
    task.contains("Release", ignoreCase = true) || task.contains("bundle", ignoreCase = true)
}

if (isReleaseTaskRequested) {
    if (!hasReleaseKeystore) {
        throw GradleException(
            "Falta android/key.properties para compilar en modo release (SEC-014). " +
                "Copia android/key.properties.example a android/key.properties, genera tu keystore " +
                "fuera del repositorio con keytool y configura storeFile, storePassword, keyAlias y keyPassword. " +
                "Para desarrollo local ejecuta compilaciones debug."
        )
    }
    val requiredKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
    val missingKeys = requiredKeys.filter { keystoreProperties.getProperty(it).isNullOrBlank() }
    if (missingKeys.isNotEmpty()) {
        throw GradleException(
            "android/key.properties está incompleto. Faltan las claves obligatorias: ${missingKeys.joinToString(", ")}."
        )
    }
    val resolvedStoreFile = file(keystoreProperties.getProperty("storeFile").trim())
    if (!resolvedStoreFile.exists()) {
        throw GradleException(
            "No se encontró el archivo keystore indicado en android/key.properties: ${resolvedStoreFile.path}"
        )
    }
}

android {
    namespace = "cl.heirlog.tms"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "cl.heirlog.tms"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKeystore) {
                val storeFilePath = keystoreProperties.getProperty("storeFile")?.trim().orEmpty()
                val alias = keystoreProperties.getProperty("keyAlias")?.trim().orEmpty()
                val storePass = keystoreProperties.getProperty("storePassword")?.trim().orEmpty()
                val keyPass = keystoreProperties.getProperty("keyPassword")?.trim().orEmpty()
                if (storeFilePath.isNotEmpty() && alias.isNotEmpty() && storePass.isNotEmpty() && keyPass.isNotEmpty()) {
                    storeFile = file(storeFilePath)
                    keyAlias = alias
                    storePassword = storePass
                    keyPassword = keyPass
                }
            }
        }
    }

    buildTypes {
        release {
            // Ofuscación R8 + reducción de recursos (res/raw/keep.xml protege bitacora_alert.wav)
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // Nunca firmar release con clave de debug (SEC-014)
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
