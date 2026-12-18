# Authorize an iPhone Live call

Use your paired Mac to approve one iPhone conversation with GPT-Live. The Mac’s OpenAI project pays for the call and its API key stays on the Mac. This experimental feature requires current Mac and iPhone source builds. The Mac alpha.2 download supports pairing only.

## Connect the devices

1. Follow [installation](/docs/installation) for both devices. On the Mac, open the dive mask menu and select WebRTC website pairing.
2. Use the native iPhone app to [pair with the Mac](/docs/pairing). Keep the connection open and mute the phone-to-laptop microphone.
3. On iPhone, open **Scubadive Live** and choose **Paired Mac**. Keep the app in front.

The desktop browser receiver, private HTTPS and Tailscale pairing cannot authorize calls. If the Mac option is unavailable, check your pairing mode before making another attempt.

## Approve one call

1. On Mac, open **Scubadive Live**. Enter the project API key or choose the saved Keychain entry. Select **Allow one phone call** and keep the panel open.
2. On iPhone, review **Where things are (optional)**. Leave it empty or enter a short clue such as “Reports are in Numbers under Recents.” The current text goes to the Mac and OpenAI when you start, even if you skip **Remember**.
3. Tap **Start Live** within two minutes and allow microphone access. A valid setup request uses the authorization even if the call fails. Check usage and authorize again before retrying.

Choose **Cancel phone authorization** on Mac to withdraw an unused grant. The **Hosted preview** option is experimental and the public invite service is undeployed. Never enter an API key or pairing code in the invite field.

## Talk and share the camera

Voice and optional rear-camera video travel directly between your iPhone and OpenAI. Phone Live has no desktop controls. [Viewing your paired Mac](/docs/screen) is a separate permission.

Tap **Share camera** to show something and **Stop sharing camera** to end video. Muting pauses only your microphone. Tap **End call** on the phone to finish. Closing the Mac panel or disconnecting the pairing cannot end an established call. Leaving the iPhone app ends Live even if background voice is enabled for pairing.
