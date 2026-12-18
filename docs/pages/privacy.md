# Choose what Scubadive shares

Phone pairing connects two devices you trust. Experimental [Live calls](/docs/live) send media to OpenAI using a paid API project.

## Keep a pairing private

Pair in person. Keep QR codes, links and approval digits private. An unused invitation expires after two minutes. An approved pairing can stay valid until you unpair.

- **WebRTC** uses Cloudflare for encrypted setup and address discovery. Cloudflare can observe IP addresses, timing and a room identifier. Voice and screen images travel directly between peers over encrypted channels.
- **Private HTTPS** connects to your configured host. A proxy that terminates TLS can read credentials and media.

The QR scanner processes images locally. When you unmute, the laptop receives your voice. Other apps using the Mac’s selected input may hear you. The phone browser stops capturing when hidden. The iPhone app can keep a paired microphone live through a lock or app switch if you enable **Keep speaking in background**.

## Remove access from a device

**Disconnect** keeps the approval. Choose **Unpair** to revoke it. If the other device is offline, unpair there separately. Stop [screen sharing](/docs/screen) on the laptop before handing it to someone else.

Browsers keep an encrypted pairing in the current site profile. The iPhone app uses its own device-only Keychain entry. Mac alpha.6 remembers one phone in Keychain by default. Turn off **Remember this phone in Keychain** before pairing for temporary access.

## Manage Live data

OpenAI receives your voice, typed requests, tool results and any video or screenshots you share. Scubadive requests `store: false` and keeps no transcript or media archive. Service retention policies still apply. The optional Mac reader sends requests from your Mac to websites and can share page titles and excerpts with Live.

- **API key.** Mac Live requires a key saved in **Settings → Live**. Scubadive stores it only in this Mac’s Keychain and reuses it for calls you start or authorize. Saving is optional on Windows (Credential Manager) and Linux (Secret Service). Choose **Forget saved key** to remove the local copy. Revoke a compromised key in your OpenAI project too.
- **Location hints.** Desktop hints require confirmation before saving. Up to eight stay in local preferences. A lookup can share two matches and a call can share four distinct hints. Review or forget them in Live setup.
- **iPhone.** The current clue goes to the authorizing Mac and OpenAI when a call starts. **Remember** saves it locally. **Clear** removes it. See [iPhone Live](/docs/phone-live).

Keep secrets out of hints, drawings and shared windows. A recipient can record what it receives.
