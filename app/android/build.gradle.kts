allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

// flutter_midi_engine 0.1.5 assumes AGP 9's built-in Kotlin and therefore only
// applies 'kotlin-android' itself on AGP < 9. This project opts out of built-in
// Kotlin (android.builtInKotlin=false, which Flutter's Gradle plugin still needs
// next to android.newDsl=false), so without this the plugin's `kotlin {}` block
// fails with "Could not find method kotlin()". Drop this once the package (or
// our AGP configuration) moves fully to built-in Kotlin.
subprojects {
    if (name == "flutter_midi_engine") {
        pluginManager.apply("org.jetbrains.kotlin.android")
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
