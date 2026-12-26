plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

fun configValue(name: String): String {
    val raw = providers.gradleProperty(name).orNull ?: ""
    require(raw.length <= 512 && raw.none { it == '"' || it == '\\' || it == '\n' || it == '\r' })
    return "\"$raw\""
}

android {
    namespace = "com.thinkframe.mobile"
    compileSdk = 35
    defaultConfig {
        applicationId = "com.thinkframe.mobile"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
        buildConfigField("String", "ORCID", configValue("thinkframeOrcid"))
        buildConfigField("String", "HYBRID_RECOVERY", configValue("thinkframeHybridRecovery"))
        buildConfigField("String", "BROWSER_ORIGIN", configValue("thinkframeBrowserOrigin"))
        buildConfigField("String", "API_ORIGIN", configValue("thinkframeApiOrigin"))
        buildConfigField("String", "SUPABASE_ORIGIN", configValue("thinkframeSupabaseOrigin"))
        buildConfigField("String", "SUPABASE_PUBLIC_KEY", configValue("thinkframeSupabasePublicKey"))
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2025.04.01"))
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
}
