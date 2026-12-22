This is an intentionally public localhost-only TLS test fixture.

`localhost-test-only.p12`, alias `localhost`, password `test-only`.
It is self-signed, used only by JVM loopback tests, and is not an Android
APK signing identity. Never reuse it for a real service. Gradle does not
package src/test resources into the application APK.
