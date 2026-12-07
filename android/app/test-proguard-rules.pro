# Compile-time-only annotations in AndroidX Test do not execute on Android.
-dontwarn com.google.errorprone.annotations.**
-keep class androidx.test.** { *; }
-keep class org.junit.** { *; }
-keep class org.hamcrest.** { *; }
-keep class io.mamahuhu.ion.android.** { *; }
