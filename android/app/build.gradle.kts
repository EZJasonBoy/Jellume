import com.android.build.api.artifact.SingleArtifact
import java.io.OutputStream
import java.nio.ByteBuffer
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.Properties
import java.util.UUID

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningFile = rootProject.file("key.properties")
val releaseSigning = Properties().apply {
    if (releaseSigningFile.exists()) releaseSigningFile.inputStream().use { load(it) }
}
val unsignedRelease = providers.gradleProperty("unsignedRelease").orNull == "true"

android {
    namespace = "app.altriayu.jellume"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "app.altriayu.jellume"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "distribution"
    productFlavors {
        create("direct") {
            dimension = "distribution"
            // Keep the installed self-distributed app and its data updatable.
            resValue("string", "app_name", "Jellume")
        }
        create("play") {
            dimension = "distribution"
            applicationId = "app.altriayu.jellume.play"
            resValue("string", "app_name", "Jellume Play")
        }
    }

    signingConfigs {
        create("release") {
            if (listOf("storeFile","storePassword","keyAlias","keyPassword").all { !releaseSigning.getProperty(it).isNullOrBlank() }) {
                storeFile = rootProject.file(releaseSigning.getProperty("storeFile"))
                storePassword = releaseSigning.getProperty("storePassword")
                keyAlias = releaseSigning.getProperty("keyAlias")
                keyPassword = releaseSigning.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        matching { it.name == "debug" || it.name == "profile" }.configureEach {
            if (providers.gradleProperty("performanceTest").orNull == "true") {
                applicationIdSuffix = ".performance"
            }
        }
        release {
            signingConfig = if (unsignedRelease) null else signingConfigs.getByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

// Match "sentry debug-files proguard uuid mapping.txt" without a CLI, network
// access or an auth token on the build machine. Only the UUID ships in the APK.
abstract class SentryMappingId : DefaultTask() {
    @get:InputFile @get:PathSensitive(PathSensitivity.NONE)
    abstract val mapping: RegularFileProperty
    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @TaskAction
    fun generate() {
        // Sentry's rust-proguard uses UUIDv5 in the DNS namespace of guardsquare.com.
        val namespace = UUID.fromString("4f44f30f-24be-53d0-bab6-f47c7120ad6c")
        val digest = MessageDigest.getInstance("SHA-1")
        digest.update(ByteBuffer.allocate(16).putLong(namespace.mostSignificantBits)
            .putLong(namespace.leastSignificantBits).array())
        mapping.get().asFile.inputStream().use {
            it.copyTo(DigestOutputStream(OutputStream.nullOutputStream(), digest))
        }
        val bytes = ByteBuffer.wrap(digest.digest())
        val id = UUID((bytes.long and 0xffffffffffff0fffUL.toLong()) or 0x5000L,
            (bytes.long and 0x3fffffffffffffffL) or Long.MIN_VALUE)
        val file = assets.file("jellume-proguard.uuid").get().asFile
        file.parentFile.mkdirs()
        file.writeText(id.toString())
    }
}

androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        if (variant.isMinifyEnabled) {
            val mappingId = tasks.register<SentryMappingId>("write${variant.name.replaceFirstChar { it.uppercase() }}SentryMappingId") {
                mapping.set(variant.artifacts.get(SingleArtifact.OBFUSCATION_MAPPING_FILE))
            }
            variant.sources.assets?.addGeneratedSourceDirectory(mappingId, SentryMappingId::assets)
        }
        // Flutter adds multiple default ABI filters, and --target-platform only
        // limits its AOT output. Also exclude other ABIs from plugin JNI libs.
        // Scope this to release so debug/profile can still run on emulators.
        val requested = providers.gradleProperty("target-platform").orNull?.split(",").orEmpty()
        val abis = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
        if (requested.isNotEmpty()) {
            for ((platform, abi) in abis) {
                if (platform !in requested) variant.packaging.jniLibs.excludes.add("**/$abi/**")
            }
        }
    }
}

// Flutter's generated libapp.so can change while AGP's project JNI merge is
// incorrectly considered up-to-date (observed with Flutter 3.44 / AGP 9).
// Refresh this small merge on release/profile builds so an old Dart program cannot
// survive behind an updated APK versionCode. Keep Flutter's task dependencies.
tasks.configureEach {
    if (name.matches(Regex("merge.*(Release|Profile)JniLibFolders"))) {
        outputs.upToDateWhen { false }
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
    // The FFmpeg audio extension is built for this exact Media3 release.
    // Only the Dolby Vision player registers it. Keep a single playback clock.
    val media3 = "1.11.2"
    implementation("androidx.media3:media3-exoplayer:$media3")
    implementation("androidx.media3:media3-ui:$media3")
    implementation("io.put:media3-ffmpeg-decoder:${media3}+1")
    // File-only NDK bridge. Do not include sentry-android's automatic uploader.
    implementation("io.sentry:sentry-native-ndk:0.17.8")
}
