# Apple platform builds

The Apple builds use the `de.noter.noter` bundle identifier. GitHub Actions uses Flutter 3.44.0 and Xcode 26.5 on an Apple Silicon runner.

- On macOS, run `flutter pub get --enforce-lockfile` and `flutter build macos --release`. The app bundle is at `build/macos/Build/Products/Release/Notixer.app`. The CI artifact contains the preview app, licenses, and a SHA-256 checksum. The preview uses ad hoc signing. Distribution that passes Gatekeeper requires a Developer ID signing certificate and Apple notarization.
- On iOS and iPadOS, run `flutter build ios --simulator --debug` for the simulator. The unsigned device build from `flutter build ios --release --no-codesign` is available for inspection in CI. It needs Apple signing and provisioning before device installation. Use a protected release environment for signing credentials.
- The Apple CI jobs build and launch the app on their macOS runner and an iPhone 17 simulator. The simulator has no physical camera or Apple Pencil. Media import is available on Apple platforms. Notixer's native media capture flow is currently Android-only.

The existing Android, Debian and Windows downloads remain available from the release page. Apple build artifacts are available under the **Apple builds** workflow. Open **Settings → Open-source licenses** to review licenses bundled with the app.
