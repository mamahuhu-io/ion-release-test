plugins {
    id("com.android.application") version "8.12.1" apply false
    id("com.android.library") version "8.12.1" apply false
    id("org.jetbrains.kotlin.android") version "2.2.0" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.0" apply false
}

val ktfmt by
    configurations.creating {
        attributes {
            attribute(
                org.gradle.api.attributes.java.TargetJvmEnvironment
                    .TARGET_JVM_ENVIRONMENT_ATTRIBUTE,
                objects.named(org.gradle.api.attributes.java.TargetJvmEnvironment.STANDARD_JVM),
            )
        }
    }

dependencies { ktfmt("com.facebook:ktfmt:0.54") }

tasks.register<JavaExec>("formatKotlin") {
    classpath = ktfmt
    mainClass.set("com.facebook.ktfmt.cli.Main")
    args("--kotlinlang-style")
    args(
        fileTree(rootDir) {
                include("**/*.kt", "**/*.kts")
                exclude("**/build/**", "**/.gradle/**")
            }
            .files
            .map { it.absolutePath }
    )
}
