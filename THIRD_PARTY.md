# Scubadive third-party notices

Scubadive’s own code uses the [Apache License 2.0](LICENSE). The components listed here retain their own licenses. Keep the relevant notices with redistributions.

## Apple silicon Mac app

The Mac package contains the Swift menu app, two Swift helpers and the Rust host. The host embeds the browser client, including the QR library below. The Swift targets use Apple system frameworks, including WebKit, Core Audio and ScreenCaptureKit.

The [Rust dependency notice file](notices/RUST.txt) lists the versions, license expressions, copyright notices and license texts for the locked Apple silicon dependency graph. This includes build dependencies and procedural macros. The Rust [qrcode crate](https://crates.io/crates/qrcode/0.15.0) is independent of the JavaScript QR library. The notices include the additional licenses packaged with `ring`, `matchit` and `unicode-ident`.

To check the dependency set from the repository root, run

```sh
cargo tree --locked --target aarch64-apple-darwin --edges normal,build --prefix none --no-dedupe -f '{p} {l}' | sort -u
```

The registry package checksums are recorded in `Cargo.lock`. Refresh the notices from the exact Cargo packages when changing the target, dependency versions or features. The Rust standard library has separate notices in `$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html` and the adjacent `licenses/` directory. When present, the Mac packaging script copies them to `notices/rust-stdlib/`.

## Browser client

[QR Code Generator for JavaScript](https://github.com/kazuhikoarase/qrcode-generator) (`qrcode-generator` 2.0.4) is copyright © 2009 Kazuhiko Arase, distributed under the MIT license. QR Code is a registered trademark of DENSO WAVE INCORPORATED.

`scripts/bundle.mjs` generates `web/qr.js` from the npm package and preserves the MIT notice in the browser bundle. The full notice is in `scripts/qr-license.txt` in the repository and `qr-license.txt` in the Mac archive. The browser uses its built-in WebRTC implementation. The JavaScript build, browser test and deployment tools are tracked separately in `pnpm-lock.yaml`.

## Native Apple WebRTC

The Xcode project references [stasel/WebRTC 159.0.0](https://github.com/stasel/WebRTC/releases/tag/159.0.0) through Swift Package Manager. Its [package manifest](https://github.com/stasel/WebRTC/blob/159.0.0/Package.swift) pins the prebuilt framework archive by checksum. The package’s [build scripts](https://github.com/stasel/WebRTC/blob/159.0.0/LICENSE.md) use the BSD 3-Clause license. The native framework is downloaded at build time and is absent from the source tree. The Mac app includes the Apple silicon slice for Live video. The Mac archive includes the framework and package licenses in `notices/`.

For public binary distribution, include the [WebRTC project license and additional IP rights grant](https://webrtc.org/support/license) and the notices for the third-party components in the specific framework build.

## Windows and Linux test builds

`desktop/uv.lock` pins the desktop dependencies, including PySide6 (Qt), aiortc, PyAV (FFmpeg), sounddevice (PortAudio), Pillow, MSS and pynput. These packages and the native libraries they bundle have separate licenses. Before public distribution, review the actual platform bundle, include corresponding notices and source offers where required, and preserve the ability to replace dynamically linked libraries.

## Browser QR scanner

The hosted web client loads [jsQR 1.4.0](https://github.com/cozmo/jsQR) under [Apache-2.0](LICENSE) only when scanning. It decodes camera frames locally.

## Artwork, sound and fonts

- `web/ocean.js` and `web/reef.js` render the underwater scene. `web/water.js` synthesizes the ambience using Web Audio.
- `scripts/social.mjs` renders the social image. `scripts/ios-art.mjs` renders the iOS background and calls `scripts/render-dock.cjs` to generate the icons from `brand/Dock.svg`. `node scripts/ios-art.mjs --avatar-only` renders the shared Mac, iPhone and website avatar, the browser ICO and the iPhone Home Screen icon from the app icon.
- The app and site use [Bricolage Grotesque](https://github.com/ateliertriay/bricolage), copyright © 2022 The Bricolage Grotesque Project Authors, under the [SIL Open Font License 1.1](brand/OFL.txt).
- The homepage uses GitHub and X glyphs from [Simple Icons](https://github.com/simple-icons/simple-icons/tree/14.0.0) under CC0. The marks belong to their respective owners.
- The docs use [Instrument Sans](https://github.com/Instrument/instrument-sans), copyright © 2022 The Instrument Sans Project Authors, under the [SIL Open Font License 1.1](docs/instrument-sans-OFL.txt).

## Separately installed software

As an optional fallback, Scubadive can communicate with the independently installed [BlackHole 2ch](https://github.com/ExistentialAudio/BlackHole) audio device using macOS Core Audio. The repository and Mac archive contain no BlackHole source, driver or installer. Existential Audio lists GPL-3.0 and asks developers of other applications to contact it about integration in its [licensing FAQ](https://github.com/ExistentialAudio/BlackHole#can-i-integrate-blackhole-into-my-app).

ChatGPT, Skydive and Tailscale are separate products. Scubadive does not redistribute them.
