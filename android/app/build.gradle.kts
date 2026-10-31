import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 讀取簽章設定。**金鑰與密碼必須放在專案之外**（見 RULES.md）：
// 預設 %USERPROFILE%/keys/novel-reader/key.properties，
// 也可用環境變數 NOVEL_KEYSTORE_PROPERTIES 指定。
// 專案資料夾被備份／同步／分享時就不會連帶洩漏 release 私鑰。
val keystoreProperties = Properties()
val keystorePropsPath = System.getenv("NOVEL_KEYSTORE_PROPERTIES")
    ?: (System.getProperty("user.home") + "/keys/novel-reader/key.properties")
val keystorePropertiesFile = file(keystorePropsPath)
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.novellab.novel_reader"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // 核心程式庫去糖化（flutter_local_notifications 需要）
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.novellab.novel_reader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // 正式 release 簽章：減少手機安裝時的誤報，且更新可用同一身份覆蓋安裝。
            // 找不到金鑰就讓建置失敗 —— 絕不可用公開的 debug 金鑰簽 release APK
            // （那會讓任何人用同一把公開私鑰簽出「同簽章」的替代檔）。
            if (!keystorePropertiesFile.exists()) {
                throw GradleException(
                    "找不到 release 簽章設定：$keystorePropsPath\n" +
                        "請把 key.properties 放在專案之外（見 RULES.md）後再建置。"
                )
            }
            signingConfig = signingConfigs.getByName("release")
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

dependencies {
    // 核心程式庫去糖化（flutter_local_notifications 需要）
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}
