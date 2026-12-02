import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 正式签名配置：密码与 keystore 路径放在 android/key.properties，
// 该文件与 *.jks 都在 .gitignore 里 —— 私钥永远不进仓库。
// 没有这个文件时（新克隆、CI）回落到 debug 签名，保证 `flutter build apk` 仍能跑通。
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) {
        FileInputStream(keystorePropertiesFile).use { load(it) }
    }
}

android {
    namespace = "com.ultratrial.aowu"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.ultratrial.aowu"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // minSdk 下限设为 23（Android 6.0）：
        // · 运行时权限模型（requestPermissions）从 23 才可用，BLE 扫描在 23–30 上
        //   强制走位置权限，低于 23 无法在运行时申请，只能装完就在设置里手动开；
        // · 蓝牙低功耗广播扫描的稳定行为也以 23 为界。
        // 用 if 而不是直接写 23：Flutter SDK 自身可能已经把下限抬得更高，
        // 直接赋值会把下限「改低」，反而与 flutter.minSdkVersion 的约定不一致。
        minSdk = if (flutter.minSdkVersion < 23) 23 else flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                // storeFile 相对 app 模块目录（android/app/），与 key.properties 里的写法一致。
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // 有 key.properties 就用正式签名；没有则退回 debug，
            // 避免「别人拉下仓库却因为缺私钥连构建都跑不起来」。
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
