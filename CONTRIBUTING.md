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

For Apple changes see [Mac menu checks](mac/Menu/README.md) and [iPhone setup](ios/README.md). Browser integration tests, including preview mode, use the live signaling service. Run them separately with synthetic data. Use a dedicated test simulator for any script that replaces an installed app.

## Pull requests

Keep changes focused. Explain the behavior change, tests run and any unverified platforms. Check failure paths relevant to the change, such as a rejected pairing, delayed audio after mute, reconnecting with the mic off and screen sharing revocation.

Preserve local approval, explicit microphone activation, laptop control of screen sharing and read-only viewer gestures. Keep generated builds, signing files and local settings out of the change. Review the staged diff before submitting.
