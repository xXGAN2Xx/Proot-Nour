import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    kotlin("jvm") version "2.5.0"
    id("com.gradleup.shadow") version "9.6.1"
    application
}

repositories {
    mavenCentral()
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_1_8)
        freeCompilerArgs.add("-Xjdk-release=1.8")
    }
}

tasks.withType<JavaCompile>().configureEach {
    options.release.set(8)
}

application {
    mainClass.set("MainKt")
}

tasks.shadowJar {
    // Outputs build/libs/PteroVM-1.0.0-all.jar containing kotlin-stdlib and transitive deps.
    // To omit the "-all" suffix instead, set archiveClassifier.set("") and tasks.jar { archiveClassifier.set("thin") }.
    archiveClassifier.set("all")
}

tasks.build {
    dependsOn(tasks.shadowJar)
}
