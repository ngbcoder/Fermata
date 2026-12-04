pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // 9.3.2, not the 9.3.1 Flutter 3.50.1's template ships: lint in 9.3.0/9.3.1
    // calls `java.util.List.removeLast()` from its bundled intellij-core, an API
    // that only exists on JDK 21+, so `lintVitalAnalyzeRelease` dies with a
    // NoSuchMethodError on the JDK 17 both CI jobs use. It never reproduces on a
    // developer machine running a newer JDK, which is why this surfaced only in
    // the release workflow. Fixed upstream in 9.3.2 (Google issue 522845800).
    id("com.android.application") version "9.3.2" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")
