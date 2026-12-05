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
    afterEvaluate {
        if (plugins.hasPlugin("com.android.library")) {
            extensions.configure<com.android.build.gradle.LibraryExtension>("android") {
                if ((compileSdk ?: 0) < 35) {
                    compileSdk = 36
                }
            }
            if (project.name == "tflite_flutter") {
                tasks.withType(org.jetbrains.kotlin.gradle.tasks.KotlinCompile::class.java)
                    .configureEach {
                        compilerOptions {
                            jvmTarget.set(
                                org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
                            )
                        }
                    }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
