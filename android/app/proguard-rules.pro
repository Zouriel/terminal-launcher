# ML Kit finds its parts by class name and makes them with their empty
# constructor; R8's full mode would drop that constructor (text recognition
# then fails with a null pointer).
-keep class * implements com.google.firebase.components.ComponentRegistrar { <init>(); }
