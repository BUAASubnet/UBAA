# Rust通过JNI调用证书验证组件，压缩器无法自动发现调用关系。
-keep,includedescriptorclasses class org.rustls.platformverifier.** { *; }
-keepclasseswithmembernames,includedescriptorclasses class * { native <methods>; }
-keep,includedescriptorclasses class cn.edu.ubaa.ubaa_flutter.BridgeRuntime { *; }
-keep class cn.edu.ubaa.ubaa_flutter.notifications.BackgroundPollWorker { *; }
# Room 2.6.1 自带规则未保留无参构造，AGP 9 R8 Full Mode 会裁掉 WorkDatabase_Impl.<init>()。
-keep class * extends androidx.room.RoomDatabase { <init>(); }
