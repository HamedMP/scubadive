<p align="center">
  <a href="https://scubadive.dev"><img src="docs/hero.jpg" width="100%" alt="Scubadive — Talk to your Mac from your phone"></a>
</p>
<p align="center">
  <a href="https://github.com/HamedMP/scubadive/actions/workflows/ci.yml"><img src="https://github.com/HamedMP/scubadive/actions/workflows/ci.yml/badge.svg?branch=main" alt="Build and test status"></a>
  <a href="mac/Menu/README.md"><img src="https://img.shields.io/badge/macOS-14%2B-073c50?logo=apple" alt="macOS 14+"></a>
  <a href="ios/README.md"><img src="https://img.shields.io/badge/iOS-17%2B-126370?logo=swift&amp;logoColor=white" alt="iOS 17+ source"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-127d79" alt="Apache 2.0"></a>
</p>
<p align="center">
  <strong><a href="https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.6/Scubadive-macOS-arm64.zip">Download Mac alpha.6</a> · <a href="https://scubadive.dev/pair">Try in a browser</a> · <a href="docs/guide.md">Setup guide</a> · <a href="docs/pages">Docs</a> · <a href="ios/README.md">Build for iPhone</a></strong>
</p>

# 🤿 Scubadive

Turn your phone into a wireless microphone for your Mac. Talk to Skydive, see the result on your phone, and mute with a tap. Your phone’s browser is enough. Pair in person without an account.

**Mac alpha.6 (build 16)** brings a glass interface to Home and Settings. It includes [Scubadive Live](docs/live.md), a transparent [Canvas](https://scubadive.dev/docs/canvas) and a setup guide. Speak directly to GPT-Live on your Mac or authorize one call on a paired iPhone. Live requires a paid OpenAI API project. Pairing and local drawing work without an API key. Windows and Linux Live clients are available from source.

## Getting started

### Start with the Mac menu

1. **Prepare the Mac.** For phone audio, separately install [BlackHole 2ch](https://existential.audio/blackhole/) or the experimental [Scubadive Mic](mac/Driver/README.md). Open Scubadive on macOS 14 or later. Home opens at launch. Choose **Phone** in the sidebar or use the dive mask in the menu bar.
2. **Open Skydive.** Leave its English launcher visible and muted. In **Phone**, enable **Control Skydive’s microphone**, choose **WebRTC** and select **Show pairing QR**. Allow Accessibility for microphone control.
3. **Pair your phone.** Open [scubadive.dev](https://scubadive.dev) on your phone and tap **Scan QR code**, or click the code under the Mac QR to copy it and enter it manually. Enter the six digits from your phone on the Mac. Tap the mic and wait for **Mic is live**.
4. **See the screen if you want to.** Select **Share primary screen** in the Mac menu, grant Screen Recording access, then tap **View screen** on your phone. Pinch to zoom. **Stop sharing** keeps voice connected.
5. **Manage Skydive.** In the phone’s **Skydive** menu, open the app or ask it to quit. Either action mutes the phone. Quitting Skydive keeps Scubadive paired. The phone menu also offers **Mute Skydive** and **Unmute Skydive**.

**[Download the Mac alpha.6 preview](https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.6/Scubadive-macOS-arm64.zip).** The [Apple silicon preview](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) is signed with Developer ID and notarized by Apple. Unzip it and move Scubadive to Applications.

Click Scubadive in the Dock to return to Home. Choose **Getting started** in the sidebar to check permissions and driver availability. The download includes no audio driver. You can start Live with your normal Mac microphone or open Canvas without installing a driver.

For Live, open **Settings → Live**, enter your OpenAI API key and choose **Save in Keychain**. Scubadive stores it only in this Mac’s Keychain and reuses it when you start a call. Saving the key never starts a call. Choose **Forget saved key** to remove it.

Review screen sharing, remembered locations and browsing before choosing **Start Live** from Home or Settings. To start from another app, opt in under **Settings → Shortcuts**. On a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar.

To build the [Mac app](mac/Menu/README.md) from source, install Rust and full Xcode on an Apple silicon Mac. Run these commands from the repository root.

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

**Hear what reached your Mac.** With the current Mac menu and a muted phone, choose **Skydive → Test my voice · 5s** (or **Options** if Skydive control is off). Speak, then click the dive mask on your Mac and choose **Play recording**. [What this tests](docs/guide.md#test-your-voice).

## Which QR should I scan?

| Start here | What happens |
| --- | --- |
| **Dive mask on your Mac** | Your voice goes to Skydive or another app using the virtual microphone. Optional viewing shares the whole primary display. |
| **[Desktop browser](https://scubadive.dev/pair)** | Audio plays through the browser’s output. Use headphones to avoid echo. Choose a window or display to share. |

Either QR works with the phone browser or the optional [Swift iPhone app](ios/README.md). Keep the browser in front to speak. The native app also supports opt-in background voice. A reconnect always starts muted.

## Before you walk away

- Keep the Mac awake, unlocked and physically secure. Other apps using its microphone input can hear phone audio. Screen viewing is read-only. Skydive acts on your normal desktop.
- Try cellular while the Mac is on its usual VPN. Direct WebRTC can fail on restrictive networks. There is no TURN relay. If both devices can use the same tailnet, choose **Tailscale** in the Mac menu.
- **Disconnect** keeps the approval. Choose **Reconnect** on the same device to resume muted. [How reconnection works](docs/guide.md#disconnect-and-reconnect).
- Choose **Unpair** on either device to revoke access. On Mac, **Remember this phone in Keychain** keeps your approval across restarts. **Restore Mac audio** pauses phone voice without unpairing. See [remembered devices](docs/guide.md#remembered-devices), [privacy](PRIVACY.md) and [security](SECURITY.md).

## Inside the project

The [Swift menu](mac/Menu) runs a [Rust host](src) and embeds a local WebKit page. The [web client](web) and [iPhone app](ios) negotiate a direct connection through a [Cloudflare Worker](cloud/worker.js). Audio and screen images travel over encrypted WebRTC data channels. The private HTTPS mode skips hosted signaling.

[Contributing](CONTRIBUTING.md) covers local checks and the [four phone and Mac pairings](CONTRIBUTING.md#end-to-end-tests). CI runs shared Rust and browser checks, builds the Apple silicon app on macOS and compiles the iPhone app for Simulator. Live Skydive testing requires a Mac. See the [development guide](docs/guide.md#development) and [App Store preparation](ios/AppStore/README.md).

Scubadive is an independent project with no affiliation with OpenAI. Released under [Apache-2.0](LICENSE). See [third-party notices](THIRD_PARTY.md).
