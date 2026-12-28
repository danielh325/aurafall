# The runtime's native code looks these up by name.
-keep class ai.onnxruntime.** { *; }
# iroh calls its native part through JNA, which finds both by name.
-keep class com.sun.jna.** { *; }
-keep class computer.iroh.** { *; }
-dontwarn java.awt.**
