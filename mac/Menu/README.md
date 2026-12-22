# Scubadive for Mac

The [Mac alpha.6 preview](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) is Developer ID signed and Apple notarized. It includes phone pairing and [experimental Scubadive Live](../../docs/live.md). In **Settings → Live**, enter the OpenAI API key and select **Save in Keychain**. Scubadive stores it only in this Mac’s Keychain and reuses it for calls you start or authorize. Choose **Forget saved key** to remove it. Review screen sharing, remembered locations and browsing here, or choose **Allow one phone call** for a paired iPhone. A virtual microphone is installed separately for phone pairing.

On a new Mac, Scubadive offers a shortcut tour before opening **Home**. Click its Dock icon to bring it back. The **Phone** tab and the dive mask menu both offer pairing controls. To start in the background, use `open Scubadive.app --args --background` when the app is closed. **Getting started** checks microphone, screen and control access, shows driver availability and explains how to pair an iPhone. You can write or draw on the transparent **Canvas** without starting a call.

Under **Settings → Shortcuts**, enable Control + Space to start and stop Live from another app. Use Control + Option + Space instead if your Mac uses the first shortcut. During calls, Control + Option + M toggles mute and Control + Option + Escape ends Live.

Saving the key never starts a call. Choose **Start Live** on Home or in Settings when ready for a paid call. On a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar.

## Mac preview builds 48–51

Choose **Getting started → Try handoff at the cursor** to replay the tour. In another app, click in a text field and press Control + S, or the key you chose in **Settings → Shortcuts**. Review any selected text before sending. Escape closes the draft. Sending starts or continues a paid Live call.

In build 51, start typing or click the orange mask to the left of the caret. If the editor can’t provide a precise caret position, the request box opens directly. After you send, the call stays open. Use **Ask…** at the top for a follow-up or click the square stop button to end Live.

The Swift app draws its own pointer and sends clicks, hover, scroll and drag events directly to the active app window. It uses Accessibility actions for supported controls. Moving your mouse still pauses Hands-free. Some controls check the system pointer and may ignore these events. Try **Settings → Assistant → Mouse speed** to preview its motion without sending input or starting a call.

In **Settings → Privacy**, choose which supported editors can contribute short text excerpts to local memory. Pause new excerpts for 15 minutes, an hour or until you resume. Existing excerpts remain available while paused. Screen sharing during a call has its own switch.

For [2048](https://play2048.co/), show the entire light board on your primary display and start a Hands-free voice call with screen sharing. Say “Go left, up, right, down” for individual moves or “Play it for me” for automatic play. The Mac checks each move locally. A new transcript, manual input, loss of focus or an unverified board interrupts play. Each request runs for up to 30 seconds or 120 moves. See the [test procedure](../../docs/computer-use-tests.md#check-local-2048-play).

For a local installation preview, [build the drag-to-Applications installer](../../docs/mac-dmg.md).

## Mac preview build 36

Multi-step tasks can continue past twelve screenshots. If a single delegated task reaches 48 tool calls, the Mac pauses that task and keeps Live open. A new task has a fresh allowance. In build 37, **Settings → Live → Call duration** defaults to **No timer**. Choose 10, 30 or 60 minutes to stop automatically. This also applies to Mac control from iPhone build 17. Muting keeps the call running and billable.

## Mac preview build 35

In **Settings → Assistant → Model and game options**, choose **Backend model** and **Model speed** for the next call. GPT-6 Luna is the default. GPT-6.2 Sol and GPT-6.3 Astra require project access and may cost more. The selection applies to local calls and Mac control from a paired phone. Fast uses low reasoning effort. Priority also requests higher-priced processing. GPT-Live 1.2 keeps listening while the selected model plans actions. [Compare timings in History](../../docs/live.md#troubleshoot-a-call).

## Mac preview build 34

Focus a 2048 game in your browser and start a Hands-free voice call with screen sharing. Say “Right, left, left.” The Mac sends arrow keys as [Live transcript fragments](https://developers.openai.com/api/docs/guides/live-delegation#react-to-transcript-fragments) arrive. This skips a delegated request and screenshot for each move. Speech recognition still depends on the network. Move the mouse to interrupt.

For requests like “Could you slide it to the left?”, enable **Settings → Assistant → Quick decisions → Use OpenAI Decisions for game moves** before starting Live. This optional [Decisions trigger](https://developers.openai.com/api/docs/guides/decisions-voice#react-to-transcripts) evaluates speech throughout a local Hands-free screen call, requires Decisions access and may cost extra. It can suggest one direction at a time. The Mac checks the command and focused game before sending the key. Leave it off for plain directions.

## Mac preview build 31

In Hands-free, try “Press left, up, right, down” on a focused web page. Live can send up to eight named arrow keys together, checking the target at each step. If Live chooses a move based on the board, it should inspect the updated view before the next move. In builds 31–35 the desktop tool stops after 12 desktop requests. [Compare approaches and tests](../../docs/computer-use-research.md).

## Mac preview build 30

Choose **Talk & read** on Home to speak commands and see only written replies. The speaker button enables spoken audio for this call. To change transcript retention, use **History**.

To take over a task, click, scroll, drag or type in another app. Live pauses desktop input until you release the mouse buttons and leave the controls idle for about 1.4 seconds. It gets a fresh screenshot before continuing. Use **End Live** to cancel the task.

## Mac preview build 27

**Automatic** in **Settings → Shortcuts → Placement** hides the menu bar icon on a notched display. On other displays the floating mask opens the same controls. Choose **Menu bar only**, **Bubble only** or **App only** to keep a fixed preference. Home has a separate speaker button for ambient ocean sound.

**Mac actions** on Home and in **Settings → Assistant** persists between calls. **Ask every time** is the initial setting. **Routine actions** allows a limited set of tasks such as opening the default browser. **Guided** adds verified Finder folders and browser tabs. **Hands-free** skips desktop action reviews even for unfamiliar controls. Move the mouse to take over. End Live before leaving the Mac. In Mac build 38, enable **Settings → Live → Allow Hands-free from this phone** for the remembered phone. On iPhone build 18, choose **Hands-free** before starting Live. Choose **Ask every time** to restore reviews. See the [computer use checks](../../docs/computer-use-tests.md).

## Mac preview build 23

In **Settings → Live → Mac microphone**, choose **Built-in microphone** to keep Live on the MacBook mic while another app records with a USB mic. Select the USB mic in the recording app. This choice applies to Mac voice calls with or without screen sharing. If the built-in mic is unavailable, Live won't switch to another mic. Choose **System default** to follow macOS again. Phone input is independent.

Mac Live tries hardware H.264 first. If the encoder is unavailable, reports an error, or stops returning frames for 650 ms while work is pending, Live switches to software H.264 on the same connection. Software encoding can increase CPU use. The next call tries hardware again. Macs without a software encoder use the standard WebRTC encoder.

Switch between Voice and Text with the floating mask or choose a mode before starting. Text keeps the mic and speaker silent. Screen sharing is independent. See [Assistant settings](../../docs/live.md#voice-and-text-on-mac-build-23-preview) for speed, review choices, instructions and local task memory.

## Live controls in the build 21 preview

Choose **Settings → Shortcuts → Placement** for the notch, menu bar or center bubble. **Settings → Live → Replies and captions** lets you silence the speaker and hide captions independently. To use voice commands quietly, mute spoken replies and leave captions on. This changes local playback only.

A pointer follows approved clicks, drags and scrolling. It illustrates the actions on your desktop and uses the same screen as your regular pointer. You can take screenshots of Home, captions and Canvas. Check for private details before sharing them.

## Screen sharing and History since preview build 19

**Share primary screen and allow actions** is on by default for Live calls started on this Mac. With the required permissions, OpenAI receives video and requested snapshots of your primary display. The default asks before desktop input. Turn sharing off before a voice-only call. Scubadive remembers your choice. This preference is separate from sharing with a paired phone.

**History** is on by default for new Mac Live calls. It includes calls that control your Mac from an iPhone, using events from the Mac’s sideband connection. It excludes phone-only calls and cannot recover earlier conversations.

Open **History** to read available transcripts from both speakers and typed prompts. The timeline shows tool requests, approval decisions, results and errors. For screen-enabled calls it also shows foreground apps. App timestamps are approximate, and transcripts can miss words.

The text stays on your Mac, separate from remembered locations. It may contain sensitive details even though History does not intentionally save raw audio, screenshots, video or API keys. After ending Live, open **History** and turn off **Save future sessions** to prevent new entries. Delete one call or clear all history to remove existing entries. See [Privacy](../../PRIVACY.md) for details.

Diagnostic events stay on your Mac. **Copy diagnostics** puts a report on your clipboard without transcripts or app names. Review it before sharing.

## Optional development account

For the optional account build, use Xcode 27 with Swift 6.4 or newer for the Mac package’s Nuke 14 dependency. To include the Clerk sign-in sheet in **Settings → Live**, provide the development publishable key as `CLERK_PUBLISHABLE_KEY` to `mac/Menu/build.sh`. This compiles the Swift package in `apple/` and includes its resource bundles. Omit the setting to build without the account SDK. Never embed a Clerk secret in a client.

Sign-in is separate from pairing, History and the OpenAI key. See the [Worker configuration](../../cloud/README.md) and [hosted trial plan](../../docs/hosted-trial-plan.md). Signing in does not grant credits.

## Build and test

Build on Apple silicon with Rust and Xcode 26 or newer. The iPhone project resolves Clerk alongside WebRTC and requires Swift 6.2 or later. Select Xcode in **Xcode → Settings → Locations → Command Line Tools**. The first build uses `xcodebuild` to resolve the pinned WebRTC framework from the iPhone project. From the repository root run

```sh
./mac/Menu/build.sh
target/release/Scubadive.app/Contents/MacOS/ScubadiveMenu --self-test
```

Open the dive mask icon and select **Start self-test**. The app launches the test sink with its own local WebKit page. It never requests Mac Accessibility or Screen Recording during this check. The test uses the real signaling service and needs network access. Keep the invitation private.

1. Check that the QR appears and the terminal reports that the local relay loaded.
2. Scan with a phone. Keep its mic off. Receipt of a pairing request verifies that the embedded page reached the phone over WebRTC.
3. Enter the phone digits in the menu. Check for the confirmation line and **Phone connected**. Close and reopen the popover and verify that the phone remains connected.
4. End from the menu. Repeat with incorrect digits, an expired invitation and quitting while approved. Each subsequent connection should require a fresh invitation.

Quit the test instance before launching normal mode with `open target/release/Scubadive.app`. The app uses local ad hoc signing. Rebuilds can require new permission grants. Nothing is installed at login.

For a read-only check of the installed app’s permissions, launch the app through macOS. Running the helper directly in a shell can report that shell’s permissions instead. With the English launcher visible and muted, run

```sh
report=$(mktemp)
open -n -g -W --stdout "$report" "$HOME/Applications/Scubadive.app" --args --check-setup
cat "$report"
```

## Normal sessions

Open the English Skydive launcher, leave it muted and install [Scubadive Mic](../Driver/README.md) or BlackHole 2ch. Leave **Control Skydive’s microphone** enabled and click **Show pairing QR** to check Accessibility and the virtual microphone. The launcher check runs when you unmute. Select **Share primary screen** after pairing, or enable **Share entire primary screen** before connecting. Grant Screen Recording access if prompted. **Stop sharing** revokes the screen grant and leaves voice paired. The toggle resets at the end of each session. Apps using the system microphone may receive phone audio while it is active.

Leave your normal Mac microphone selected. In Skydive mode, tapping the phone mic switches to the virtual mic automatically. Muting restores the previous physical input after Scubadive confirms that Skydive is muted. The speakers stay unchanged.

To switch manually, choose **Mac input** in the dive mask menu. On a paired phone, choose **Skydive → Mac input** and select **Built-in microphone** or **Phone (virtual mic)**. Switching stops the current voice turn. Other apps using the Mac’s default input will also switch. If you paused phone audio on the Mac, choose **Resume phone audio** there first.

WebRTC uses the embedded local page while the menu is closed. Tailscale uses the direct route on port 8443 instead. With a trusted phone, select **Disconnect** to stop the host until you choose **Reconnect** here. Select **Unpair phone** to revoke access. The paired phone can reconnect after a network change or browser reload while the menu host remains running. Leave **Remember this phone in Keychain** enabled to save one approval locally. Quitting or locking stops access. Reopening the menu or unlocking can reconnect the trusted phone muted with sharing off. Select **Restore Mac audio** before recording in another app. **Resume phone audio** permits a fresh mic tap.

To test Keychain persistence explicitly, compile `swiftc -parse-as-library mac/Menu/TrustedPhone.swift tests/TrustedPhoneSmoke.swift -o target/TrustedPhoneSmoke` and run `target/TrustedPhoneSmoke`. This creates and removes a synthetic item under a unique test service. The regular menu self-test keeps its dummy key in memory.

After testing real voice, verify that Skydive muted and the Mac input returned to its prior device. If mute confirmation failed, check Skydive manually before switching the input.

## Developer ID distribution

Use a clean checkout of the tested commit on Apple silicon. Keep the signing identity in your Mac’s Keychain. Sign in to Xcode with the team that owns the Developer ID Application certificate. The CI package uses ad hoc signatures for testing.

Run these commands from the project root. Supply the fingerprint of your Developer ID Application certificate, which is the 40-character value printed beside the identity.

```sh
security find-identity -v -p codesigning
./scripts/sign-mac.sh "YOUR_DEVELOPER_ID_FINGERPRINT"
```

The script verifies the local ZIP and creates a separate archive directory under `target/package`. Change into the printed directory. The next command uploads the Mac app to Apple for notarization.

```sh
xcodebuild -exportArchive -archivePath "$PWD/Scubadive.xcarchive" \
  -exportPath "$PWD/export" -exportOptionsPlist "$PWD/options.plist"
```

After Apple accepts it, export the stapled copy. If Xcode reports that processing is pending, wait and retry the export without uploading again.

```sh
xcodebuild -exportNotarizedApp -archivePath "$PWD/Scubadive.xcarchive" \
  -exportPath "$PWD/notarized"
```

Preserve the notices in the signed ZIP. Run the following in a fresh archive directory after a successful export. Verify the extracted payload before publishing the two files in `dist`.

```sh
set -e
mkdir dist
ditto -x -k ../Scubadive-macOS-arm64-DeveloperID.zip original
mkdir stage
for item in LICENSE THIRD_PARTY.md notices qr-license.txt; do
  ditto "original/$item" "stage/$item"
done
ditto notarized/Scubadive.app stage/Scubadive.app
zip=Scubadive-macOS-arm64.zip
ditto -c -k --norsrc stage "dist/$zip"
ditto -x -k "dist/$zip" check
codesign --verify --deep --strict --all-architectures check/Scubadive.app
xcrun stapler validate check/Scubadive.app
spctl --assess --type execute --verbose=2 check/Scubadive.app
syspolicy_check distribution check/Scubadive.app
(cd dist && shasum -a 256 "$zip" > "$zip.sha256")
```
