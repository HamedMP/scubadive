<p align="center">
  <a href="https://scubadive.dev"><img src="web/shots/badge.png" width="104" alt="Scubadive mask above a blue wave"></a>
</p>
<h1 align="center">Scubadive</h1>
<p align="center"><strong>An open-source alternative to OpenAI Skydive, with a native iPhone companion.</strong><br>
Talk to your Mac, type a request or speak and get a quiet reply.</p>
<p align="center">
  <a href="https://github.com/HamedMP/scubadive/actions/workflows/ci.yml"><img src="https://github.com/HamedMP/scubadive/actions/workflows/ci.yml/badge.svg?branch=main" alt="Build and test status"></a>
  <a href="mac/Menu/README.md"><img src="https://img.shields.io/badge/macOS-14%2B-073c50?logo=apple" alt="macOS 14+"></a>
  <a href="ios/README.md"><img src="https://img.shields.io/badge/iOS-17%2B-126370?logo=swift&amp;logoColor=white" alt="iOS 17+ source"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-127d79" alt="Apache 2.0"></a>
</p>
<p align="center">
  <strong><a href="https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.6/Scubadive-macOS-arm64.zip">Download Mac alpha.6</a> · <a href="https://scubadive.dev/pair">Pair in a browser</a> · <a href="docs/guide.md">Setup guide</a> · <a href="https://scubadive.dev/docs">Docs</a> · <a href="ios/README.md">Build for iPhone</a></strong>
</p>

<p align="center">
  <a href="docs/images/mac-home.png"><img src="docs/images/mac-home.png" width="72%" alt="Mac Home with Voice, Talk &amp; read and Text modes, screen sharing and action controls"></a>
  <a href="docs/images/iphone-live.png"><img src="docs/images/iphone-live.png" width="23%" alt="Scubadive Live on iPhone with Pair Mac and Phone microphone"></a>
</p>

Say **“Open my browser”** and Scubadive brings your default browser forward. With a weekly chart open on your Mac, ask **“Circle the day with the most meetings.”** Or start a packing list on Canvas from your paired iPhone and ask Scubadive to add a towel.

Scubadive Live runs independently of Skydive. The app code is [Apache-2.0](LICENSE). Live uses a paid OpenAI API project. Pairing, local drawing and using your phone as a wireless microphone work without an OpenAI key.

> **Which build should I use?** The screenshots show the new wave design in preview. The current source build includes the updated app icon. [Build the Mac app](#run-the-latest-mac-app) for the controls below. The [signed and notarized Mac alpha.6 download](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) is build 16. It includes early Live, Canvas and phone microphone pairing. Mac control from iPhone and the model selector came later.

## Talk, read or type

| Mode | Your input | Scubadive’s reply |
| --- | --- | --- |
| **Voice** | Speak naturally and interrupt to correct a request. | Spoken answers with optional captions. |
| **Talk & read** | Speak while you work. | Written answers only. Your own words stay out of the floating captions. |
| **Text** | Type below the notch and press Return. The mic stays off. | A silent exchange that stays visible while you work. |

<p align="center">
  <img src="docs/images/mac-bubble.png" width="40%" alt="Talk and read mode with a muted speaker and the written answer Wednesday has 8 meetings">
  <img src="web/shots/meetings.png" width="54%" alt="Scubadive draws an orange circle and arrow over Wednesday on a sample meeting chart">
</p>

Click the floating mask to switch between typing and speaking. Use the speaker button to silence replies independently of your microphone. On Mac preview build 56, try **“Move the captions to the bottom left and make them bigger.”** You can also change the text and background colors for the current Mac call.

The chart uses sample data and preset marks rendered with the Mac drawing layer. You can keep working through the overlay. Open **Canvas** to edit or export the drawing.

## Start from the notch

<table>
<tr>
<td width="50%" align="center"><img src="docs/images/mac-notch.png" alt="Expanded MacBook notch with Start Live, Settings and more controls"><br><sub><strong>Hover to start Live</strong></sub></td>
<td width="50%" align="center"><img src="docs/images/mac-notch-phone.png" alt="Active iPhone call in the notch with microphone, speaker, more controls, stop and call timer"><br><sub><strong>Manage a paired iPhone call</strong></sub></td>
</tr>
</table>

Choose **Automatic**, **Menu bar only**, **Bubble only** or **App only** in **Settings → Shortcuts**. Automatic uses the notch on a MacBook and a floating mask on displays without one. The launcher can follow you to another display. Screen sharing still uses the primary display.

Enable global shortcuts to start or stop with **⌃ Space**, mute or unmute with **⌃ ⌥ M**, and end Live with **⌃ ⌥ Esc**. In Mac preview build 47, change any of the four shortcuts in **Settings → Shortcuts**.

### Give a task its own screen

In Mac preview build 52, click the display icon or choose **Give it a screen** during a longer task. The [separate workspace](docs/pages/live.md#give-a-task-its-own-screen) pauses primary screen sharing and Mac actions while the reader, Canvas and connected lookups keep working. Open Mac apps stay on your desktop.

With Mac build 53 and iPhone build 22, you can also pause Mac input and video from your phone while Canvas and connected lookups keep working. To exclude specific windows from video and tool snapshots, use **Settings → Privacy → Hide an app…** on the Mac before you connect. [Teach Live your browser shortcuts](docs/live.md#memory-and-context) under **Settings → Assistant**.

<p align="center">
  <img src="docs/images/mac-task-screen.png" width="570" alt="Notch preview showing the reader and Canvas side by side, with Bring it here and Stop controls">
</p>

Hover over the notch to check progress. **Bring it here** resumes sharing and Mac control. **Stop** ends the call.

## What you can do

- **Work across apps.** Open an installed app by name, switch tabs, scroll, drag, right-click, use shortcuts or write into a focused document. A label next to the pointer shows each mouse action. Move your mouse to take over.
- **Choose when to review.** Start with **Ask every time** and check numbered targets before approving. **Routine actions** and **Guided** handle common steps. **Hands-free** can click and type without review. Keep sensitive windows closed and stay nearby. For [iPhone control](docs/pages/phone-live.md), enable Hands-free separately on both devices.
- **Draw over your work.** Ask for a diagram, a checklist or a mark on the screen. In Mac build 39, [Canvas](docs/pages/canvas.md) draws [layered illustrations](docs/images/green-tree.svg) with RGB colors, filled curves and labels. Sketch on top with the pen, then save an SVG. You can also write and draw without a call.
- **Pick up where you left off.** Press **Control + S** to [hand a selection to Live](docs/live.md#hand-off-a-task-at-the-cursor). In Mac preview build 51, type a request or click the small mask next to the caret. [Task memory](docs/live.md#memory-and-context) can recall saved notes, recent requests and short excerpts from writing apps you choose.
- **Use direct tools.** Check free space, search filenames, run an Apple Shortcut or [connect Gmail and Calendar](docs/google-tools.md) for read-only lookups.
- **Speak and read the reply.** Choose **Talk & read** on Mac or iPhone preview build 21. Your mic stays on and Live answers in text.
- **Read in the background.** Opt into a separate reader for approved public pages while your foreground app stays put.
- **Use quick controls.** In Hands-free, say “left, right, right” in a focused 2048 browser game. The Mac turns short spoken directions into arrow keys as the transcript arrives. On play2048.co, say “Play it for me” to [try local play in Mac preview build 48](docs/computer-use-tests.md#check-local-2048-play). Optional OpenAI Decisions handles less direct phrases and may cost extra.

<table>
<tr>
<td width="50%" align="center"><a href="docs/images/mac-settings.png"><img src="docs/images/mac-settings.png" alt="Assistant preferences for speech, backend model, reasoning effort, mouse speed and approvals"></a><br><sub><strong>Choose how it acts</strong></sub></td>
<td width="50%" align="center"><a href="web/shots/history.png"><img src="web/shots/history.png" alt="Sample call history with a packing list conversation and tabs for activity and diagnostics"></a><br><sub><strong>Review what happened</strong></sub></td>
</tr>
</table>

GPT-Live 1.2 handles speech and video while a separate model plans computer actions. Under **Settings → Assistant**, choose **GPT-6 Luna** (default), **GPT-6.2 Sol** or **GPT-6.3 Astra** for the next Mac call. You can adjust reasoning effort, speech eagerness and pointer speed separately. Model availability and cost depend on your project.

[History](docs/live.md#review-mac-calls-in-history-build-19-preview) saves transcripts, app activity, approvals and timing diagnostics locally by default. Records are encrypted on the Mac. You can delete them or turn saving off. Sharing sends primary-screen video and task snapshots to OpenAI. [Review privacy settings](PRIVACY.md) before starting a call.

## Getting started

### Run the latest Mac app

The Mac app runs on Apple silicon with macOS 14 or later. To build it, install Rust and Xcode 26 or newer (Swift 6.2 or later). From the repository root, run

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

1. Open **Getting started**. Allow Microphone for voice, Screen Recording for screen sharing and Accessibility for computer control. Live works with your regular Mac mic.
2. In **Settings → Live**, save your OpenAI API key in Keychain. Use **Forget saved key** to remove it.
3. Choose a mode on Home. Review screen sharing and action permissions, then click **Start Live**. Try “Open Notes” or “Make a packing list on Canvas.” Mac build 37 has no automatic cutoff by default. Choose **End Live** to stop billing or set a timer in **Settings → Live → Call duration**.

See the [Mac build guide](mac/Menu/README.md), [computer-use tests](docs/computer-use-tests.md) and [Windows and Linux source setup](docs/live.md#build-on-windows-or-linux). The Windows and Linux apps are experimental. Linux desktop control requires X11.

### Control your Mac from iPhone

[Build the iPhone app in Xcode](ios/README.md#build) for iOS 17 or later. The companion opens on Live. Mac control requires Mac build 17 and iPhone build 14 or later. Use current source on both for transcripts and Canvas.

1. Install [Scubadive Mic](mac/Driver/README.md) or BlackHole for the Mac pairing host. In **Phone**, choose WebRTC and show the pairing QR. Tap **Pair Mac** on iPhone, scan and confirm the six digits on the Mac.
2. Remember the phone and enable **Live control from trusted phone** in **Settings → Live**. Leave the Mac awake, unlocked and running Scubadive.
3. Tap **Start Live** on your phone. The iPhone supplies your voice and shows the Mac’s primary display. Review actions there, expand the transcript or open Canvas. Your API key stays on the Mac.

[Phone setup and troubleshooting](docs/pages/phone-live.md) · [iPhone camera conversations](ios/README.md#separate-camera-calls) · [App Store preparation](ios/AppStore/README.md)

## Use your phone as a wireless microphone

<p align="center">
  <a href="https://scubadive.dev"><img src="docs/hero.jpg" width="100%" alt="Scubadive — Talk to your Mac from your phone"></a>
</p>

Choose **Skydive** on iPhone or use the [phone browser](https://scubadive.dev/pair). This separate mode can send your voice to Skydive or another Mac app.

1. **Prepare the Mac.** For phone audio, separately install [BlackHole 2ch](https://existential.audio/blackhole/) or the experimental [Scubadive Mic](mac/Driver/README.md). Open Scubadive on macOS 14 or later. Home opens at launch. Choose **Phone** in the sidebar or use the dive mask in the menu bar.
2. **Open Skydive.** Leave its English launcher visible and muted. In **Phone**, enable **Control Skydive’s microphone**, choose **WebRTC** and select **Show pairing QR**. Allow Accessibility for microphone control.
3. **Pair your phone.** Open [scubadive.dev](https://scubadive.dev) on your phone and tap **Scan QR code**, or click the code under the Mac QR to copy it and enter it manually. Enter the six digits from your phone on the Mac. Tap the mic and wait for **Mic is live**.
4. **See the screen if you want to.** Select **Share primary screen** in the Mac menu, grant Screen Recording access, then tap **View screen** on your phone. Pinch to zoom. **Stop sharing** keeps voice connected.
5. **Manage Skydive.** In the phone’s **Skydive** menu, open the app or ask it to quit. Either action mutes the phone. Quitting Skydive keeps Scubadive paired. The phone menu also offers **Mute Skydive** and **Unmute Skydive**.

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

The [Swift Mac app](mac/Menu) runs a [Rust host](src) and embeds a local WebKit page. The [web client](web) and [iPhone app](ios) negotiate a direct connection through a [Cloudflare Worker](cloud/worker.js). In wireless microphone mode, audio and screen images travel over encrypted WebRTC data channels. [Live calls](docs/live.md#how-a-request-becomes-an-action) have a separate connection to OpenAI. The private HTTPS mode skips hosted signaling.

[Contributing](CONTRIBUTING.md) covers local checks and the [four phone and Mac pairings](CONTRIBUTING.md#end-to-end-tests). CI runs shared Rust and browser checks, builds the Apple silicon app on macOS and compiles the iPhone app for Simulator. Live Skydive testing requires a Mac. See the [development guide](docs/guide.md#development) and [App Store preparation](ios/AppStore/README.md).

Scubadive is an independent project with no affiliation with OpenAI. Released under [Apache-2.0](LICENSE). See [third-party notices](THIRD_PARTY.md).
