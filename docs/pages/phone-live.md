# Start Live from your iPhone

**Preview builds only.** Mac control is available starting with Mac build 17 and iPhone build 14. The [public Mac alpha.6 download](/docs/installation) supports the separate camera conversation described below. It cannot start a Mac control call.

## Set up the Mac once

Use **Phone** on your Mac to pair the companion app. **Developer tools → Control iPhone** is a separate preview for operating a developer-enabled iPhone from your Mac.

1. On Mac, open **Getting started** and check Screen Recording and Accessibility. Grant both to Scubadive and restart the app if macOS asks. Hide sensitive windows and notifications.
2. In **Settings → Live**, save your OpenAI API key in Keychain. Turn on **Allow Live from a trusted phone** only for devices you own. Anyone holding the remembered pairing credential can start paid calls and see this screen while the Mac is awake and unlocked.
3. In **Phone**, use WebRTC pairing with remembering enabled. On iPhone, choose **Pair Mac**, scan the QR code and confirm the six digits on the Mac. Skip this step if the devices already remember each other.

The Mac host currently needs a [virtual microphone](/docs/audio) for phone pairing. Live uses the iPhone microphone directly. You can leave Skydive closed and your Mac speakers muted. Browser receivers and private HTTPS connections cannot start Live.

![Scubadive Live on iPhone with the Pair Mac button and Phone microphone.](/shots/scan.png "In the iPhone preview, tap Pair Mac to scan the code on your Mac.")

## Control your Mac

Leave Scubadive running on the awake, unlocked Mac. Open the iPhone app and tap **Start Live**. Allow microphone access the first time. Your Mac’s OpenAI project pays for video and delegated work. Setup attempts can also incur charges. The API key stays on your Mac.

Your phone displays the primary screen and sends this video with your voice to OpenAI. The Mac can also send screenshots for computer tasks. The phone camera stays off. Ask “What’s open on my screen?” or “Open my browser.” In **Ask every time**, review proposed actions on your phone. For clicks, check the numbered targets on the frozen screenshot. Allow once or decline. Each screen approval expires 20 seconds after capture.

## Use Hands-free from your phone

On Mac build 38 or later, enable **Settings → Live → Allow Hands-free from this phone** for the remembered phone. On iPhone build 18 or later, choose **Mac actions → Hands-free** before starting Live. Choose **Ask every time** to restore reviews. Your iPhone remembers your choice. The Mac checks it at the start of each call. If the Mac refuses Hands-free, check both app versions and the Mac setting before trying again.

Hands-free lets Live open apps, type, click and use shortcuts without pausing for confirmation. Mistakes can change or disclose data. Close sensitive windows first. Move your mouse to pause input or end the call to stop. Turning off the Mac permission ends phone control. Unpairing removes the grant.

## Pause Mac sharing without ending Live

With Mac build 53 and iPhone build 22, tap **Give it a screen** during a paired Mac call. Scubadive stops sending Mac frames and pauses desktop actions. Audio, billing, Canvas and connected lookups continue. Tap **Resume Mac sharing** to return. Native apps stay on your Mac. The separate public web reader is available on Mac-started calls.

## End a call

Muting keeps video and billing active. End the call from your phone or the Mac controls. Leaving the iPhone app ends Live. With Mac build 37 and iPhone build 17 or later, **Settings → Live → Call duration** on your Mac controls the timer. The default is **No timer**. Earlier versions stop after ten minutes. Standalone camera calls and preview invites keep the ten-minute limit. To withdraw future access, disable **Allow Live from a trusted phone** on the Mac or unpair. Disconnect keeps the pairing.

**Mac preview build 19** saves these sessions in [History](/docs/privacy#local-history-in-mac-preview-build-19) by default. To skip saving, turn off **History → Save future sessions** on the Mac before starting. Camera-only calls stay out of History.

If setup fails, check that the Mac is reachable and unlocked, no other call is running and the saved key is available. Keep both device clocks accurate. Wait at least 45 seconds between signed starts. The app does not automatically retry a paid call.

## Speak and read replies

On iPhone build 21 choose **Talk & read** to keep your mic on and see only written replies. The speaker control switches spoken replies back on. These controls affect playback and captions. They do not change Mac History or action permissions.

On Mac build 45, turn on **Settings → Assistant → Use memory on this Mac → Share memory with this paired phone** to allow Mac memory lookups from your current phone. Only turn this on for a phone you trust.

## See the conversation and Canvas

With iPhone build 16 and Mac build 27, open the **•••** menu during a call to show or hide **Transcript** and **Canvas** separately. **Expand** shows up to 24 recent turns, with your words and Scubadive’s replies on separate lines. The iPhone clears these turns when the call ends.

Ask “Make a packing checklist on Canvas.” The phone shows the latest list or drawing Live created in this call. Changes you draw by hand on the Mac stay there. An approval can appear above the conversation. Check the action and its marked target before approving. You can decline and keep talking.

## Other ways to connect

Use **Skydive** for the [phone microphone](/docs/audio) and [screen viewer](/docs/screen). This mode is independent of Live. To show something using your rear camera instead, use the separate camera call. This requires a one-time Mac authorization and has no desktop controls.

## Camera calls with alpha.6

1. On Mac, open **Settings → Live** in Scubadive. The first time, enter the project API key and choose **Save in Keychain**. Scubadive reuses that key for future authorizations. Choose **Allow one phone call** and leave Scubadive running.
2. On iPhone, review **Where things are (optional)**. Leave it empty or enter a short clue such as “Reports are in Numbers under Recents.” The current text goes to the Mac and OpenAI when you start, even if you skip **Remember**.
3. Tap **Start Live** within two minutes and allow microphone access. A valid setup request uses the authorization even if the call fails. Check usage and authorize again before retrying.

Choose **Cancel phone authorization** on Mac to withdraw an unused grant. The **Hosted preview** option is experimental and the public invite service is disabled. Never enter an API key or pairing code in the invite field.

### Talk and share the camera

Voice and optional rear-camera video travel directly between your iPhone and OpenAI. Camera calls have no desktop controls. [Viewing your paired Mac](/docs/screen) is a separate permission.

Tap **Share camera** to show something and **Stop sharing camera** to end video. Muting pauses only your microphone. Tap **End call** on the phone to finish. Closing the Mac window or disconnecting the pairing cannot end an established call. Leaving the iPhone app ends Live even if background voice is enabled for pairing.
