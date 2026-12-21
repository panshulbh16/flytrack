import java.util.Properties

// Release signing and version (docs/ACCOUNTS_RELEASE_SPEC.md C.2). Names only; values never go in git.
// android/local.properties (gitignored) or environment variables (CI: .github/workflows/android-play-internal.yml),
// local.properties first:
//   ANDROID_KEYSTORE_PATH=/absolute/path/to/upload.jks   (without it :app:bundleRelease builds UNSIGNED)
//   ANDROID_KEYSTORE_PASSWORD=...
//   ANDROID_KEY_ALIAS=upload
//   ANDROID_KEY_PASSWORD=...
//   ANDROID_VERSION_CODE=42         (CI: the run number + 8; phone codes stay below 100001, see :wear)
//   ANDROID_VERSION_NAME=0.1.0
// plus the existing SUPABASE_URL, SUPABASE_ANON_KEY, GOOGLE_WEB_CLIENT_ID.

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.ksp)
    alias(libs.plugins.hilt)
    alias(libs.plugins.google.services) apply false
}

// Firebase config is not committed. Without it the app still builds; push is simply disabled at runtime.
if (file("google-services.json").exists()) {
    apply(plugin = libs.plugins.google.services.get().pluginId)
}

// Keys live in android/local.properties (never committed) or in environment variables (CI).
val localProps = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
fun secret(name: String): String = (localProps.getProperty(name) ?: System.getenv(name) ?: "").trim()
fun quoted(value: String): String = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

val releaseStore = secret("ANDROID_KEYSTORE_PATH")

android {
    namespace = "app.flytrack"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        applicationId = "com.flightnudge.app"
        minSdk = 26
        targetSdk = 36
        versionCode = secret("ANDROID_VERSION_CODE").toIntOrNull() ?: 1
        versionName = secret("ANDROID_VERSION_NAME").ifEmpty { "0.1.0" }
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        buildConfigField("String", "SUPABASE_URL", quoted(secret("SUPABASE_URL")))
        buildConfigField("String", "SUPABASE_ANON_KEY", quoted(secret("SUPABASE_ANON_KEY")))
        buildConfigField("String", "GOOGLE_WEB_CLIENT_ID", quoted(secret("GOOGLE_WEB_CLIENT_ID")))
        // Public page of shared flights; the token is appended as "#<token>". Not a secret.
        buildConfigField("String", "SHARE_BASE_URL", quoted(secret("SHARE_BASE_URL").ifEmpty { "https://flightnudge.com/f/" }))
        buildConfigField("boolean", "PLAY_BILLING_ENABLED", "true")
    }

    // Upload-key signing only when the keystore is set. Otherwise release stays unsigned and debug uses the debug key.
    signingConfigs {
        if (releaseStore.isNotEmpty()) {
            create("release") {
                storeFile = file(releaseStore)
                storePassword = secret("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = secret("ANDROID_KEY_ALIAS")
                keyPassword = secret("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        // Gmail import needs Google's restricted-scope verification: off in release until it passes.
        debug {
            buildConfigField("boolean", "GMAIL_IMPORT_ENABLED", "true")
        }
        // Emulator-only rehearsal. Never reads production keys from local.properties/environment.
        create("localStaging") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".localstaging"
            versionNameSuffix = "-local"
            matchingFallbacks += listOf("debug")
            buildConfigField("String", "SUPABASE_URL", quoted("http://127.0.0.1:54391"))
            buildConfigField("String", "SUPABASE_ANON_KEY", quoted("local-staging-anon"))
            buildConfigField("String", "SHARE_BASE_URL", quoted("http://127.0.0.1:54391/f/"))
            buildConfigField("String", "GOOGLE_WEB_CLIENT_ID", quoted(""))
            buildConfigField("boolean", "PLAY_BILLING_ENABLED", "false")
            buildConfigField("boolean", "GMAIL_IMPORT_ENABLED", "false")
        }
        release {
            // Free launch. Keep the release manifest overlay in sync with this flag.
            buildConfigField("boolean", "PLAY_BILLING_ENABLED", "false")
            buildConfigField("boolean", "GMAIL_IMPORT_ENABLED", "false")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (releaseStore.isNotEmpty()) signingConfig = signingConfigs.getByName("release")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // Screenshot previews (app.flytrack.preview) run Compose on Robolectric and need the merged resources.
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }

    // MigrationTestHelper reads Room's exported schemas from the test APK's assets.
    // Opt-in installed-app Auth instrumentation; default device tests still target debug.
    if (providers.gradleProperty("flytrack.localAuthInstrumentation").orNull == "true") {
        testBuildType = "localStaging"
    }
    sourceSets {
        getByName("main").assets.srcDir("$projectDir/../../data/travel")
        getByName("androidTest").assets.srcDir("$projectDir/schemas")
        if (testBuildType == "localStaging") {
            getByName("androidTest").kotlin.srcDir("src/localAuthAndroidTest/kotlin")
        }
    }
}

ksp {
    arg("room.schemaLocation", "$projectDir/schemas")
    arg("room.generateKotlin", "true")
}

dependencies {
    coreLibraryDesugaring(libs.desugar.jdk.libs)

    implementation(libs.androidx.browser)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.process)
    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.datastore.preferences)

    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.compose.material3)
    debugImplementation(libs.compose.ui.tooling)

    implementation(libs.room.runtime)
    implementation(libs.room.ktx)
    ksp(libs.room.compiler)

    implementation(libs.work.runtime.ktx)

    implementation(libs.hilt.android)
    ksp(libs.hilt.compiler)
    // Hilt inherits KSP dependencies. Keep its metadata reader aligned with the Kotlin compiler.
    constraints {
        add("ksp", libs.kotlin.metadata.jvm)
    }
    implementation(libs.hilt.work)
    ksp(libs.hilt.androidx.compiler)
    implementation(libs.hilt.navigation.compose)

    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.coroutines.play.services)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.datetime)

    implementation(libs.ktor.client.okhttp)
    implementation(platform(libs.supabase.bom))
    implementation(libs.supabase.auth)
    implementation(libs.supabase.postgrest)
    implementation(libs.supabase.functions)

    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)

    implementation(libs.maplibre)

    implementation(libs.androidx.credentials)
    implementation(libs.androidx.credentials.play)
    implementation(libs.googleid)
    implementation(libs.play.services.auth)

    implementation(libs.mlkit.text.recognition)
    implementation(libs.play.services.code.scanner)
    implementation(libs.play.billing)
    implementation(libs.glance.appwidget)
    implementation(libs.glance.material3)
    // P3 B9: publishes /next_flight to the Wear OS app over the Data Layer.
    implementation(libs.play.services.wearable)

    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.turbine)
    testImplementation(libs.ktor.client.mock)
    testImplementation(libs.room.testing)
    // Screenshot previews of the real screens on the JVM (app.flytrack.preview.ScreenPreviewTest).
    testImplementation(platform(libs.compose.bom))
    testImplementation(libs.compose.ui.test.junit4)
    testImplementation(libs.robolectric)
    testImplementation(libs.roborazzi)
    testImplementation(libs.roborazzi.compose)
    testImplementation(libs.roborazzi.junit.rule)
    testImplementation(libs.mockito.core)
    debugImplementation(libs.compose.ui.test.manifest)

    androidTestImplementation(libs.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.room.testing)
}
