# Contributing to Scubadive

For a bug report, include the platform, client, connection mode, expected result and steps using synthetic data. Report security issues [privately](SECURITY.md). Keep invites, codes, credentials, personal paths, device identifiers, recordings and real screen images out of issues, commits and test output.

## Local checks

Use Node.js 24, pnpm 10 and a current stable Rust toolchain with Clippy. From the repository root run

```sh
pnpm install --frozen-lockfile
pnpm build
pnpm test
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
```

Dependency downloads may need network access. The build prepares web assets locally. The microphone tests use generated samples and the Rust transport tests use in-memory connections. These checks require no live microphone, screen capture, Skydive account or deployment.

For Apple changes see [Mac menu checks](mac/Menu/README.md) and [iPhone setup](ios/README.md). The shared WebRTC protocol, transport and signaling source lives in [web/transport](web/transport). Edit the TypeScript files, run `pnpm build` and commit the regenerated `web/transport.js` alongside them. CI checks the generated file so Rust can embed it without requiring Node on the Mac.

## Icons and app previews

The Mac and iPhone icons share [AppIcon.png](ios/Scubadive/Assets.xcassets/AppIcon.appiconset/AppIcon.png). After updating it, install Chromium as described below and run `node scripts/ios-art.mjs --avatar-only`. This refreshes the rounded avatar in `web/shots/badge.png`, the browser ICO and the iPhone Home Screen icon. Keep the SVG favicon in sync. The Mac menu bar uses a monochrome template to show pairing state.

On an Apple silicon Mac, run `./tests/mac-previews.sh` to render the bubble, Canvas, phone pairing, Settings and a sample History. For iOS, run `./tests/ios-live-preview.sh path/to/Scubadive.app` with a Debug simulator build. It creates a temporary simulator, runs the offline Live checks, checks for the mint mask on screen and removes that simulator. Both scripts write to `target/previews/`. CI makes these images available as artifacts for visual review. Use synthetic data for every published screenshot.

## End-to-end tests

Run `cargo build --locked` and `pnpm exec playwright-core install --only-shell chromium` after the local checks. Alternatively set `CHROMIUM` to an existing Chromium executable. Run `pnpm test:browser:local` for the self-contained browser test that CI uses. It forwards encrypted signaling messages in memory and uses real WebRTC data channels.

The full matrix uses the live signaling service and the locally built browser bundle. Use a dedicated booted iPhone simulator with no personal data. These tests replace the simulator app and its test pairing, and run a Mac test host with a discard sink. The Mac must have a graphical login, SSH access, Herdr, Rust and Xcode. Sync the same checkout to the Mac before testing. Run from the test workstation with the following environment.

```sh
export MAC=user@mac
export HERDR=/absolute/path/to/herdr-core
export SCUBA_DIR=/absolute/path/to/scubadive
export SIMULATOR=dedicated-booted-simulator-uuid
pnpm test:matrix
```

| Phone | Mac receiver | Coverage |
| --- | --- | --- |
| Mobile Chromium | Desktop Chromium | Pair, audio, reload, lock simulation, reconnect, screen permission, frame loss, zoom, revoke and unpair |
| Mobile Chromium | Menu session in WKWebView | Decode the QR, confirm six digits, check Rust audio and mute replies, reload, restart the mic and unpair |
| iOS Simulator | Menu session in WKWebView | Approve the QR invitation, ping, stream two 25-packet turns, mute and end |
| iOS Simulator | Desktop Chromium | Verify synthetic PCM playback, reject late packets, restart, share a generated canvas, revoke and unpair |

Browser processes run on the test workstation. The menu and iPhone simulator run on the Mac. The tests use generated samples and bypass hardware capture. Check the physical mic, camera, Bluetooth routes, backgrounding and Skydive separately before releasing.

## Pull requests

Keep changes focused. Explain the behavior change, tests run and any unverified platforms. Check failure paths relevant to the change, such as a rejected pairing, delayed audio after mute, reconnecting with the mic off and screen sharing revocation.

Preserve local approval, explicit microphone activation, laptop control of screen sharing and read-only viewer gestures. Keep generated builds, signing files and local settings out of the change. Review the staged diff before submitting.

## Website documentation

Add a Markdown file under `docs/pages/` and register its slug and sidebar label in `scripts/docs.mjs`. Start with a single H1 and a short introductory paragraph. Use H2 headings for the page outline and relative links like `[Pair your phone](/docs/pairing)`. Distinguish the downloadable release from features available only in the working tree. Never include a live pairing code, private screenshot or key.

Run `pnpm build` to validate the navigation and local guide links. The build also writes standalone HTML, Markdown, a local search index, a sitemap and `llms.txt` to `target/worker-assets`. Preview with `pnpm exec wrangler dev --local` and open `/docs`. Run `pnpm test:docs` after installing Chromium as above. Set `DOCS_ORIGIN=http://127.0.0.1:8787` to exercise a running local Worker instead of the built files.
