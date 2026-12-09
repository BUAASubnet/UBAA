import com.android.build.gradle.BaseExtension
import java.util.Properties
import org.gradle.api.artifacts.repositories.MavenArtifactRepository

allprojects {
    repositories {
        withType<MavenArtifactRepository>().configureEach {
            // Flutter 引擎由 SDK 仓库提供，避免 Central 限流中断后续仓库解析。
            if (url.host == "repo.maven.apache.org") {
                content { excludeGroup("io.flutter") }
            }
        }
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
val toolVersions = Properties().apply {
    rootProject.file("../../../scripts/tools/versions.env").inputStream().use { load(it) }
}

subprojects {
    afterEvaluate {
        // 所有 Android 插件共用已安装的 SDK，避免分别下载旧版平台和 NDK。
        extensions.findByType(BaseExtension::class.java)?.apply {
            compileSdkVersion("android-${toolVersions.getProperty("ANDROID_API")}")
            buildToolsVersion = toolVersions.getProperty("ANDROID_BUILD_TOOLS")
            ndkVersion = toolVersions.getProperty("ANDROID_NDK")
            externalNativeBuild.cmake.version = toolVersions.getProperty("ANDROID_CMAKE")
        }
    }
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
