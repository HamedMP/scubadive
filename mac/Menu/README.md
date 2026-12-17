# Scubadive menu bar app

Build on macOS 14 or newer with Rust and Xcode command line tools. From the repository root run

```sh
./mac/Menu/build.sh
target/release/Scubadive.app/Contents/MacOS/ScubadiveMenu --self-test
```

Open the dive mask icon and select **Start self-test**. The app launches the test sink with its own local WebKit page. It never requests Mac Accessibility or Screen Recording during this check. The test uses the real signaling service and needs network access. Keep the invitation private.

1. Check that the QR appears and the terminal reports that the local relay loaded.
2. Scan with a phone. Keep its mic off. Receipt of a pairing request verifies that the embedded page reached the phone over WebRTC.
3. Enter the phone digits in the menu. Check for the confirmation line and **Phone paired**. Close and reopen the popover and verify that the phone remains connected.
4. End from the menu. Repeat with incorrect digits, an expired invitation and quitting while approved. Each subsequent connection should require a fresh invitation.

Quit the test instance before launching normal mode with `open target/release/Scubadive.app`. The app uses local ad hoc signing. Rebuilds can require new permission grants. Nothing is installed at login.

## Normal sessions

Open the English Skydive launcher, leave it muted and make sure BlackHole 2ch is installed. Leave **Control Skydive’s microphone** enabled and click **Show pairing QR** to check Accessibility and BlackHole. The launcher check runs when you unmute. Select **Share primary screen** after pairing, or enable **Share entire primary screen** before connecting. Grant Screen Recording access if prompted. **Stop sharing** revokes the screen grant and leaves voice paired. The toggle resets at the end of each session. Apps using the system microphone may receive phone audio while it is active.

WebRTC uses the embedded local page while the menu is closed. Tailscale uses the direct route on port 8443 instead. Select **Unpair phone** to revoke access. The paired phone can reconnect after a network change or browser reload while the menu host remains running. Quitting the host or a safety shutdown ends access. After testing real voice, verify that Skydive muted and the Mac input returned to its prior device. If mute confirmation failed, check Skydive manually before switching the input.
