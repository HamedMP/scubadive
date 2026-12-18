# iPhone submission checklist

The [English listing](en-US.md) and [review notes](review-notes.txt) are drafts for iPhone build 13 with phone pairing, screen viewing and [Scubadive Live](../../docs/live.md). Existing screenshot drafts cover pairing. Record updated screens from the actual release candidate.

**Review access is still unresolved.** Browser pairing and the Live setup screen can be reviewed without credentials. A full Live test requires a compatible WebRTC-paired Mac with an authorized paid OpenAI project. On Mac alpha.6 (build 16), the developer must pair over WebRTC, save a developer-funded project key in **Settings → Live → Save in Keychain** and choose **Allow one phone call** for each attempt. The hosted invite broker is unavailable. Before submission, arrange and verify a developer-funded review path that requires no reviewer credentials, or remove unavailable functionality from the submitted build and update the drafts. Never put API keys, one-time invites, real pairing codes or private links in review materials.

## Where to publish

1. In [App Store Connect → Apps](https://appstoreconnect.apple.com/apps), use **+ → New App** and select iOS. Choose your team's registered bundle identifier and a unique SKU. If the store name is taken, try a descriptive name such as **Scubadive Remote Mic**. Confirm availability in the form. Keep the bundle ID consistent with the archive.
2. Open the signed iOS archive in Xcode Organizer. Check the version and build number, choose **Validate App**, and resolve any issues. After approval to upload, use **Distribute App → App Store Connect → Upload**. Check [Apple's upload guide](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) for current requirements.
3. In [TestFlight](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/), select the processed build and complete any encryption prompts. Test both laptop receivers on a physical iPhone, including mute, restart, lock and reconnect.
4. In the iOS version page, add the listing, screenshots, support URL and review notes. Complete the privacy, encryption, age rating, contact, pricing and availability fields below. Select the tested build and choose a release option.
5. After release approval, select **Add for Review** and open the draft to **Submit for Review**. A manual release still requires you to release the approved version.

## Prepare the build

- [ ] Confirm the developer team, registered bundle ID, app record, display name availability, version and unused build number. The project currently targets iPhone on iOS 17 or later. Check [Apple’s upload requirements](https://developer.apple.com/support/upcoming-requirements/) for the build SDK and Xcode version.
- [ ] Archive a signed Release build for a physical device. Validate it in Xcode. Check the icon, package versions, included third-party notices, signature and privacy report. Confirm simulator smoke tests are excluded.
- [ ] Test the review notes with a real phone and a fresh desktop profile. Use the synthetic document and spoken phrase, with no private information visible. Test permission denial, code expiry, mute during startup, sharing revocation, unpairing offline and a network interruption. Verify background voice stays opt-in, reconnect stays muted and app switching hides the screen. See [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) sections 2.1, 2.5.4 and 5.1.
- [ ] Verify [pairing](https://scubadive.dev/pair), [support](https://scubadive.dev/support) and [privacy](https://scubadive.dev/privacy) in a signed-out browser and the in-app links on the release build. Ensure support has a working owner-approved contact and the policy covers service providers, retention, deletion and permissions.

## Owner decisions before upload

**Privacy.** Check actual production behavior with the operator and SDK providers. Use [Apple’s privacy definitions](https://developer.apple.com/app-store/app-privacy-details/) and the [project data flow](../../PRIVACY.md).

- Do Cloudflare signaling, STUN, rate limiting, support systems or SDKs retain readable IP addresses, room identifiers, diagnostics or other app data beyond servicing a request? Check provider settings and retention, including services outside the Worker. Disabled application logging alone does not settle this.
- For phone pairing, are voice or screen contents ever accessible to the developer or a partner beyond delivery to the paired devices? The app keeps the pairing in device-only Keychain storage and scans QR codes locally.
- For Live, account for voice and optional camera video sent to OpenAI, the location clue sent through the authorizing host to OpenAI, and any hints saved on the iPhone. Check consent, retention, deletion and who pays for calls. Test that leaving the app ends Live even when background pairing audio is enabled.
- If any data meets Apple’s collection definition, identify the relevant types, purposes, linkage and tracking for each. Only select **Data Not Collected** after checking all participants. Review advertising and cross-company tracking separately.
- Check [required-reason APIs](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype) and [SDK requirements](https://developer.apple.com/support/third-party-SDK-requirements/) in the actual archive, including WebRTC. If the app uses system uptime solely for local elapsed audio timing, review reason `35F9.1` and ensure the manifest reflects actual use.

**Encryption.** Review [Apple’s export compliance questions](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/) for the shipping binary and selected territories. It uses TLS, CryptoKit AES-GCM and SHA-256 for signaling, and a bundled WebRTC library with its own transport encryption. Check which algorithms and protocols the library implements, whether an exemption applies, and whether documentation or country-specific filings are needed. Do not assume system-only encryption or set `ITSAppUsesNonExemptEncryption` without resolving the classification.

## Reproduce the draft screenshots

Use a dedicated booted iPhone simulator with no personal data. Build it with `./tests/build-ios.sh` on your Mac. From the test workstation set `MAC` to the SSH host, `HERDR` and `SCUBA_DIR` to absolute remote paths and `SIMULATOR` to the simulator UDID. Run `pnpm exec node tests/ios-display.mjs --screenshots`. This replaces the simulator test app, pairs with a browser using the live signaling service, and shares a generated presentation. It never requests a real display or microphone.

Inspect `target/paired-test.png`, `target/display-test.png` and `target/welcome-test.png` on the Mac before use. Verify that only the app and synthetic content are visible. These are development previews. Repeat the checks against the final release candidate.

## Complete App Store Connect

- [ ] Confirm the [app information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/) and [version metadata](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/). Consider Utilities as the primary category. Complete age rating, content rights, availability, pricing, trader information where applicable, copyright and real review contact details.
- [ ] Capture actual app screens with synthetic content. Start with the live mic, then show the shared test document, an enlarged detail and the background-voice control. Include Live setup and optional camera controls using a synthetic scene if enabled. Exclude real QR codes, six-digit approvals, pairing links and personal identifiers. Check [screenshot dimensions](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/), including the accepted 1320 × 2868 portrait format.
- [ ] After owner approval, upload the chosen build, resolve processing warnings, select it, complete privacy and export answers and add the review notes. Decide release timing explicitly. Follow [Apple’s submission steps](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/) only when authorized.
