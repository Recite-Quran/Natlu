# Flutter wrapper
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.**  { *; }
-keep class io.flutter.util.**  { *; }
-keep class io.flutter.view.**  { *; }
-keep class io.flutter.**  { *; }
-keep class io.flutter.plugins.**  { *; }

# Ignore Flutter's missing Play Core warnings
-dontwarn com.google.android.play.core.**

# Keep Flutter Embedding classes safe
-keep class io.flutter.embedding.** { *; }

# CRITICAL: Keep Sherpa-ONNX C++ JNI bindings safe from being deleted by R8
-keep class com.k2fsa.sherpa.** { *; }

# Flutter WebRTC
-keep class com.cloudwebrtc.webrtc.** { *; }
-keep class org.webrtc.** { *; }
-keep class org.jni_zero.** { *; }
-dontwarn org.jni_zero.JniZeroJni

# WorkManager (used by the Quran Lab SDK) creates these by reflection. Without
# their constructors the release app crashes at start.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class * extends androidx.work.InputMerger { <init>(); }
