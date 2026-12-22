# Modified OkHttp 5.3.2

Source of `android/app/libs/okhttp-android-5.3.2-ltv9011.aar`. OkHttp is by
Square, Inc. and contributors, Apache License 2.0 (`LICENSE.txt`). This copy was
modified for this app in 2026 and is not an official OkHttp release.

Changed or added in `src/main/kotlin/okhttp3/`, everything else in the AAR is the
unchanged 5.3.2 release:

- `internal/connection/ConnectPlan.kt`, `FastFallbackExchangeFinder.kt` and
  `RealRoutePlanner.kt`: changed so that several range downloads of one player
  session share a bounded number of connection attempts.
- `RangeConnectionGate.kt`: new, the per-session limit used by the files above.
- `internal/tls/CertificateBlocklist.kt`: taken from OkHttp 5.5.1, called during
  the handshake. Certificate and host name checks are otherwise unchanged.

## Rebuild

JDK 21 and Gradle 8.13. First put two official files next to `build.gradle`:

1. Unpack [okhttp-android-5.3.2.aar](https://repo.maven.apache.org/maven2/com/squareup/okhttp3/okhttp-android/5.3.2/okhttp-android-5.3.2.aar)
   into a folder named `binary`.
2. Save [okhttp-jvm-5.3.2.jar](https://repo.maven.apache.org/maven2/com/squareup/okhttp3/okhttp-jvm/5.3.2/okhttp-jvm-5.3.2.jar)
   (used by the tests only).

Then run `gradle test patchedAar`. The result is
`build/patched/okhttp-android-5.3.2-ltv9011.aar`. Its classes match the AAR in
this app, apart from line numbers: the notices at the top of the changed files
were added after that AAR was built.
