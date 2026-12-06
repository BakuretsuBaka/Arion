# Flutter's release builds shrink and rename code (R8). youtubedl-android
# unpacks Python and reads JSON through classes that must keep their names,
# otherwise yt-dlp fails to start on the phone.
-keep class com.yausername.** { *; }
-keep class com.fasterxml.jackson.** { *; }
-keep class org.apache.commons.compress.** { *; }
-keep class org.apache.commons.io.** { *; }
-keepattributes *Annotation*, Signature, InnerClasses, EnclosingMethod
-dontwarn com.fasterxml.jackson.**
-dontwarn org.apache.commons.compress.**
-dontwarn org.apache.commons.io.**
-dontwarn java.beans.**
-dontwarn javax.lang.model.**
