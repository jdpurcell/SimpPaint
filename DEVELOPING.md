# Building SimpPaint

Open `SimpPaint.xcodeproj` in Xcode, select the **SimpPaint** scheme and **My Mac** destination, then press ⌘R to build and run. Press ⌘U to run the tests.

The deployment target is macOS 15. The project uses Apple frameworks and has no external package dependencies.

## Building and testing in Terminal

Run these commands from the repository root.

```sh
xcodebuild -scheme SimpPaint -destination 'platform=macOS' build
xcodebuild -scheme SimpPaint -destination 'platform=macOS' test
```

## GitHub Actions releases

In GitHub Actions, choose **Release → Run workflow** and select the branch to build.
The workflow runs manually. It builds SimpPaint for Apple silicon,
and uploads `SimpPaint-<version>-macOS-arm64.dmg` directly as a workflow artifact.
The version comes from the built app’s `CFBundleShortVersionString`. Publishing a
GitHub Release and creating a tag are separate manual steps.

Configure these repository secrets under **Settings → Secrets and variables → Actions**.

| Secret | Value |
| --- | --- |
| `APPLE_DEVID_APP_CERT_DATA` | Base64-encoded Developer ID Application certificate and private key exported as a .p12 file |
| `APPLE_DEVID_APP_CERT_PASS` | Password for the .p12 file |
| `APPLE_ID_USER` | Apple ID used for notarization |
| `APPLE_ID_PASS` | App-specific password for that Apple ID |

`scripts/install_cert_macos.ps1` installs the signing identity on the runner.
`scripts/package-release.sh` signs the app with the hardened runtime and sandbox
permissions, then reads the team ID from the signed app. It submits a temporary
ZIP to Apple and staples the ticket to the app before packaging it with an
Applications shortcut in a compressed DMG.

The script signs and notarizes the DMG separately. Both submissions show live
progress in Actions and have a 40-minute timeout each. The script validates both
stapled tickets and verifies the disk image before uploading the DMG from `dist/`.

Local Xcode builds skip these distribution steps.
