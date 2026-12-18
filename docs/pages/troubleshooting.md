# Troubleshooting

Start with the first step that fails. A successful pairing confirms the connection, while the receiving app’s input meter tells you whether your voice reached it.

## The QR code expired or the digits were rejected

Create a fresh invitation. Scan within two minutes, then enter the six digits from your phone on the computer within one minute. The longer code under the QR goes on the phone. See [Pair your phone](/docs/pairing).

## The phone keeps reconnecting

Keep the laptop awake and unlocked. Leave the host app or laptop browser tab open. If you chose **Disconnect**, choose **Reconnect** on the same device. After quitting the alpha.2 Mac host, unpair the stale phone entry and scan a new invitation.

If WebRTC works on Wi-Fi but fails elsewhere, test with the Mac’s usual VPN connected. Some networks block direct connections. With both devices on the same permitted tailnet, try **Tailscale** in the Mac menu. This route needs trusted HTTPS and cannot authorize Phone Live.

## The phone meter moves but I hear nothing

In a laptop browser, choose **Resume laptop audio** if shown. Check the tab’s mute setting and the laptop’s output device. Wear headphones to avoid feedback.

With the Mac app, check the destination app’s microphone selection. Alpha.2 needs **BlackHole 2ch**. Current source builds also support **Scubadive Mic** and a [five-second audio test](/docs/audio).

## Skydive won’t respond

Open Skydive on the Mac, leave the English launcher visible and confirm it is muted. Check [control access](/docs/permissions), then try a fresh mic tap. If you see **Resume phone audio** in the source app, choose it first. Verify Skydive is muted before [restoring the physical microphone](/docs/audio).

## The screen is missing

Start sharing on the laptop. Check Screen Recording access on Mac or select a window in the laptop browser’s sharing prompt. Tap **View screen** on your phone. After reconnecting, grant sharing again.

## Live or Canvas is missing

The public Mac alpha.2 preview supports phone pairing only. [Build the current app](/docs/installation) for [Live](/docs/live) and [Canvas](/docs/canvas). For [Phone Live](/docs/phone-live), use the iPhone app and authorize a single call from the current Mac app over WebRTC. The hosted invite preview isn’t deployed.

## Still stuck?

Include the app version, device models, operating systems and the step that failed in a [GitHub issue](https://github.com/HamedMP/scubadive/issues). Leave out pairing codes, links, keys, private addresses and screen captures. [Report security issues privately](https://github.com/HamedMP/scubadive/security/advisories/new).
