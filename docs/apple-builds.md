# Apple platform builds

The Apple builds use the `de.noter.noter` bundle identifier. GitHub Actions uses Flutter 3.44.0 and Xcode 26.3 on the `macos-15-intel` runner. The macOS packaging step verifies that the application contains both Intel and Apple Silicon binaries.

- On macOS, run `flutter pub get --enforce-lockfile` and `flutter build macos --release`. The app bundle is at `build/macos/Build/Products/Release/Notixer.app`. The release ZIP contains the preview app and licenses. Extract the archive and open `Notixer.app` from Finder. The preview uses ad hoc signing and macOS can block downloaded copies. Distribution that passes Gatekeeper requires a Developer ID signing certificate and Apple notarization. CI launches the app on Apple Silicon.
- On iOS and iPadOS, run `flutter build ios --simulator --debug` for the simulator. The release's unsigned device ZIP contains the arm64 build from `flutter build ios --release --no-codesign`. Apple signing and provisioning are required before device installation. Use a protected release environment for signing credentials.
- The Apple CI jobs build and launch the app on their macOS runner and an iPhone 17 simulator. The simulator has no physical camera or Apple Pencil. Media import is available on Apple platforms. Notixer's native media capture flow is currently Android-only.

GitHub Releases includes the Apple archives alongside Android, Debian and Windows, with SHA-256 hashes in `SHA256SUMS`. The same packages are available from the Apple jobs in the main build workflow. Open **Settings → Open-source licenses** to review licenses bundled with the app.
