# Privacy

## What the other device receives

The phone sends microphone audio after you unmute. The desktop website plays it through the browser’s audio output. A native host can route it to a virtual microphone, a receiving app or a process reading the audio stream. In automatic Skydive mode, the Mac helper uses Accessibility to operate microphone controls and temporarily changes the default input. Other apps using that input may hear you. Receiving apps have their own data practices.

In Skydive mode, your paired phone can also request that the Mac open, quit or mute Skydive. Starting the phone microphone can take over an active Skydive voice session. Your paired phone can also select the built-in or virtual microphone as the Mac’s system input. These actions mute phone audio. Device names stay on the Mac.

Choosing Test my voice sends about five seconds of phone audio to the paired Mac menu for local playback. The Mac keeps the latest clip in memory only. It clears the clip after five minutes, on disconnect, when you delete it or when you start another test. Test audio bypasses Skydive and the virtual mic. Keep the phone in the foreground for this test.

The phone browser stops capturing when hidden. The iPhone app can keep an already live mic running through a lock or app switch if you enable **Keep speaking in background**. Reconnecting leaves the mic muted. The iPhone and web QR scanners process camera frames locally. Live camera sharing is a separate choice.

When sharing is enabled, the laptop sends requested screen images. The Mac host shares the entire primary screen. The desktop browser shares the surface you choose. The iPhone app may show a newly shared screen automatically. To withdraw access, choose **Stop sharing** on the laptop. Zoom and pan stay on the phone. Scubadive does not keep a media archive. A recipient can still record what it receives.

## Optional development accounts

In builds configured with Clerk, the Clerk SDK contacts the authentication service to load settings and manage sessions. Clerk receives the account and verification details you provide during sign-in. Scubadive does not sync local History, pairing data or OpenAI keys to your Clerk account. Accounts are optional.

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

**Credentials.** Mac Live requires an API key stored only in this Mac’s Keychain, separate from phone trust. Scubadive reuses it for calls you start or authorize. Saving it never starts a call. You can enable global start in **Settings → Shortcuts**. Windows and Linux can use an unsaved key in memory or save it locally. Windows uses a local Credential Manager entry for the current user. Linux uses the desktop Secret Service keyring. The Qt clients keep API keys out of application settings. Forgetting a key removes the local entry. It does not revoke the key or remove phone pairings, saved hints or local call history.

**Mac screen sharing (build 19 preview).** For calls started on the Mac, **Share primary screen and allow actions** is on by default. Once you start a call with the required permissions, OpenAI receives live video of the entire primary screen and can request snapshots. Scubadive asks for approval before desktop input by default. Turn sharing off before starting a voice-only call. The Mac remembers that choice. Ordinary phone pairing and remote Live control have separate permissions.

**Remote Mac Live.** With Live control from trusted phone enabled, any holder of the saved WebRTC pairing credential can start paid video sessions while the Mac is awake and unlocked. The Mac sends the primary display to the phone, which sends the display and microphone audio to OpenAI. The Mac also sends requested screenshots and tool results to OpenAI. A separate connection lets the Mac handle tool requests. In review mode, the phone receives approval text and marked previews. Stop the call to end video. Disable this setting or unpair to revoke future access. The Mac stores the time of the last signed start to limit replay.

**Phone camera authorization.** The iPhone app uses no OpenAI API key. With **Paired Mac**, your Mac receives the WebRTC offer and optional location hint and authenticates a single setup request with OpenAI. Only connection details return to the phone. The optional [hosted invite broker](cloud/README.md) is disabled. If enabled, its operator would receive the single-use invite, connection metadata and optional hint. A spent invite digest would remain recorded to prevent reuse.

**Mac Assistant preferences.** Text mode silences audio in both directions. Talk & read keeps microphone input and silences spoken replies. Screen sharing, billing and transcript history keep their own settings. Custom instructions stay in local preferences and are sent to OpenAI for Mac-started calls. Paired calls omit them. Keep secrets out of instructions and memory.

**Hands-free (Mac preview build 32).** Earlier Hands-free settings carry over as Guided. The new Hands-free option persists across screen-enabled Mac calls. Live can click unfamiliar controls, use shortcuts, open apps, visit pages and replace text without individual review. Mistakes can change or disclose data. Move your mouse to pause. Keep sensitive windows closed and stay nearby. End Live to stop input. Choose **Ask every time** to restore reviews for future calls. Phone actions default to review. Mac build 38 lets the owner authorize Hands-free for a specific remembered pairing. Mac preferences store a fingerprint of that pairing. Anyone with its pairing credential can then request Hands-free when starting Mac control. Unpair or disable the permission in Settings → Live to revoke it. The iPhone app remembers its own review selection. A paired iPhone receives the Canvas generated during its call and can display recent transcript turns in memory.

**Instant Connect.** If you enable it, opening the notch controls or hovering over Start Live can send connection details and session settings, including custom instructions, to OpenAI before you start. The microphone and screen stay off until you start Live.

**Live media.** In voice mode the calling device sends microphone audio directly to OpenAI. Sharing adds primary-screen video and requested screenshots on desktops or rear-camera video on iPhone. OpenAI also receives delegated tool requests and results, including matching hints and any shared reader excerpts. Clients request `store: false`. That setting does not establish zero retention by the service. Muting does not stop video or end the session.

**Local Mac History (build 19 preview).** History is on by default for new Mac Live calls. This includes calls that control the Mac from an iPhone, using events the Mac receives over its sideband connection. Phone-only calls, including camera calls authorized by a Mac, are excluded. History cannot recover earlier calls.

The Mac saves available transcripts of your speech and Live’s replies, typed prompts and a timeline of tool requests, approval decisions, results and errors. During screen-enabled sessions it also records which app was in front. App timestamps are approximate and transcripts can miss words. History does not deliberately save raw audio, screen images, video or API keys. The text can still contain sensitive information, including secrets you spoke or typed.

History is stored locally. Optional memory lookups can share matching requests with OpenAI. After ending Live, open **History** and turn off **Save future sessions** to prevent future entries. Turning it off leaves existing entries in place. Delete individual calls or clear all history there. Deleting local history does not affect service retention.

**Diagnostics.** Diagnostic events stay on the Mac. **Copy diagnostics** puts a report on the clipboard without transcripts or app names. Review the report before sharing it.

**Local reviews and workspaces.** Approval previews use the captured JPEG in memory. Ending the call clears the active review. By default, opening your normal browser requires approval and uses its existing profile and settings. The optional Mac reader instead makes separate public HTTPS requests from your Mac. Sites can observe your network address and requested URL. The reader uses ephemeral storage without saved browser cookies, omits forms and page scripts, and closes at call end. Once enabled, it lets Live read page titles and limited text without a prompt for each excerpt. A Mac canvas may remain visible after a call until you clear it.

**Mac memory (preview build 45).** In Settings → Assistant you can save up to 64 confirmed notes. Learn from writing apps is off by default. For each enabled editor, macOS Accessibility can read a short visible line near your caret every 15 seconds while Live is idle and the Mac is unlocked. Filters may miss private details. Turning off an editor pauses capture and recall for that app. Up to 100 excerpts are eligible for 30 days and pruned on use. You can delete excerpts and notes separately. SQLite stores encrypted content with a device-only key in Keychain. Record types and IDs remain visible.

**Recall.** If enabled, Live can also search recent requests in saved History from the past 30 days. Matching text from all sources can go to OpenAI, up to two matches per lookup and four distinct results per call. Mac control from a paired phone requires a separate memory grant for that pairing.

**Cursor handoff.** The handoff shortcut (Control + S by default) uses Accessibility to preview supported selections. Edit or remove the selection before sending your request to OpenAI. Sharing and History settings still apply.

**Direct tools.** During screen-enabled Mac calls, Live can query system facts including Wi-Fi name when available. The Mac can share matching filenames or run a named Apple Shortcut after local approval. Shortcuts can change files or send data. When you connect Google, each approved lookup shares up to 25 primary calendar event titles and times or five Gmail senders, subjects and dates with OpenAI. Google receives your query. Gmail search requires read-only mailbox access. Google credentials stay in Mac Keychain. Phone access requires separate permission.

**Location hints.** Windows and Linux can keep eight confirmed hints in local preferences. On iPhone, the current standalone hint goes to the selected host and OpenAI at call start. Remembering it saves one protected file excluded from backup. Clear removes the saved hint. Avoid personal details and secrets.
