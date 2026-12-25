# Keep Flutter wrapper and plugin entry points.
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }

# Keep Firebase Messaging background/service classes.
-keep class com.google.firebase.messaging.** { *; }
-dontwarn com.google.firebase.**

# Keep Gson / flutter_local_notifications serialized models.
-keepattributes Signature
-keepattributes *Annotation*
-keep class com.dexterous.** { *; }
