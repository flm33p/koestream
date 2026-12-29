# KoeStream R8 / ProGuard keep rules
# Keep JNI native bridge entrypoints, Android components, and Keystore helper
-keep class com.koestream.media.NativeMediaBridge { *; }
-keep class com.koestream.media.NativeMediaEngine { *; }
-keep class com.koestream.security.AndroidKeystoreHelper { *; }
-keep class com.koestream.server.StreamingForegroundService { *; }
-keep class com.koestream.MainActivity { *; }

# Keep ZXing QR decoder classes
-keep class com.google.zxing.** { *; }
-dontwarn com.google.zxing.**

# Flutter wrapper / embedding
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Flutter deferred components optional Play Core references (not used by KoeStream)
-dontwarn com.google.android.play.core.**
