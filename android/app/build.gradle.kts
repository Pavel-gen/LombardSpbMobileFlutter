import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("com.google.gms.google-services")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Реквизиты подписи релиза — в android/key.properties (в .gitignore, в репозиторий
// не попадает). Если файла нет (CI без секретов, чужая машина) — релиз соберётся
// debug-ключом, как раньше, чтобы `flutter run --release` не падал.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// Название приложения под конкретный магазин. В карточке Google Play уже
// закрепилось короткое «Ломбард», а в RuStore публикуется полное юридическое
// название. Пакет, подпись и versionCode у обеих сборок одинаковые — магазины
// ведут нумерацию независимо друг от друга.
//
// Переключается переменной окружения, а не product flavor: flavor потянул бы
// за собой отдельные каталоги ресурсов, ключ `--flavor` во всех командах сборки
// и путаницу с google-services.json ради одной строки.
//
//   flutter build appbundle --release                        → «Ломбард» (Google Play)
//   LOMBARD_STORE=rustore flutter build appbundle --release  → полное название (RuStore)
val appLabel = when ((System.getenv("LOMBARD_STORE") ?: "gp").lowercase()) {
    "rs", "rustore" -> "Санкт-Петербургский городской ломбард"
    else            -> "Ломбард"
}

android {
    namespace = "best.app.lombardspb"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    // resValue из defaultConfig без этого флага не работает: в AGP 8 генерация
    // ресурсов из скрипта сборки выключена по умолчанию.
    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "best.app.lombardspb"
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

        // Подставляется в android:label манифеста. Через resValue, а не
        // manifestPlaceholders: строка попадает в обычный строковый ресурс,
        // который система читает как UTF-8, — с кириллицей это надёжнее.
        resValue("string", "app_name", appLabel)
    }

    signingConfigs {
        create("release") {
            val alias = keystoreProperties.getProperty("keyAlias")
            if (alias != null) {
                keyAlias = alias
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")?.let { file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // Подпись upload-ключом, если есть key.properties; иначе debug (см. выше).
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // R8/минификация включена → AGP кладёт mapping.txt в бандл (Play
            // сам его подхватывает — деобфускация крэшей). Keep-правила для
            // плагинов — в proguard-rules.pro. ОБЯЗАТЕЛЬНО проверить release-
            // сборку на устройстве: холодный старт + пуш на убитом приложении.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
