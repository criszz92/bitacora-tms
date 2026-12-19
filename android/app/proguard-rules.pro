# ==============================================================================
# HEIRLOG TMS (cl.heirlog.tms) — Reglas R8 / ProGuard (B09A / SEC-014 / PRF-028)
# ==============================================================================

# Aplicación principal y Flutter embedding
-keep class cl.heirlog.tms.** { *; }
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugins.GeneratedPluginRegistrant { *; }

# Flutter Background Service — evitar que R8 elimine el entry point del isolate
-keep class id.flutter.flutter_background_service.** { *; }
-keep class id.flutter.flutter_background_service.BackgroundService { *; }

# Geolocator & Google Play Services Location
-keep class com.baseflow.geolocator.** { *; }
-keep class com.google.android.gms.location.** { *; }

# SharedPreferences, PackageInfo & WakelockPlus
-keep class io.flutter.plugins.sharedpreferences.** { *; }
-keep class dev.fluttercommunity.plus.packageinfo.** { *; }
-keep class dev.fluttercommunity.plus.wakelock.** { *; }

# Firebase (Core, Auth, Firestore, Messaging, Storage — incluyendo isolate en segundo plano)
-keep class com.google.firebase.** { *; }
-keep class io.flutter.plugins.firebase.** { *; }
-keepclassmembers class * extends com.google.protobuf.GeneratedMessageLite { *; }

# Flutter Local Notifications
-keep class com.dexterous.** { *; }

# MapLibre GL
-keep class org.maplibre.** { *; }
-dontwarn org.maplibre.**

# OTA Update plugin, FileProvider y validación SHA-256 (Apache Commons Codec)
-keep class sk.fourq.otaupdate.** { *; }
-keep class androidx.core.content.FileProvider { *; }
-keep class org.apache.commons.codec.** { *; }
-dontwarn org.apache.commons.codec.**

# OkHttp / Okio
-keep class okhttp3.** { *; }
-keep interface okhttp3.** { *; }
-dontwarn okhttp3.**
-dontwarn okio.**
-dontwarn javax.annotation.**
-dontwarn org.codehaus.mojo.animal_sniffer.**

# Gson / serialización JSON segura con R8
-keep class com.google.gson.** { *; }
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keepclassmembers class * {
    @com.google.gson.annotations.SerializedName <fields>;
}

# Preservar atributos necesarios para reflexión en Flutter / Firebase / Gson
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses
-keepattributes EnclosingMethod
-keepattributes Exceptions

# Flutter Play Store deferred components (no usados en APK standalone)
-dontwarn com.google.android.play.core.**
