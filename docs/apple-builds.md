# iOS and iPadOS builds

The iOS and iPadOS builds use the `de.noter.noter` bundle identifier. GitHub Actions uses Flutter 3.44.0 and Xcode 26.3 on the `macos-15-intel` build host.

- Run `flutter pub get --enforce-lockfile` and `flutter build ios --simulator --debug` on a Mac with Xcode to build for the simulator. The release's unsigned device ZIP contains the arm64 build from `flutter build ios --release --no-codesign`. Apple signing and provisioning are required before device installation. Use a protected release environment for signing credentials.
- CI builds and launches the app on an iPhone 17 simulator. Media import is available on iOS and iPadOS. Notixer's native media capture flow is currently Android-only.

GitHub Releases includes the unsigned iOS archive alongside Android, Debian and Windows, with SHA-256 hashes in `SHA256SUMS`. The iOS job in the main build workflow also uploads the archive. Open **Settings → Open-source licenses** to review licenses bundled with the app.
