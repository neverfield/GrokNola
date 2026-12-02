# Sideloading GrokNola for iOS (Xcode + Developer Mode)

GrokNola's iOS companion (`GrokNotesIOS`) targets iOS 17+ and shares `GrokNotesCore` with the macOS app. It uses bundle ID `com.neverfield.groknola.ios` (separate from the macOS Developer ID bundle `com.neverfield.groknola` so Xcode automatic signing never collides with the macOS App ID) and defaults to Apple Developer Team `5WSQ84GF3U`.

## Prerequisites

1. **Mac**: Xcode 15+ (Xcode 26 recommended) signed in to your Apple Developer account (`Xcode > Settings > Accounts`) with team `5WSQ84GF3U`.
2. **XcodeGen**:
   ```bash
   brew install xcodegen
   ```
3. **iPhone (iOS 17+)**:
   - Connect your iPhone via USB (or pair over Wi-Fi after initial USB trust) and tap **Trust** when prompted.
   - Enable **Developer Mode** on iPhone: **Settings > Privacy & Security > Developer Mode** (toggle on and restart if prompted).

## 1. Generate and Open the Xcode Project

From the repository root:

```bash
./scripts/generate-ios-project.sh --open
```

This writes `GrokNotesIOS.xcodeproj` at the repository root (gitignored) referencing the local SwiftPM package `GrokNotesCore`.

To override the signing team or bundle ID without editing `project.yml`:

```bash
GROKNOLA_TEAM_ID=YOURTEAMID GROKNOLA_IOS_BUNDLE_ID=com.example.groknola.ios ./scripts/generate-ios-project.sh --open
```

## 2. Build and Run on Your iPhone

1. In Xcode, select the **GrokNotesIOS** scheme and choose your connected **iPhone** from the run destination picker.
2. Verify signing under **GrokNotesIOS target > Signing & Capabilities**:
   - **Automatically manage signing** is checked.
   - **Team** is `5WSQ84GF3U` (or your override).
   - **Bundle Identifier** is `com.neverfield.groknola.ios`.
3. Press **Command-R** (`Product > Run`) to install and launch on your iPhone.
4. On first launch on a freshly sideloaded device (if prompted by iOS), trust your developer certificate in **Settings > General > VPN & Device Management**.

## 3. First-Run Setup on iPhone

1. Tap the **Settings** gear icon in the top-right corner of GrokNola.
2. Paste your **xAI API key**, tap **Save Key**, and tap **Test Connection** to verify access.
3. Enter **Your Name** so room-mic speaker identification can recognize you when you introduce yourself and label your lines as `"Me"`.
4. Optionally enable **Apple Calendar attendee hints** to seed meeting titles and attendee names from calendars already synced in iOS Settings.
5. Choose your recording mode:
   - **Live transcription (default)**: streams live text and provisional intro speaker chips while recording (~$0.30/hr), plus saves a continuous local `mic.wav` for full-recording batch re-diarization on stop.
   - **Batch-only**: turn off **Live transcription** for lowest battery use and offline rooms (~$0.10/hr); audio records locally and transcribes/diarizes when you tap **Stop & Write Notes**.

## 4. Sending Meetings to macOS GrokNola (`.groknola`)

1. Open any finished meeting on iPhone and tap the **Share** button (top-right).
2. Choose **AirDrop** to your Mac (or save to Files).
3. On macOS, open the received `.groknola` file (double-click in Finder, accept AirDrop into GrokNola, or use **Meeting > Import .groknola…** in the macOS app). The meeting and any kept audio are imported and sealed into your Mac's encrypted `Vault`.
