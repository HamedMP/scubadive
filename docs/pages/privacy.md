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

OpenAI receives your voice, typed requests, tool results and any video or screenshots you share. Scubadive requests `store: false` from OpenAI. Service retention policies still apply. The Mac preview has a separate local History setting. The optional Mac reader sends requests from your Mac to websites and can share page titles and excerpts with Live.

**Mac preview build 19.** Calls started on the Mac share the primary screen by default. With the required permissions, OpenAI receives live video and can request screenshots. The default asks before desktop input. In build 27 your [Mac actions preference](/docs/screen#choose-when-live-asks-on-mac) persists across calls. Turn off **Share primary screen and allow actions** before a voice-only call. The app remembers your choice. The [paired viewer](/docs/screen) and [Live control from a trusted phone](/docs/phone-live) have separate permissions.

- **API key.** Mac Live requires a key saved in **Settings → Live**. Scubadive stores it only in this Mac’s Keychain and reuses it for calls you start or authorize. Saving is optional on Windows (Credential Manager) and Linux (Secret Service). Choose **Forget saved key** to remove the local copy. Revoke a compromised key in your OpenAI project too.
- **Location hints.** Desktop hints require confirmation before saving. Up to eight stay in local preferences. A lookup can share two matches and a call can share four distinct hints. Review or forget them in Live setup.
- **iPhone.** The current clue goes to the authorizing Mac and OpenAI when a call starts. **Remember** saves it locally. **Clear** removes it. See [iPhone Live](/docs/phone-live).

During a Mac preview build 30 desktop call, Scubadive detects clicks, drags, scrolling and key presses in other apps to pause desktop actions. The takeover check keeps a counter and a time to resume in memory. It does not record what you typed. Screen sharing continues while you take over. End Live and any separate screen share before revealing a password.

Keep secrets out of hints, drawings and shared windows. A recipient can record what it receives.

**Instant Connect.** If you enable it, opening the notch controls or hovering over Start Live can send connection details and session settings, including custom instructions, to OpenAI before you start. The microphone and screen stay off until you start Live.

## Optional account in development builds

Mac and iPhone builds configured for account testing use Clerk for sign-in and session management. Clerk receives authentication requests and account information. Signing in does not upload your History or API key. You can pair devices and use Live with your own key without signing in.

## Local History in Mac preview build 19

**Save future sessions** is on by default for new Mac Live calls. This includes calls that control the Mac from an iPhone, using events received over the Mac’s separate Live connection. History excludes phone-only calls, even if the Mac authorized them. Earlier sessions cannot be recovered. The [public alpha.6 download](/docs/installation) has no History feature.

The Mac saves available transcripts of your speech and Live’s replies, typed prompts, tool requests, approval decisions, results, errors and diagnostic events. When you share your screen it also records foreground apps. App timestamps are approximate. Transcripts can miss words.

History stays on this Mac, separate from remembered locations. It does not intentionally save raw audio, screenshots, video or API keys. The text may contain sensitive details, including secrets you spoke or typed. **Copy diagnostics** puts a report on the clipboard without transcripts or app names. Review it before sharing.

End Live and open **History** to turn off **Save future sessions**. Existing entries remain until you delete one call with the trash icon or choose **Clear all history…**. Local deletion does not change service retention.
