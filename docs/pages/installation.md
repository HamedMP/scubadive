# Install Scubadive on Mac

Scubadive alpha.4 runs on Apple silicon Macs with macOS 14 or later. It includes phone pairing, native Live calls and a transparent Canvas. The download includes no audio driver.

## Install the preview

1. Choose **Apple menu → About This Mac**. Check for an Apple chip and macOS 14 or newer.
2. [Download Scubadive for Apple silicon](https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.4/Scubadive-macOS-arm64.zip). This [alpha.4 build](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.4) is signed with Developer ID and notarized by Apple.
3. Quit older copies, unzip the download and drag **Scubadive** into **Applications**. Open it there.
4. Home opens when you launch Scubadive. If you close it, open the app again or choose **Home** from the dive mask menu. Choose **Getting started**. Check [permissions](/docs/permissions), review the audio setup or open the iPhone guide. Choose **Home** to find Live, Canvas, phone controls and settings.

## Choose a first task

- **Write or draw.** Open [Canvas](/docs/canvas) to make a local note or sketch. You can use it without an API key.
- **Talk on your Mac.** Open [Scubadive Live](/docs/live) with your normal Mac microphone. Calls require a paid OpenAI API project.
- **Use a phone as your Mac microphone.** Install a virtual microphone separately, then [pair your phone](/docs/pairing).

## Set up phone audio

Install [BlackHole 2ch](https://existential.audio/blackhole/) or the experimental [Scubadive Mic](https://github.com/HamedMP/scubadive/tree/main/mac/Driver). The app prefers Scubadive Mic when both are available. Finish recordings before restarting if the installer asks.

Leave your usual speakers and physical microphone selected in **System Settings → Sound**. Choose where to send your voice in the [audio guide](/docs/audio). To hear the phone through laptop headphones without installing a driver, use [browser pairing](/docs).

## Build from source

This optional route requires Rust and full Xcode. In **Xcode → Settings → Locations**, select your Xcode installation under **Command Line Tools**. [Download the alpha.4 source](https://github.com/HamedMP/scubadive/archive/refs/tags/v0.1.0-alpha.4.zip), unzip it and run these commands from the folder containing `Cargo.toml`.

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

The first build downloads the pinned WebRTC framework. Local builds use ad hoc signing. When switching builds, quit the previous copy and check permissions again.
