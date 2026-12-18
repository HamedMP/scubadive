# Install Scubadive on Mac

The public alpha.2 preview runs on Apple silicon Macs with macOS 14 or later. It pairs a phone with your Mac and uses BlackHole 2ch to make phone audio available to other apps.

## Install the preview

1. Choose **Apple menu → About This Mac**. Check for an Apple chip and macOS 14 or newer.
2. Download and install [BlackHole 2ch](https://existential.audio/blackhole/). Choose the two-channel version. Finish any recordings before restarting if the installer asks.
3. [Download Scubadive for Apple silicon](https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.2/Scubadive-macOS-arm64.zip). This [alpha.2 build](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.2) is signed and notarized.
4. Quit older copies, unzip the download and drag **Scubadive** into **Applications**. Open it there. Look for the dive mask in the menu bar.

Leave your usual speakers and physical microphone selected in **System Settings → Sound**. Choose where to send your voice in the [audio guide](/docs/audio), then [pair your phone](/docs/pairing).

## Build the newer features from source

Use this route for [Live](/docs/live), [Canvas](/docs/canvas), remembered Mac pairings and audio recovery controls. You need Rust and full Xcode. In **Xcode → Settings → Locations**, select your Xcode installation under **Command Line Tools**.

Use a checkout that includes `mac/Menu/LiveSession.swift`. The [public source archive](https://github.com/HamedMP/scubadive/archive/refs/heads/main.zip) may lag behind development. If the file is absent, that version includes pairing only. Run these commands from the folder containing `Cargo.toml`.

```sh
./mac/Menu/build.sh
open target/release/Scubadive.app
```

The first build downloads the pinned WebRTC framework. Local builds use ad hoc signing. When switching builds, quit the previous copy and [check permissions](/docs/permissions) again.

## Choose a driver

The source app works with BlackHole 2ch and prefers [Scubadive Mic](https://github.com/HamedMP/scubadive/tree/main/mac/Driver) when both are installed. Scubadive Mic is an experimental driver with separate build and installation steps. Building the menu app alone does not install it.

If you only want to hear the phone through laptop headphones, [browser pairing](/docs) needs no driver.
