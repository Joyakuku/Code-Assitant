plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "io.github.try2love.code_assistant"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    // Keep Flutter and tsnet on the same ABI, even for single-target debug builds.
    val targets = (project.findProperty("target-platform") as? String)
        ?.split(",") ?: listOf("android-arm64", "android-x64")
    val supported = targets.mapNotNull {
        when (it) {
            "android-arm64" -> "arm64-v8a"
            "android-x64" -> "x86_64"
            else -> null
        }
    }
    require(supported.isNotEmpty()) { "Code Assitant requires ARM64 or x86_64" }
    if (project.findProperty("split-per-abi") != "true") {
        buildTypes.configureEach {
            ndk.abiFilters.clear()
            ndk.abiFilters.addAll(supported)
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // Keep the installed test5 data directory and Android Keystore identity.
        applicationId = "io.github.try2love.code_assistant.preview"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

}

dependencies {
    implementation("androidx.core:core:1.13.1")
}

flutter {
    source = "../.."
}

// Prevent a successful build that would only fail at the first connection.
tasks.register("verifyPrivateNetwork") {
    doLast {
        for (abi in listOf("arm64-v8a", "x86_64")) {
            check(file("src/main/jniLibs/$abi/libbridge_tsnet.so").isFile) {
                "Run tool/build_tsnet.sh before building Code Assitant"
            }
        }
    }
}
tasks.named("preBuild").configure { dependsOn("verifyPrivateNetwork") }

// Copy only the pinned local renderer files from the isolated checkout.
val readingAssets = layout.buildDirectory.dir("generated/readingAssets")
val copyReadingAssets by tasks.registering(Sync::class) {
    into(readingAssets)
    from("../../../shared") {
        include("vendor/katex/katex.min.js", "vendor/katex/katex.min.css",
            "vendor/katex/fonts/*.woff2", "vendor/katex/LICENSE",
            "vendor/mermaid/mermaid.min.js", "vendor/mermaid/LICENSE",
            "mermaid-renderer.js", "mermaid-render-frame.js")
        into("reading")
    }
}
android.sourceSets["main"].assets.srcDir(readingAssets)
tasks.named("preBuild").configure { dependsOn(copyReadingAssets) }
