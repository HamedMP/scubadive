# Privacy

## What the other device receives

The phone sends microphone audio after you unmute. The desktop website plays it through the browser’s audio output. A native host can route it to a virtual microphone, a receiving app or a process reading the audio stream. In automatic Skydive mode, the Mac helper uses Accessibility to operate microphone controls and temporarily changes the default input. Other apps using that input may hear you. Receiving apps have their own data practices.

In Skydive mode, your paired phone can also request that the Mac open, quit or mute Skydive. Starting the phone microphone can take over an active Skydive voice session. Your paired phone can also select the built-in or virtual microphone as the Mac’s system input. These actions mute phone audio. Device names stay on the Mac.

Choosing Test my voice sends about five seconds of phone audio to the paired Mac menu for local playback. The Mac keeps the latest clip in memory only. It clears the clip after five minutes, on disconnect, when you delete it or when you start another test. Test audio bypasses Skydive and the virtual mic. Keep the phone in the foreground for this test.

The phone browser stops capturing when hidden. The iPhone app can keep an already live mic running through a lock or app switch if you enable **Keep speaking in background**. Reconnecting leaves the mic muted. The iPhone and web QR scanners process camera frames locally. Live camera sharing is a separate choice.

When sharing is enabled, the laptop sends requested screen images. The Mac host shares the entire primary screen. The desktop browser shares the surface you choose. The iPhone app may show a newly shared screen automatically. To withdraw access, choose **Stop sharing** on the laptop. Zoom and pan stay on the phone. Scubadive does not keep a media archive. A recipient can still record what it receives.

## Where the connection goes

- **WebRTC** uses Cloudflare for encrypted connection setup and STUN address discovery. Cloudflare can observe network metadata such as IP addresses, timing and a room identifier derived from the pairing secret. The peers exchange audio and screen images over encrypted WebRTC data channels. The signaling service does not carry those media streams.
- **Private HTTPS** connects to the configured host, for example through Tailscale Serve or a trusted LAN endpoint. A reverse proxy that terminates TLS can read credentials and media. This path does not require the hosted signaling service.

## Remembered access

Unused invitations expire after two minutes. Approved pairings have no fixed inactivity timeout. Disconnect keeps your approval and saves your choice to stay offline on that device.

| Client | Local storage |
| --- | --- |
| Phone or desktop browser | One approved peer per site origin and browser profile. An encrypted record is kept in localStorage. Its non-exportable wrapping key is in IndexedDB. Scripts running on the same origin can use that key. |
| Native iPhone app | The device-only Keychain holds the approved key, optional HTTPS origin and disconnect preference. Safari has a separate pairing. |
| Mac app, alpha.6 | **Remember this phone in Keychain** is on by default. It saves one approved key, the connection mode and Skydive control choice in the local Mac Keychain. Reopening the app can reconnect that phone with the mic muted and sharing off. |
| Command-line host, legacy pairing-only menu or remembering disabled | The pairing key stays in process memory. Quitting ends access. |

Use **Unpair** to remove a remembered pairing. If the other device is offline, unpair there separately. Clearing site data removes the browser’s local copy. Storage restrictions or private browsing can prevent a pairing from surviving a reload. See [Security](SECURITY.md) for lost devices.

## Scubadive Live in native apps

Live is separate from the phone-to-laptop feed. The public pairing website does not need your OpenAI API key. [Live setup](docs/live.md) explains the choices and costs.

**Credentials.** Mac Live requires an API key stored only in this Mac’s Keychain, separate from phone trust. Scubadive reuses it for calls you start or authorize. Saving it never starts a call. You can enable global start in **Settings → Shortcuts**. Windows and Linux can use an unsaved key in memory or save it locally. Windows uses a local Credential Manager entry for the current user. Linux uses the desktop Secret Service keyring. The Qt clients keep API keys out of application settings. Forgetting a key removes the local entry. It does not revoke the key or remove phone pairings or saved hints.

**Phone authorization.** The iPhone app uses no OpenAI API key. With **Paired Mac**, your Mac receives the WebRTC offer and optional location hint and authenticates a single setup request with OpenAI. Only connection details return to the phone. The optional [hosted invite broker](cloud/README.md) is disabled. If enabled, its operator would receive the single-use invite, connection metadata and optional hint. A spent invite digest would remain recorded to prevent reuse.

**Live media.** The calling device sends microphone audio directly to OpenAI. Sharing adds primary-screen video and requested screenshots on desktops or rear-camera video on iPhone. OpenAI also receives delegated tool requests and results, including matching hints and any shared reader excerpts. Clients request `store: false`. That setting does not establish zero retention by the service. Scubadive does not keep a transcript or media archive. Muting does not stop video or end the session.

**Local reviews and workspaces.** Approval previews use the captured JPEG in memory. Ending the call clears the active review. Opening your normal browser requires approval and uses its existing profile and settings. The optional Mac reader instead makes separate public HTTPS requests from your Mac. Sites can observe your network address and requested URL. The reader uses ephemeral storage without saved browser cookies, omits forms and page scripts, and closes at call end. Once enabled, it lets Live read page titles and limited text without a prompt for each excerpt. A Mac canvas may remain visible after a call until you clear it.

**Location hints.** Desktop hints require opt-in and confirmation before saving. Up to eight short hints stay in local preferences, outside credential storage. Keyword lookup shares at most two matches per request and four distinct hints per call. Review or forget them in Live setup. On iPhone, the current hint goes to the selected host and OpenAI at call start. Remembering it saves one protected file excluded from backup. **Clear** removes the saved hint. Avoid personal details and secrets.
