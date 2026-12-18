# Route phone audio

Choose where your voice should go. Browser pairing plays it through laptop speakers or headphones. The Mac app sends it to a virtual microphone that other apps can use.

## Talk to Skydive

1. [Install the Mac app and driver](/docs/installation). Leave your physical microphone and usual speakers selected.
2. Open Skydive, keep its English launcher visible and mute it.
3. Enable **Control Skydive’s microphone** in the dive mask menu and [pair your phone](/docs/pairing).
4. Tap the phone mic and wait for **Mic is live** before speaking. Check that Skydive responds, then tap again to mute.

Scubadive temporarily changes the Mac’s default input. Other apps using that input may hear phone audio. Muting stops new speech. It cannot cancel an action already underway.

## Use another app

Before pairing, switch off **Control Skydive’s microphone**. In the receiving app’s audio settings, choose **BlackHole 2ch** or the virtual microphone named in the Mac menu. Keep the Mac’s output on headphones or speakers. Check the receiving app’s input meter while speaking.

## Test the connection

Current Mac source builds offer a five-second voice test. With the phone muted, choose **Skydive → Test my voice · 5s** or look under **Options**. Keep the phone open and count aloud. On the Mac choose **Play recording**.

A clear recording confirms the phone-to-Mac path. This test bypasses the virtual mic and Skydive. Choose **Delete** to clear the clip, or let it expire after five minutes. Disconnecting or starting another test also clears it.

## Restore normal Mac audio

Mute the phone and verify that Skydive is muted on the Mac before switching back to a real microphone. In source builds, Scubadive restores the previous physical input after it confirms mute.

If the Mac stays on a virtual device, choose **Restore Mac audio** in the source app. This pauses phone audio while keeping your pairing. Choose **Resume phone audio** when ready, then tap the phone mic again.

On alpha.2, or if automatic recovery fails, check **System Settings → Sound**. After verifying mute, select your normal input and output. See [Troubleshooting](/docs/troubleshooting) if speech still doesn’t reach the app.
