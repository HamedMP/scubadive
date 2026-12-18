# Use your phone as Skydive’s microphone

Scubadive can send your voice from a paired phone to Skydive on your Mac. OpenAI offers [Skydive on Mac and Windows](https://learn.chatgpt.com/docs/features/skydive). Scubadive’s microphone controls for Skydive work on Mac only.

## Set up the Mac

1. On macOS 26 or later, open **ChatGPT** and select **Skydive** near the bottom of the sidebar. If it’s missing, check [OpenAI’s availability and setup guide](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows).
2. Follow Skydive’s prompts for screen access, computer control and microphone access. Open its English launcher and leave it muted. Scubadive uses the English button labels to check whether Skydive is listening.
3. Install a [virtual microphone](/docs/audio). Use BlackHole 2ch for the Mac alpha.2 preview. Current source builds also support Scubadive Mic.
4. Open the **dive mask** in the Mac menu bar. Enable **Control Skydive’s microphone** and select **Show pairing QR**. Grant Scubadive its own [control permission](/docs/permissions) under **Privacy & Security**. Sharing your screen with the phone is optional.
5. Scan the Mac menu’s QR code and enter the six digits from your phone on the Mac. See [Pair a phone](/docs/pairing) for details.

## Talk and switch inputs

In current source builds, leave your usual Mac microphone selected. Tap the phone mic and wait for **Mic is live**. Scubadive switches the Mac’s default input to the virtual microphone. Other apps using that input may hear you too.

Tap again to mute. Scubadive restores the previous input after it confirms Skydive is muted. If it can’t confirm, check Skydive on the Mac before choosing **Restore Mac audio**. See [Troubleshooting](/docs/troubleshooting) if the input stays switched.

To switch manually, choose **Mac input** in the dive mask menu or **Skydive → Mac input** on your phone. Switching ends the current voice turn.

## Stop listening or end a task

Muting leaves work in progress. Choose **Stop** in Skydive to cancel the task. On the phone, **Stop Skydive** asks the Mac app to quit and keeps your pairing. On Mac, the **X** minimizes Skydive. [Background listening counts toward your usage](https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows).

For a separate voice conversation billed to an OpenAI API project, see [Scubadive Live](/docs/live).
