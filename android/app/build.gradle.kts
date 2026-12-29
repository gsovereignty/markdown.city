plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

fun versionCodeFor(name: String): Int {
    val match = Regex("""^(\d+)\.(\d+)(?:\.(\d+))?""").find(name.trim().removePrefix("v")) ?: return 1
    val major = match.groupValues[1].toInt()
    val minor = match.groupValues[2].toInt()
    val patch = match.groupValues[3].toIntOrNull() ?: 0
    return major * 1_000_000 + minor * 10_000 + patch * 100
}

val appVersionName = providers.gradleProperty("versionName").orNull?.trim()?.takeIf { it.isNotEmpty() } ?: "0.2.0"
val appVersionCode = providers.gradleProperty("versionCode").orNull?.toIntOrNull() ?: versionCodeFor(appVersionName)

fun gitCommitHash(): String {
    val hex40 = Regex("^[0-9a-f]{40}$")
    val provided = listOf(
        providers.gradleProperty("gitCommit").orNull,
        System.getenv("MC_GIT_COMMIT"),
    ).mapNotNull { it?.trim() }.firstOrNull { it.isNotEmpty() }
    if (provided != null) return if (hex40.matches(provided)) provided else "unknown"
    val fromGit = try {
        val pb = ProcessBuilder("git", "rev-parse", "HEAD").directory(rootDir)
        pb.redirectErrorStream(true)
        val p = pb.start()
        val out = p.inputStream.bufferedReader().readText().trim()
        p.waitFor()
        out
    } catch (e: Exception) {
        null
    }
    return if (fromGit != null && hex40.matches(fromGit)) fromGit else "unknown"
}

val gitCommit = gitCommitHash()

android {
    namespace = "city.markdown"
    compileSdk = 36

    defaultConfig {
        applicationId = "city.markdown"
        minSdk = 26
        targetSdk = 36
        versionCode = appVersionCode
        versionName = appVersionName
        buildConfigField("String", "GIT_COMMIT", "\"$gitCommit\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        create("release") {
            storeFile = file("../keystore/markdowncity-release.jks")
            storePassword = System.getenv("MC_KEYSTORE_PASSWORD") ?: "markdowncity"
            keyAlias = "markdowncity"
            keyPassword = System.getenv("MC_KEY_PASSWORD") ?: "markdowncity"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
        debug {
            applicationIdSuffix = ".debug"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.05.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("fr.acinq.secp256k1:secp256k1-kmp-jni-android:0.26.0")
    implementation("com.google.zxing:core:3.5.3")
    implementation("androidx.camera:camera-core:1.4.1")
    implementation("androidx.camera:camera-camera2:1.4.1")
    implementation("androidx.camera:camera-lifecycle:1.4.1")
    implementation("androidx.camera:camera-view:1.4.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
    val testOsName = System.getProperty("os.name").lowercase()
    val secpJvmJni = when {
        testOsName.contains("linux") -> "secp256k1-kmp-jni-jvm-linux"
        testOsName.contains("win") -> "secp256k1-kmp-jni-jvm-mingw"
        else -> "secp256k1-kmp-jni-jvm-darwin"
    }
    testImplementation("fr.acinq.secp256k1:$secpJvmJni:0.26.0")

    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:core:1.6.1")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
    androidTestImplementation(platform("androidx.compose:compose-bom:2025.05.01"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    debugImplementation("androidx.compose.ui:ui-tooling")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
