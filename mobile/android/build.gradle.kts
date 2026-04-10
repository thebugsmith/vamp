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
subprojects {
    if (name != "app") {
        afterEvaluate {
            plugins.withId("com.android.library") {
                val androidExt = extensions.findByName("android") ?: return@withId
                val getCompileSdk = androidExt.javaClass.methods.firstOrNull {
                    it.name == "getCompileSdk" && it.parameterCount == 0
                }
                val current = (getCompileSdk?.invoke(androidExt) as? Int) ?: 0
                if (current < 36) {
                    val setCompileSdk = androidExt.javaClass.methods.firstOrNull {
                        it.name == "setCompileSdk" &&
                            it.parameterCount == 1 &&
                            (it.parameterTypes[0] == Int::class.javaPrimitiveType ||
                                it.parameterTypes[0] == Int::class.javaObjectType)
                    }
                    if (setCompileSdk != null) {
                        setCompileSdk.invoke(androidExt, 36)
                    } else {
                        val setCompileSdkVersion = androidExt.javaClass.methods.firstOrNull {
                            it.name == "setCompileSdkVersion" &&
                                it.parameterCount == 1 &&
                                it.parameterTypes[0] == Int::class.javaPrimitiveType
                        }
                        setCompileSdkVersion?.invoke(androidExt, 36)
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
