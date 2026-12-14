# Restaurant iPhone apps

Two iOS 16+ targets share a Swift/UIKit host and the existing production web UI. No database migration or production website change is required. The customer app opens the menu; the staff app opens the existing sign-in and role router. Each app has separate WebKit storage.

## Build
The Build iPhone apps workflow generates an Xcode project with XcodeGen and compiles both targets for simulator and unsigned physical device. Download the artifacts from the workflow when it succeeds. The Xcode source artifact includes the generated project, plist files, icons and Swift source. Alternatively, install XcodeGen on macOS, generate the icon assets as shown in the workflow, and run xcodegen generate inside ios.

## Install on an iPhone
Unsigned device apps are not installable. In Xcode select a signing team and unique bundle identifiers, then run on a connected device. TestFlight/App Store distribution requires an Apple Developer account and distribution signing. The placeholder bundle IDs are com.tableandthyme.customer and com.tableandthyme.staff.

## Implemented
- Native QR scanner on supported iPhones using VisionKit; existing QR form and table-session checks remain authoritative.
- Native PDF download and share sheet using WKDownload.
- Native progress indicator and retry dialog.
- Existing server-side role permissions and order workflows.
- Scoped HTTPS navigation; no external website loaded inside the app.

## Not yet complete
- Native APNs notifications and device token registration require signing, APNs credentials and a separate backend delivery integration. Safari web push is not a substitute inside WKWebView.
- Staff print windows, password recovery links and receipt downloads need real-device testing.
- App Store review readiness, accessibility and full multi-device workflow testing remain outstanding. This is a native host with web-based screens, not a full native UI rewrite.
