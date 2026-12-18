# Privacy

## What the other device receives

The phone sends microphone audio after you unmute. The desktop website plays it through the browser’s audio output. A native host can route it to a virtual microphone, a receiving app or a process reading the audio stream. In automatic Skydive mode, the Mac helper uses Accessibility to operate microphone controls and temporarily changes the default input. Other apps using that input may hear you. Receiving apps have their own data practices.

In Skydive mode, your paired phone can also request that the Mac open, quit or mute Skydive. Starting the phone microphone can take over an active Skydive voice session. Your paired phone can also select the built-in or virtual microphone as the Mac’s system input. These actions mute phone audio. Device names stay on the Mac.

Choosing Test my voice sends about five seconds of phone audio to the paired Mac menu for local playback. The Mac keeps the latest clip in memory only. It clears the clip after five minutes, on disconnect, when you delete it or when you start another test. Test audio bypasses Skydive and the virtual mic. Keep the phone in the foreground for this test.

The phone browser stops capturing when hidden. The iPhone app can keep an already live mic running through a lock or app switch if you enable **Keep speaking in background**. Reconnecting leaves the mic muted. The iPhone and web QR scanners use the camera locally. Video is never uploaded.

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
| Mac menu, source builds | **Remember this phone in Keychain** is on by default. It saves one approved key, the connection mode and Skydive control choice in the local Mac Keychain. Reopening the menu can reconnect that phone with the mic muted and sharing off. |
| Command-line host, alpha.2 menu or remembering disabled | The pairing key stays in process memory. Quitting ends access. |

Use **Unpair** to remove a remembered pairing. If the other device is offline, unpair there separately. Clearing site data removes the browser’s local copy. Storage restrictions or private browsing can prevent a pairing from surviving a reload. See [Security](SECURITY.md) for lost devices.
