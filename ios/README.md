# Scubadive for iPhone

Use an iPhone running iOS 17 or later as the microphone for a paired laptop. A laptop that shares its screen also supports read-only viewing with pinch and pan.

## Build

Open `ios/Scubadive.xcodeproj` in Xcode 16 or newer. The project automatically includes source files in `Scubadive/`. Resolve the pinned [WebRTC](https://github.com/stasel/WebRTC) package. Choose your signing team for the Scubadive target, select your iPhone and run. If your team cannot register `dev.scubadive.ios`, use a unique local identifier. Keep signing details out of source control.

For a locally signed simulator build, run this from the repository root.

```sh
xcodebuild -project ios/Scubadive.xcodeproj -scheme Scubadive \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  build
```

## Pair

1. On the laptop, start a Scubadive session. The [desktop instructions](../README.md) cover the Rust host. Add `--screen` before the network option on supported Mac targets if you want to share your primary screen.
2. Open **Scubadive** on your iPhone and choose **Scan QR code**. Use only a code from a laptop you trust. Allow camera and local network access when prompted. If scanning is unavailable, choose **Enter code instead**. Paste the private HTTPS link or enter the desktop website’s 20-character code.
3. Enter the six digits displayed on your phone into the laptop prompt. The phone starts muted.
4. Tap the microphone and grant access. Wait for **Mic is live** before speaking. The wave meter shows your phone’s input. Check your destination app separately. Tap again to mute.
5. When the laptop shares its screen, it appears across the width of your iPhone. Tap **Hide screen** to pause viewing or **View screen** to resume. Changing apps hides the view.
6. Tap **Unpair** to remove the saved pairing from Keychain. End the host locally too if the network is unavailable.

### Open or quit Skydive

In current source builds, leave your normal Mac microphone selected. In Skydive mode, tapping the phone mic switches to the virtual mic automatically. Muting restores the previous physical input after Scubadive confirms that Skydive is muted. The speakers stay unchanged.

To switch manually, choose **Mac input** in the dive mask menu. On a paired phone, choose **Skydive → Mac input** and select **Built-in microphone** or **Phone (virtual mic)**. Switching stops the current voice turn. Other apps using the Mac’s default input will also switch. If you paused phone audio on the Mac, choose **Resume phone audio** there first.

Pair through the [Mac menu](../mac/Menu/README.md) with **Control Skydive’s microphone** enabled. Choose **Skydive** beside **Disconnect**, then **Open Skydive** or **Stop Skydive**. Both actions mute phone audio. Stopping asks for confirmation before requesting a normal quit. Skydive can still require your attention on the Mac.

### View the laptop screen

Tap **Full screen** to expand the view, then turn your phone sideways for a larger picture. Pinch to zoom up to 6× and drag to pan. Double-tap a detail to magnify it or double-tap again to fit the whole screen. Zoom carries over as new frames arrive. These gestures stay on the phone.

Use the microphone button in the upper right to speak or mute. Tap **Exit full screen** in the upper left or use the VoiceOver escape gesture to return to the session. With VoiceOver focused on the screen, swipe up or down to adjust zoom. Leaving the app, losing the connection or revoking screen sharing clears the picture and exits full screen.

### Connection options

- **Private HTTPS** connects directly through a reachable Tailscale or LAN origin. The certificate must be trusted by iOS and match the host. A Tailscale connection requires your phone and laptop on the same permitted tailnet. Plain HTTP and redirects are refused.
- **Website pairing** uses the `https://scubadive.dev/pair` QR or manual code, encrypted signaling and WebRTC data channels. Keep the desktop tab open for browser sessions. The Mac menu runs its own embedded connection. If a restrictive network blocks the direct connection, use the private HTTPS option. A browser receiver plays audio on the laptop, so wear headphones to avoid echo.

### Disconnect without forgetting your Mac

Tap **Disconnect** to stop voice and close the viewer. The app remembers this choice even after reopening. Tap **Reconnect** to return muted. If you also disconnected on your laptop, choose **Reconnect** there too. To remove the pairing, open **Skydive** or **Options** and choose **Unpair**. Unpairing while offline removes only the local copy.

### Background voice and privacy

Open **Skydive** or **Options** beside **Disconnect**. **Keep speaking in background** is off for each new session. Turn it on to let an already live mic continue through an iPhone lock or app switch. Other people near the phone may be heard on the laptop. The setting does not start capture by itself. A call, audio interruption, stalled connection or failed reconnect can mute the phone. Unmute again explicitly after reconnecting. iOS may suspend a muted app. Reopening the app restores the pairing muted if the same laptop host is still running. If the Mac menu remembered your phone in Keychain, reopen the menu to reconnect. For a temporary session or the alpha.2 menu, unpair the old entry and scan a fresh invitation after the host exits.

The QR camera runs only in the scanner. Keep pairing codes and links private. The app stores its approved key in the device-only Keychain, rejects HTTP redirects and does not archive audio or screens. Any laptop app using the selected input may hear you. Mute stops new speech but cannot cancel a task already started on the laptop.

## Device checks

First use the host’s `test` target with a private HTTPS endpoint. Try a wrong approval code, a fresh pairing and a denied mic permission. On an approved session test a live turn, mute during startup, repeated mute, a network interruption, a lock with background voice off and another with it on. Verify reconnect never resumes capture. Then check actual sound through a manually selected laptop input. Test screen viewing separately on a supported Mac target, including portrait width, rotation, double-tap, pinch and pan, zoom continuity as new frames arrive, full-screen exit, and sharing revocation while expanded. A successful simulator build alone cannot verify these device behaviors.
