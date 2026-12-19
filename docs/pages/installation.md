# Install Scubadive on Mac

Scubadive alpha.6 (build 16) runs on Apple silicon Macs with macOS 14 or later. It includes phone pairing, native Live calls and a transparent Canvas. The download includes no audio driver.

## Install the preview

1. Choose **Apple menu → About This Mac**. Check for an Apple chip and macOS 14 or newer.
2. [Download Scubadive for Apple silicon](https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.6/Scubadive-macOS-arm64.zip). This [alpha.6 build](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) is signed with Developer ID and notarized by Apple.
3. Quit older copies, unzip the download and drag **Scubadive** into **Applications**. Open it there.
4. Scubadive opens **Home**. Choose **Getting started** in the sidebar to check [permissions](/docs/permissions), review audio setup or read the iPhone guide. Click the Dock icon or choose **Home** in the dive mask menu to reopen the window.

![Scubadive Home with Live selected, a Start Live button and a sidebar for Phone, Canvas, Getting started and Settings.](/shots/live.png "Mac preview shown. The alpha.6 download has no History tab and starts with screen sharing off. Phone and Canvas work without an API key.")

## Keep Scubadive in the Dock

- **Pin the app.** While Scubadive is running, Control-click its Dock icon and choose **Options → Keep in Dock**. The icon stays there after you quit.
- **Switch back.** Hold **Command** and press **Tab** until Scubadive is selected. If you closed the window, click the Dock icon or choose **Home** from the dive mask menu.
- **Close the window.** The red close button leaves Scubadive running. A paired phone can stay connected and an active Mac Live call continues. Use **End Live** to stop the call.
- **Quit the app.** Choose **Quit Scubadive** from the dive mask menu to stop the Mac app and disconnect your phone. A remembered pairing stays saved. End an established iPhone Live call on the phone itself.

## Choose a first task

- **Write or draw.** Open [Canvas](/docs/canvas) to make a local note or sketch. You can use it without an API key.
- **Talk on your Mac.** Open **Settings → Live** and choose **Save in Keychain** after entering your project key. Choose **Start Live** when you’re ready for a [call](/docs/live). Your usual microphone works. Calls require a paid OpenAI API project.
- **Use a phone as your Mac microphone.** Install a virtual microphone separately, then open **Phone** to [pair your phone](/docs/pairing).

## Set up phone audio

Install [BlackHole 2ch](https://existential.audio/blackhole/) or the experimental [Scubadive Mic](https://github.com/HamedMP/scubadive/tree/main/mac/Driver). The app prefers Scubadive Mic when both are available. Finish recordings before restarting if the installer asks.

Leave your usual speakers and physical microphone selected in **System Settings → Sound**. Choose where to send your voice in the [audio guide](/docs/audio). To hear the phone through laptop headphones without installing a driver, use [browser pairing](/docs).

## Build from source

This optional route requires Rust and full Xcode. In **Xcode → Settings → Locations**, select your Xcode installation under **Command Line Tools**. [Download the alpha.6 source](https://github.com/HamedMP/scubadive/archive/refs/tags/v0.1.0-alpha.6.zip), unzip it and run these commands from the folder containing `Cargo.toml`.

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

The first build downloads the pinned WebRTC framework. Local builds use ad hoc signing. When switching builds, quit the previous copy and check permissions again.
