# Preserve JNI names and the reflective SSH/JCE factories actually supported by Ion.
-keepclasseswithmembernames,includedescriptorclasses class * { native <methods>; }
-keep class io.mamahuhu.ion.terminal.NativeTerminal { *; }
-keep class io.mamahuhu.ion.terminal.ProductNative { *; }
-keep,allowoptimization class net.schmizz.sshj.** { *; }
-keep,allowoptimization class org.bouncycastle.jce.provider.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.config.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.DH$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.RSA$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.DSA$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.EC$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.EdEC$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.X509$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.dh.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.rsa.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.dsa.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.ec.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.edec.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.x509.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.asymmetric.util.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.AES$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.ChaCha$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.ChaCha7539$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.Blowfish$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.DESede$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.ARC4$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.digest.MD5$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.digest.SHA1$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.digest.SHA256$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.digest.SHA384$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.digest.SHA512$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.util.** { *; }
-dontwarn org.slf4j.impl.**
-dontwarn javax.naming.**
# SSHJ's optional Kerberos/GSSAPI integration is unavailable on Android and never selected.
-dontwarn javax.security.auth.login.**
-dontwarn org.ietf.jgss.**

# Keep the host adaptation boundary stable in optimized builds and instrumentation.
-keep class io.mamahuhu.ion.data.** { *; }
-keep class io.mamahuhu.ion.platform.** { *; }
# AndroidX tracing is shared with the instrumentation runner across APK boundaries.
-keep class androidx.tracing.** { *; }
# The optimized host is also used as a library by the separately packaged test runner.
-keep class kotlin.** { *; }
-keep class kotlinx.coroutines.** { *; }
-keep class io.mamahuhu.ion.terminal.TerminalBuffer { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.keystore.BC$* { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.keystore.bc.** { *; }
-keep,allowoptimization class org.bouncycastle.jcajce.provider.symmetric.Poly1305$* { *; }

# BC builds reflective implementation names from the outer algorithm class name.
-keep class org.bouncycastle.jcajce.provider.asymmetric.DH { *; }
-keep class org.bouncycastle.jcajce.provider.asymmetric.RSA { *; }
-keep class org.bouncycastle.jcajce.provider.asymmetric.DSA { *; }
-keep class org.bouncycastle.jcajce.provider.asymmetric.EC { *; }
-keep class org.bouncycastle.jcajce.provider.asymmetric.EdEC { *; }
-keep class org.bouncycastle.jcajce.provider.asymmetric.X509 { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.AES { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.ChaCha { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.ChaCha7539 { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.Blowfish { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.DESede { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.ARC4 { *; }
-keep class org.bouncycastle.jcajce.provider.symmetric.Poly1305 { *; }
-keep class org.bouncycastle.jcajce.provider.digest.MD5 { *; }
-keep class org.bouncycastle.jcajce.provider.digest.SHA1 { *; }
-keep class org.bouncycastle.jcajce.provider.digest.SHA256 { *; }
-keep class org.bouncycastle.jcajce.provider.digest.SHA384 { *; }
-keep class org.bouncycastle.jcajce.provider.digest.SHA512 { *; }
-keep class org.bouncycastle.jcajce.provider.keystore.BC { *; }
-keep class okhttp3.OkHttpClient$Builder { *; }

# Preserve the ViewModel construction boundary used by lifecycle factories and optimized integration tests.
-keep class io.mamahuhu.ion.android.AppModel { public *; }

-keep class androidx.lifecycle.ViewModel { *; }
-keep class androidx.lifecycle.ViewModelStore { *; }
