# Using Scubadive

## Mac menu

On Apple silicon with macOS 14 or later, [download the notarized preview](https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.7/Scubadive-macOS-arm64.zip). Quit any previous copy, unzip the download, move Scubadive to Applications and open it. Choose **Getting started** in Home to check access. Use **Phone** for pairing and **Settings → Live** to save your project key in Keychain. You can enable a global start shortcut under **Settings → Shortcuts**. Click the Dock icon to reopen Home. Alpha.6 includes [Live](live.md) and a transparent Canvas. During Live on a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar.

The ZIP includes no driver. For phone audio, install [BlackHole 2ch](https://existential.audio/blackhole/) or the experimental [Scubadive Mic](../mac/Driver/README.md) separately. Scubadive prefers its own driver if both are available. To build from source, install Rust and full Xcode and run these commands from the repository root.

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

1. Open Skydive and keep the English launcher visible and muted. Start with your usual physical microphone selected. Under **Phone** or in the **dive mask** menu, enable **Control Skydive’s microphone**. To use the phone in another app instead, switch that off and select the virtual microphone shown in the menu in the destination app.
2. Choose **WebRTC** for a direct connection, or **Tailscale** if both devices can use the same tailnet. Enable **Share entire primary screen** only if you want your paired phone to see everything on that display.
3. Choose **Show pairing QR**. The menu checks the driver and Accessibility before pairing. It checks the Skydive launcher when you unmute. For Skydive control, choose **Open Privacy Settings…** in the dive mask menu if prompted. Enable Scubadive under **Privacy & Security → Device Control and Data Access** on macOS 27.0–27.2 or **Accessibility** on other supported versions. Screen viewing separately needs Screen Recording access. Switching from a local build to the signed preview can require fresh permission.
4. Scan the QR within two minutes using the iPhone app, [phone browser](https://scubadive.dev) or your phone camera. Click the code below it to copy it. Tailscale mode copies a private link. Keep it private, including on shared clipboard devices. Confirm the six digits on your own phone in the Mac menu within a minute. One wrong answer ends pairing.
5. Tap the mic and wait for **Mic is live**. Select **Share primary screen** on the Mac to start sharing during a session. Tap **View screen** below the mic in the browser. The iPhone app opens the view when you first grant sharing. Pinch or double-tap to zoom and drag to pan. Full screen keeps the mic control available. The mic meter measures input. Verify the actual response in Skydive.
6. Tap to mute or choose **Unpair** on the phone or **Unpair phone** on the Mac. Stop locally to revoke access during a network failure. Check the Mac microphone and system input afterward.

The Mac must stay awake, unlocked and physically secure. Lock, user switch and sleep trigger best-effort shutdown. No remote unlock, hidden desktop, touch injection, phone camera forwarding or return audio. Skydive acts on the normal desktop. Muting stops new speech and does not cancel tasks already started. The helper uses English Accessibility labels, switches the default input to the virtual microphone for a turn, and attempts to restore the prior input after confirming mute. Other apps using the input can hear phone audio. If verification fails, check Skydive manually before switching back.

Leave your normal Mac microphone selected. In Skydive mode, tapping the phone mic switches to the virtual mic automatically. Muting restores the previous physical input after Scubadive confirms that Skydive is muted. The speakers stay unchanged.

To switch manually, choose **Mac input** in the dive mask menu. On a paired phone, choose **Skydive → Mac input** and select **Built-in microphone** or **Phone (virtual mic)**. Switching stops the current voice turn. Other apps using the Mac’s default input will also switch. If you paused phone audio on the Mac, choose **Resume phone audio** there first.

**Before leaving** test with phone Wi-Fi off and the Mac VPN already connected. Keep the Mac host running. Browser microphone capture stops when hidden. The iPhone app has an optional **Keep speaking in background** switch for an already live mic. A disconnect mutes the mic. After reconnecting, tap to unmute. Quitting the Mac host stops access. Use **Restore Mac audio** to pause phone voice and repair the default input and output without losing the pairing. **Resume phone audio** allows a fresh mic tap.

When **Control Skydive’s microphone** is enabled, your paired phone also has a **Skydive** menu. **Open Skydive** launches the app or brings it forward. **Stop Skydive** asks for confirmation before requesting a normal quit. Either action mutes the phone. macOS can still require local attention. The filled dive mask with bubbles indicates pairing, even while muted.

**Mute Skydive** works even if the phone already shows **Mic muted**. **Unmute Skydive** starts a phone mic session just like the main mic button. If Skydive is already listening on a different input, Scubadive first confirms mute, then changes inputs and starts voice again. It targets the English launcher directly. If it cannot identify the mic control, choose **Open Skydive** and retry.

## Test your voice

With the current Mac menu running, mute the phone mic and choose **Skydive → Test my voice · 5s** in the iPhone app or phone browser. If Skydive control is off, look in **Options**. Keep the phone open and count out loud for five seconds. Tap the mic to finish early.

On the Mac, select headphones or speakers and turn up the output volume. Click the dive mask and choose **Play recording**. Listen for missing numbers, clicks or distortion. Try the same phrase on Wi-Fi and cellular to compare. The clip contains the audio the Mac received, with silence for missing sequence numbers. It bypasses the virtual mic and Skydive, so it checks capture and transmission only. If the clip is clear but Skydive misses words, check the selected input and try a real command separately.

Only the latest test stays in Mac memory. Choose **Delete** to clear it immediately. Starting another test, disconnecting or waiting five minutes also clears it. Ordinary mic sessions do not create recordings.

## Browser pairing

Open [browser pairing](https://scubadive.dev/pair) on a laptop. Use headphones to avoid echo. Scan the QR or enter the displayed 20-character code in **Enter code** on the phone. Either device can switch pairing modes. Enter the phone’s six digits on the laptop.

After pairing on a supported desktop browser, select **Share screen**, choose a window or display, then tap **View screen** on the phone. **Hide screen** stops requesting frames. **Stop sharing** on the desktop releases capture. A disconnected browser receiver needs fresh consent to resume screen sharing. Keep the desktop tab open to receive audio. The sound button plays optional local water ambience that fades out on pairing.

## Disconnect and reconnect

**Disconnect** stops the current session and keeps the pairing. Press **Reconnect** on the device where you disconnected. If both sides disconnected, reconnect both. The microphone stays muted until you tap it. Start screen sharing again from the laptop.

- On the phone, disconnect to stop sending audio and close the viewer. The laptop remains available for your next connection. If you lost the network before disconnecting, check the sharing indicator on the laptop.
- In the Mac menu, disconnect to stop the host. A trusted phone cannot restart it. The Mac remembers this choice across launches. This option requires **Remember this phone in Keychain** when pairing.
- In a desktop browser, disconnect to stop receiving audio and close any screen capture. Reconnect in the same browser profile. Allow audio playback if prompted.

An unexpected connection loss still retries automatically. Use **Unpair** to remove trust. An offline device can only remove its own copy.

## Remembered devices

Use a trusted device and browser profile. The website remembers one approved peer per origin and browser profile until you unpair or clear site data. Open the same site again on each device. If the desktop tab reloaded, click **Resume laptop audio**. Restoring a pairing leaves the mic muted and the screen hidden. Reapprove any browser screen capture that stopped. **Unpair** also works offline. If the other device was unreachable, clear its old pairing there too.

The browser stores the approved key encrypted with a non-exportable Web Crypto key in IndexedDB. Code running on this origin can use it, so keep third-party scripts off this origin. If storage is unavailable or cleared, pair again. Private browsing may discard saved devices. The iPhone app stores its own approved pairing in the device-only Keychain. Safari and the iPhone app have separate pairings. The Mac menu saves one approved key with its connection mode and Skydive control setting in the Mac Keychain by default. Disable **Remember this phone in Keychain** before pairing for a temporary session. Quit to stop access and reopen the menu to reconnect a remembered phone. After a Mac helper restart, the mic starts muted and the screen needs a fresh grant. Unpair to switch phones or change the approved mode. The command-line host keeps its key only in memory. Approved pairings have no fixed inactivity timeout.

## How it connects

- Direct WebRTC uses Cloudflare Workers and a Durable Object for encrypted negotiation. The Mac menu embeds a loopback WebKit page. The QR secret is in the fragment. Browser manual codes use 80 random bits hashed into the invitation. After confirmation, both peers rotate to a fresh pairing key. Cloudflare sees connection metadata and the room digest. Audio and images use encrypted peer data channels. There is no TURN fallback. Some VPNs, cellular networks and firewalls block direct connections.
- Tailscale uses private HTTPS on Serve port 8443, starts only if free, and releases the temporary route on exit. Both peers need tailnet access and Serve must be available. The Mac serves the phone page itself. No Cloudflare pairing or public Mac tunnel is involved.
- Each turn has a sequence number and a mute boundary. The receiver expects 80 ms packets of 24 kHz mono signed little-endian 16-bit PCM. The sender limits outstanding packets. An audio gap of 1.5 seconds mutes the receiver. Screen frames are requested individually as JPEG images. Scubadive has no audio or screen archive.

## Command line

`./Start\ Scubadive.command` checks the Skydive launcher, offers WebRTC or Tailscale and prompts for screen sharing. In WebRTC mode it opens a local browser host tab with its own QR. Keep that tab open. In Tailscale mode use the QR and approval prompt in your shell.

```sh
./mac/build.sh
./target/release/scubadive skydive --screen --web
./target/release/scubadive mac --tailscale
cargo run --locked -- linux --tls 192.168.1.25:8787 https://laptop.example.org:8787 cert.pem key.pem
```

Run one command at a time. The Linux target uses pactl and pacat from PulseAudio or PipeWire-Pulse. Select Scubadive in the destination app. The stdout target pipes PCM to another process. The test target discards audio. Without network flags the host binds to 127.0.0.1:8787 and only the test target skips approval. For a trusted private HTTPS proxy use `--via https://your-host` and preserve Origin and Authorization. A terminating proxy can read the credentials and media. Avoid public forwarding. LAN TLS needs a matching phone-trusted certificate.

## Development

Use Node 24, pnpm and Rust. The web client is embedded at Rust compile time. The Cloudflare bundle is built from web/ into target/worker-assets.

```sh
pnpm install --frozen-lockfile
pnpm build
pnpm test
cargo build --locked
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
pnpm exec playwright-core install chromium
pnpm test:browser --preview
pnpm test:browser
pnpm exec node tests/insets.mjs
pnpm exec node tests/menu-sharing.mjs
```

Set `CHROMIUM` to an existing browser executable if you want to skip the Playwright browser download. Browser integration tests use the real signaling service with synthetic microphone and screen data. Preview serves local assets to the test browser. The other test exercises deployed assets. For authorized Cloudflare releases, `pnpm run deploy` builds the client and publishes the Worker. Keep all invitations, approval digits, screen frames and keys out of logs.

See [menu checks](../mac/Menu/README.md) and [iPhone setup](../ios/README.md). On a Mac, `./tests/ios-smoke.sh SIMULATOR_UDID` uses a booted test simulator, installs the debug build, decodes the native menu QR and sends synthetic audio through the real WebRTC path to the discard target. It replaces that simulator’s Scubadive debug app. Use a dedicated test device. Physical voice, Bluetooth, iOS locking, Skydive actions, screen consent and cellular handoff need real-device testing.
