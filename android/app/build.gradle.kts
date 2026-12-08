import java.security.MessageDigest
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "io.mamahuhu.ion.android"
    compileSdk = 36
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "io.mamahuhu.ion.android"
        minSdk = 28
        targetSdk = 36
        ndk {
            abiFilters +=
                (providers.gradleProperty("ionAbis").orNull ?: "arm64-v8a,x86_64").split(",")
        }
        versionCode = providers.gradleProperty("ionVersionCode").orNull?.toInt() ?: 4
        versionName = providers.gradleProperty("ionVersionName").orNull ?: "1.4.3"
        require(versionCode in 1..2100000000) { "Invalid Android version code" }
        require(
            Regex("(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)").matches(versionName!!)
        ) {
            "Use a canonical X.Y.Z Android version name"
        }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        if (providers.gradleProperty("ionTestBuildType").orNull == "qa") {
            testInstrumentationRunnerArguments["notClass"] =
                "io.mamahuhu.ion.android.UiNavigationTest"
        }
        testProguardFiles("test-proguard-rules.pro")
    }
    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-dev"
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
        create("qa") {
            initWith(getByName("release"))
            applicationIdSuffix = ".qa"
            versionNameSuffix = "-qa"
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }
    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    bundle { language { enableSplit = false } }
    testBuildType = providers.gradleProperty("ionTestBuildType").orNull ?: "debug"
    buildFeatures {
        compose = true
        buildConfig = true
    }
    packaging {
        resources.merges +=
            setOf(
                "META-INF/LICENSE.md",
                "META-INF/NOTICE.md",
                "META-INF/LICENSE",
                "META-INF/NOTICE",
            )
        resources.excludes +=
            setOf("META-INF/versions/9/OSGI-INF/MANIFEST.MF", "META-INF/DEPENDENCIES")
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    implementation(project(":terminal"))
    implementation(project(":data"))
    implementation(project(":platform"))
    implementation(platform("androidx.compose:compose-bom:2025.08.00"))
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.9.2")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.9.2")
    implementation("androidx.fragment:fragment-ktx:1.8.8")
    androidTestImplementation("com.squareup.okhttp3:okhttp:4.12.0")
    androidTestImplementation(platform("androidx.compose:compose-bom:2025.08.00"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.espresso:espresso-core:3.6.1")
    androidTestImplementation("androidx.test:core-ktx:1.6.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

val copyVaultVector by
    tasks.registering(Copy::class) {
        from(rootDir.parentFile.resolve("test/macos/ssh-vault-v1-vector.json"))
        from(rootDir.parentFile.resolve(".build/android/qa-services")) {
            include("tls-cert.der", "ssh-test-*.pem")
        }
        into(layout.buildDirectory.dir("generated/qa-assets"))
    }

android.sourceSets
    .getByName("androidTest")
    .assets
    .srcDir(layout.buildDirectory.dir("generated/qa-assets"))

tasks
    .matching { it.name.matches(Regex("pre(Debug|Release|Qa)AndroidTestBuild")) }
    .configureEach { dependsOn(copyVaultVector) }

val productionKeystore = providers.environmentVariable("ION_ANDROID_KEYSTORE").orNull

if (
    providers.gradleProperty("ionRequireReleaseSigning").orNull == "true" &&
        productionKeystore.isNullOrBlank()
) {
    throw GradleException("Release APK requires the existing production signing identity")
}

if (productionKeystore != null) {
    android.signingConfigs.create("production") {
        storeFile = file(productionKeystore)
        storePassword = providers.environmentVariable("ION_ANDROID_STORE_PASSWORD").get()
        keyAlias = providers.environmentVariable("ION_ANDROID_KEY_ALIAS").get()
        keyPassword = providers.environmentVariable("ION_ANDROID_KEY_PASSWORD").get()
    }
    android.buildTypes.getByName("release").signingConfig =
        android.signingConfigs.getByName("production")
}

val copyLicenses by
    tasks.registering(Copy::class) {
        from(rootDir.parentFile.resolve("LICENSE"))
        from(rootDir.parentFile.resolve("src/font/res/OFL.txt"))
        from(rootDir.parentFile.resolve("src/font/res/README.md")) { rename { "FONT-NOTICES.md" } }
        from(rootDir.parentFile.resolve("licenses")) {
            include("**/*")
            exclude("provenance.json")
        }
        into(layout.buildDirectory.dir("generated/license-assets/licenses"))
    }

android.sourceSets
    .getByName("main")
    .assets
    .srcDir(layout.buildDirectory.dir("generated/license-assets"))

tasks
    .matching { it.name.matches(Regex("pre(Debug|Release|Qa)Build")) }
    .configureEach { dependsOn(copyLicenses) }

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

val generateLocalizations by
    tasks.registering(Exec::class) {
        inputs.dir(rootDir.resolve("localization"))
        inputs.file(rootDir.resolve("scripts/generate-localizations.py"))
        outputs.dir(layout.buildDirectory.dir("generated/localization"))
        commandLine("python3", rootDir.resolve("scripts/generate-localizations.py").absolutePath)
    }

android.sourceSets
    .getByName("main")
    .res
    .srcDir(layout.buildDirectory.dir("generated/localization/res"))

android.sourceSets
    .getByName("main")
    .java
    .srcDir(layout.buildDirectory.dir("generated/localization/java"))

tasks.named("preBuild").configure { dependsOn(generateLocalizations) }

val runtimeNotices by
    tasks.registering {
        val destination = layout.buildDirectory.dir("generated/runtime-notices")
        outputs.dir(destination)
        outputs.upToDateWhen { false }
        doLast {
            val folder = destination.get().dir("licenses/android-runtime").asFile
            folder.mkdirs()
            val index = StringBuilder("Ion Android runtime dependencies\n\n")
            configurations
                .getByName("releaseRuntimeClasspath")
                .incoming
                .resolutionResult
                .allComponents
                .mapNotNull {
                    it.id as? org.gradle.api.artifacts.component.ModuleComponentIdentifier
                }
                .sortedBy { it.displayName }
                .forEach { id ->
                    index.append("${id.displayName}\n")
                    val cache =
                        gradle.gradleUserHomeDir.resolve(
                            "caches/modules-2/files-2.1/${id.group}/${id.module}/${id.version}"
                        )
                    cache
                        .walkTopDown()
                        .filter { it.isFile && it.extension in setOf("jar", "aar") }
                        .sortedBy { it.name }
                        .forEach { artifact ->
                            val sha =
                                MessageDigest.getInstance("SHA-256")
                                    .digest(artifact.readBytes())
                                    .joinToString("") { "%02x".format(it.toInt() and 255) }
                            index.append("  ${artifact.name} SHA-256 $sha\n")
                            ZipFile(artifact).use { zip ->
                                zip.entries()
                                    .asSequence()
                                    .filter {
                                        !it.isDirectory &&
                                            it.name.startsWith("META-INF/") &&
                                            Regex("(?i).*(license|notice|copying)[^/]*\\.(txt|md)$")
                                                .matches(it.name)
                                    }
                                    .forEach { entry ->
                                        val name =
                                            id.displayName.replace(':', '-') +
                                                "-" +
                                                entry.name.replace('/', '-')
                                        folder
                                            .resolve(name)
                                            .writeBytes(
                                                zip.getInputStream(entry).use { it.readBytes() }
                                            )
                                    }
                            }
                        }
                    index.append("\n")
                }
            folder.resolve("DEPENDENCIES.txt").writeText(index.toString())
        }
    }

android.sourceSets
    .getByName("main")
    .assets
    .srcDir(layout.buildDirectory.dir("generated/runtime-notices"))

tasks.named("preBuild").configure { dependsOn(runtimeNotices) }

val generateIonIcons by
    tasks.registering(Exec::class) {
        inputs.file(rootDir.parentFile.resolve("images/Ghostty.icon/Assets/ion-logo.svg"))
        inputs.file(rootDir.resolve("scripts/generate-icons.py"))
        outputs.dir(layout.buildDirectory.dir("generated/ion-icons"))
        commandLine("python3", rootDir.resolve("scripts/generate-icons.py").absolutePath)
    }

android.sourceSets
    .getByName("main")
    .res
    .srcDir(layout.buildDirectory.dir("generated/ion-icons/res"))

tasks.named("preBuild").configure { dependsOn(generateIonIcons) }
