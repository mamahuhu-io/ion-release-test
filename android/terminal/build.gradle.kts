plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "io.mamahuhu.ion.terminal"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
    defaultConfig {
        minSdk = 28
        ndk {
            abiFilters +=
                (providers.gradleProperty("ionAbis").orNull ?: "arm64-v8a,x86_64").split(",")
        }
        externalNativeBuild {
            cmake { arguments += "-DION_ROOT=${rootDir.parentFile.absolutePath}" }
        }
    }
    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

val copyTerminalFont by
    tasks.registering(Copy::class) {
        from(rootDir.parentFile.resolve("src/font/res/JetBrainsMonoNerdFont-Regular.ttf"))
        into(layout.buildDirectory.dir("generated/font-assets/fonts"))
    }

android.sourceSets
    .getByName("main")
    .assets
    .srcDir(layout.buildDirectory.dir("generated/font-assets"))

tasks.named("preBuild").configure { dependsOn(copyTerminalFont) }
