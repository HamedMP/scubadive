# Scubadive for Mac

The [Mac alpha.6 preview](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) is Developer ID signed and Apple notarized. It includes phone pairing and [experimental Scubadive Live](../../docs/live.md). In **Settings → Live**, enter the OpenAI API key and select **Save in Keychain**. Scubadive stores it only in this Mac’s Keychain and reuses it for calls you start or authorize. Choose **Forget saved key** to remove it. Review screen sharing, remembered locations and browsing here, or choose **Allow one phone call** for a paired iPhone. A virtual microphone is installed separately for phone pairing.

Launching Scubadive opens **Home**. Click its Dock icon to bring it back. The **Phone** tab and the dive mask menu both offer pairing controls. To start in the background, use `open Scubadive.app --args --background` when the app is closed. **Getting started** checks microphone, screen and control access, shows driver availability and explains how to pair an iPhone. You can write or draw on the transparent **Canvas** without starting a call.

Under **Settings → Shortcuts**, enable Control + Space to start from another app. Use Control + Option + Space instead if your Mac uses the first shortcut. During calls, Control + Option + M toggles mute and Control + Option + Escape ends Live.

Saving the key never starts a call. Choose **Start Live** on Home or in Settings when ready for a paid call. On a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar.

## Build and test

Use an Apple silicon Mac with macOS 14 or newer, Rust and full Xcode. Select Xcode in **Xcode → Settings → Locations → Command Line Tools**. The first build uses `xcodebuild` to resolve the pinned WebRTC framework from the iPhone project. From the repository root run

```sh
./mac/Menu/build.sh
target/release/Scubadive.app/Contents/MacOS/ScubadiveMenu --self-test
```

Open the dive mask icon and select **Start self-test**. The app launches the test sink with its own local WebKit page. It never requests Mac Accessibility or Screen Recording during this check. The test uses the real signaling service and needs network access. Keep the invitation private.

1. Check that the QR appears and the terminal reports that the local relay loaded.
2. Scan with a phone. Keep its mic off. Receipt of a pairing request verifies that the embedded page reached the phone over WebRTC.
3. Enter the phone digits in the menu. Check for the confirmation line and **Phone connected**. Close and reopen the popover and verify that the phone remains connected.
4. End from the menu. Repeat with incorrect digits, an expired invitation and quitting while approved. Each subsequent connection should require a fresh invitation.

Quit the test instance before launching normal mode with `open target/release/Scubadive.app`. The app uses local ad hoc signing. Rebuilds can require new permission grants. Nothing is installed at login.

For a read-only check of the installed app’s permissions, launch the app through macOS. Running the helper directly in a shell can report that shell’s permissions instead. With the English launcher visible and muted, run

```sh
report=$(mktemp)
open -n -g -W --stdout "$report" "$HOME/Applications/Scubadive.app" --args --check-setup
cat "$report"
```

## Normal sessions

Open the English Skydive launcher, leave it muted and install [Scubadive Mic](../Driver/README.md) or BlackHole 2ch. Leave **Control Skydive’s microphone** enabled and click **Show pairing QR** to check Accessibility and the virtual microphone. The launcher check runs when you unmute. Select **Share primary screen** after pairing, or enable **Share entire primary screen** before connecting. Grant Screen Recording access if prompted. **Stop sharing** revokes the screen grant and leaves voice paired. The toggle resets at the end of each session. Apps using the system microphone may receive phone audio while it is active.

Leave your normal Mac microphone selected. In Skydive mode, tapping the phone mic switches to the virtual mic automatically. Muting restores the previous physical input after Scubadive confirms that Skydive is muted. The speakers stay unchanged.

To switch manually, choose **Mac input** in the dive mask menu. On a paired phone, choose **Skydive → Mac input** and select **Built-in microphone** or **Phone (virtual mic)**. Switching stops the current voice turn. Other apps using the Mac’s default input will also switch. If you paused phone audio on the Mac, choose **Resume phone audio** there first.

WebRTC uses the embedded local page while the menu is closed. Tailscale uses the direct route on port 8443 instead. With a trusted phone, select **Disconnect** to stop the host until you choose **Reconnect** here. Select **Unpair phone** to revoke access. The paired phone can reconnect after a network change or browser reload while the menu host remains running. Leave **Remember this phone in Keychain** enabled to save one approval locally. Quitting or locking stops access. Reopening the menu or unlocking can reconnect the trusted phone muted with sharing off. Select **Restore Mac audio** before recording in another app. **Resume phone audio** permits a fresh mic tap.

To test Keychain persistence explicitly, compile `swiftc -parse-as-library mac/Menu/TrustedPhone.swift tests/TrustedPhoneSmoke.swift -o target/TrustedPhoneSmoke` and run `target/TrustedPhoneSmoke`. This creates and removes a synthetic item under a unique test service. The regular menu self-test keeps its dummy key in memory.

After testing real voice, verify that Skydive muted and the Mac input returned to its prior device. If mute confirmation failed, check Skydive manually before switching the input.

## Developer ID distribution

Use a clean checkout of the tested commit on Apple silicon. Keep the signing identity in your Mac’s Keychain. Sign in to Xcode with the team that owns the Developer ID Application certificate. The CI package uses ad hoc signatures for testing.

Run these commands from the project root. Supply the fingerprint of your Developer ID Application certificate, which is the 40-character value printed beside the identity.

```sh
security find-identity -v -p codesigning
./scripts/sign-mac.sh "YOUR_DEVELOPER_ID_FINGERPRINT"
```

The script verifies the local ZIP and creates a separate archive directory under `target/package`. Change into the printed directory. The next command uploads the Mac app to Apple for notarization.

```sh
xcodebuild -exportArchive -archivePath "$PWD/Scubadive.xcarchive" \
  -exportPath "$PWD/export" -exportOptionsPlist "$PWD/options.plist"
```

After Apple accepts it, export the stapled copy. If Xcode reports that processing is pending, wait and retry the export without uploading again.

```sh
xcodebuild -exportNotarizedApp -archivePath "$PWD/Scubadive.xcarchive" \
  -exportPath "$PWD/notarized"
```

Preserve the notices in the signed ZIP. Run the following in a fresh archive directory after a successful export. Verify the extracted payload before publishing the two files in `dist`.

```sh
set -e
mkdir dist
ditto -x -k ../Scubadive-macOS-arm64-DeveloperID.zip original
mkdir stage
for item in LICENSE THIRD_PARTY.md notices qr-license.txt; do
  ditto "original/$item" "stage/$item"
done
ditto notarized/Scubadive.app stage/Scubadive.app
zip=Scubadive-macOS-arm64.zip
ditto -c -k --norsrc stage "dist/$zip"
ditto -x -k "dist/$zip" check
codesign --verify --deep --strict --all-architectures check/Scubadive.app
xcrun stapler validate check/Scubadive.app
spctl --assess --type execute --verbose=2 check/Scubadive.app
syspolicy_check distribution check/Scubadive.app
(cd dist && shasum -a 256 "$zip" > "$zip.sha256")
```
