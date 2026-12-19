# Troubleshooting

Start with the first step that fails. A successful pairing confirms the connection, while the receiving app’s input meter tells you whether your voice reached it.

## The QR code expired or the digits were rejected

Create a fresh invitation. Scan within two minutes, then enter the six digits from your phone on the computer within one minute. The longer code under the QR goes on the phone. See [Pair your phone](/docs/pairing).

## The phone keeps reconnecting

Keep the laptop awake and unlocked. Leave the host app or laptop browser tab open. If you chose **Disconnect**, choose **Reconnect** on the same device. If you quit a temporary Mac pairing, unpair the old phone entry and scan a fresh invitation.

If WebRTC works on Wi-Fi but fails elsewhere, test with the Mac’s usual VPN connected. Some networks block direct connections. With both devices on the same permitted tailnet, try **Tailscale** in the Mac menu. This route needs trusted HTTPS and cannot authorize Phone Live.

## The phone meter moves but I hear nothing

In a laptop browser, choose **Resume laptop audio** if shown. Check the tab’s mute setting and the laptop’s output device. Wear headphones to avoid feedback.

With the Mac app, check the destination app’s microphone selection. Install **BlackHole 2ch** or **Scubadive Mic** separately, then try the [five-second audio test](/docs/audio).

## Skydive won’t respond

Open Skydive on the Mac, leave the English launcher visible and confirm it is muted. Check [control access](/docs/permissions), then try a fresh mic tap. If you see **Resume phone audio** in the Mac menu, choose it first. Verify Skydive is muted before [restoring the physical microphone](/docs/audio).

## Live can’t see what I’m showing it

On Mac, move the window to the primary display. Scubadive leaves its own windows out of the Live feed. Check Screen Recording permission, then start a new call with **Share primary screen and allow actions** on.

In Mac preview build 20 and later, open **History → Diagnostics** after the call. Frames captured locally can differ from frames sent. A nonzero sent count shows that video left your Mac. It cannot confirm what the model saw. Use **Copy diagnostics** to share counters without sending the conversation.

## Live stops when I ask it to open my browser

If voice works but the first action fails with `invalid_request_error`, check **History → Activity** for a message about multiple image inputs. Older builds can hit this error even when video is flowing. For a browser launch on Mac, turn off **Share primary screen and allow actions** before starting another call. Ask “Open my browser” and review the prompt. With sharing off, Live cannot see or click in the browser.

Mac preview build 22 supports this request while sharing. The public alpha.6 download predates this fix. If a different error appears, copy the diagnostics after ending the call.

## The screen is missing

Start sharing on the laptop. Check Screen Recording access on Mac or select a window in the laptop browser’s sharing prompt. Tap **View screen** on your phone. After reconnecting, grant sharing again.

## Live or Canvas is missing

Quit older copies and [install Mac alpha.6](/docs/installation) for [Live](/docs/live) and [Canvas](/docs/canvas). For a [camera call](/docs/phone-live), use the iPhone app and authorize a single call from the Mac app over WebRTC. Controlling the Mac from iPhone requires preview builds. The hosted invite preview is disabled.

## The Live controls moved to a different display

In Mac preview build 19, move your pointer onto the display where you want the controls. The Mac continues sharing the primary screen, even if you move the controls elsewhere. Mute leaves video running. End Live to stop sharing.

## I can’t find a call in History

The public alpha.6 download has no History feature. In Mac preview build 19, check **History → Save future sessions** before your next call. The Mac cannot recover earlier calls or phone-only camera conversations.

To investigate a saved call, open **History**, select the call and choose **Diagnostics**. The events stay on your Mac. **Copy diagnostics** excludes transcripts and app names. Review the copied report before sharing.

## Still stuck?

Include the app version, device models, operating systems and the step that failed in a [GitHub issue](https://github.com/HamedMP/scubadive/issues). Leave out pairing codes, links, keys, transcripts, private addresses and screen captures. [Report security issues privately](https://github.com/HamedMP/scubadive/security/advisories/new).
