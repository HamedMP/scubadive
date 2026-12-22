# Start a Live call on your computer

Scubadive Live lets you talk directly to GPT-Live on Mac, Windows or Linux. This experimental feature ships with [Mac alpha.7](/docs/installation). Windows and Linux clients are available from source.

**Mac alpha.7** turns on primary-screen sharing and local call history by default. Check both settings before starting.

## Prepare for your first call

You’ll need an OpenAI API project with access to GPT-Live 1.2 and GPT-6 Luna. On Mac preview build 35, you can also choose GPT-6.2 Sol or GPT-6.3 Astra under **Settings → Assistant → Backend model**. This changes which model plans tasks on your next Mac call. The project pays for voice, optional video and delegated tasks. WebRTC setup can incur a charge even if the connection fails. Check your project’s usage before retrying.

- **Mac.** Install the [signed Mac app](/docs/installation). A regular Mac microphone works without an audio driver. Open **Getting started** in the main window to check permissions. Open **Settings → Live**, enter your OpenAI API key and choose **Save in Keychain**. Scubadive stores the key only in this Mac’s Keychain and reuses it automatically. Saving the key never starts a call. Choose **Forget saved key** to remove it.

![Mac Live settings with a saved key, call duration, Live mode and caption controls.](/shots/settings.png "Mac preview shown. Check the screen-sharing switch before you start.")

- **Windows or Linux.** Open the native desktop app. Enter an API key for this call or use a saved key. Saving is optional on these platforms. Linux needs PortAudio and Qt system libraries. Screen sharing and desktop actions require X11 on Linux.

To run the Windows or Linux app from the repository with Python 3.12 and uv, use these commands.

```sh
cd desktop
uv sync --frozen --python 3.12
uv run --frozen python main.py
```

## Try voice first

1. Plug in headphones to reduce echo. Choose your usual microphone and speakers in system settings.
2. Turn off **Share primary screen and allow actions** on Mac, or **Share primary screen and review actions** on Windows and Linux. Leave browsing and remembered locations off. In Mac alpha.7, the app remembers your screen-sharing choice. To skip local transcripts too, open **History** and turn off **Save future sessions**.
3. Choose **Start Live** and allow microphone access. On Mac, you can start directly from Home or Settings once configured. Try “Help me plan a 20-minute walk before lunch.”
4. Choose **Mute** to pause your microphone. The call and any video continue. Choose **End Live** to finish. In Mac build 37, the clock counts up by default. Set **Settings → Live → Call duration** to 10, 30 or 60 minutes for an automatic stop. Earlier versions stop after ten minutes. OpenAI can still end a session.

In Mac alpha.7, the mask stays beside the notch while Scubadive is running. Hover to reveal **Start Live** or **Set up Live**. Hovering alone never starts a call. On displays without a notch, use the floating controls below the menu bar. In older previews, **Talk or type** leaves your microphone setting unchanged.

On a Mac with multiple displays, build 19 moves the controls to the display under your pointer. **The shared screen stays on the primary display**, even when the controls appear on an external monitor. OpenAI can receive video and snapshots of that screen during sharing. Desktop actions require approval by default.

In Mac preview build 72, hover over the bubble’s edge during a call to reveal **Talk or type**. The bar stays visible while you hover over it or type. Captions look for open space on the display. You can ask Live to move them.

Say “Copy a screenshot of the bubble and Talk or type.” Scubadive copies only those controls to your clipboard as a transparent image. The desktop and your draft stay out of the picture.

## Hide apps from sharing

In Mac build 53, end Live and disconnect the phone, then choose **Settings → Privacy → Hide an app…**. Select the app in Applications. Its windows will be excluded from screen video, tool snapshots and paired phone views. Remove it from the list to share it again.

Other apps can still show copies, notifications or previews. Hidden windows can reveal windows behind them. Use voice only to keep the whole screen private.

## Give a task its own screen

In Mac preview build 52, click the display icon in the Live controls to move work into a separate Scubadive workspace. During longer requests, **Give it a screen** can appear after 12 seconds. **Not now** dismisses the offer for this call. Wait for any current Mac action or review to finish before switching.

Scubadive pauses Mac video and desktop input. The call stays connected and billable, and your microphone setting stays the same. The workspace can read public pages, update Canvas and use connected read-only tools. If you left separate browsing off, each new web address needs approval. Open Mac apps stay where they are. Tasks that still need those apps pause.

Hover over the notch to see the workspace, or click the floating workspace button on a display without a notch. **Bring it here** restores the workspace windows and resumes primary screen sharing and actions. **Stop** ends Live. This feature is for calls started on the Mac.

## Type a quiet request

In Mac preview build 23 and later, choose **Text** on Home or click the floating mask during a call. The input stays below the notch. Return sends your message and Escape releases keyboard focus. Text mode silences the microphone and spoken replies. Video, actions and billing continue. Choose **Voice** to return to speaking.

## Choose the controls and replies

In Mac preview build 27, open **Settings → Shortcuts → Placement**. **Automatic** uses the notch and hides the menu bar icon. On displays without a notch it shows the floating mask and menu bar icon. Choose **Menu bar only**, **Bubble only** or **App only** to keep a fixed preference. App only leaves the Dock and shortcuts available. During a call you can still see the controls.

Use the speaker button at the bottom right of Home for ocean sounds. They start off muted and pause during calls. This button is separate from spoken replies.

Under **Settings → Assistant**, choose **Patient** to give yourself time to pause or correct a request. **Quick** is the default for new setups. **Balanced** allows a longer pause. Existing speech settings are preserved. In **Model and game options**, Fast reduces reasoning effort. Priority also requests paid priority processing for your next Mac or paired phone call. This costs extra and requires model and project access. [Mac actions](/docs/screen#choose-when-live-asks-on-mac) controls when you see an approval.

In Mac preview build 30, choose **Talk & read** on Home. Speak a request like “Open my browser.” Live shows only its written replies. Use the speaker in the floating controls to hear replies for this call. Your next call in this mode starts silent. Your mic, video and billing are independent of reply volume.

In Voice mode, turn off **Show captions in voice mode** to hide both speakers’ words. This setting leaves **History** unchanged. Mac screenshots can include captions, Canvas and History, so check what’s visible before sharing a screenshot.

## Review a call in Mac alpha.7 and later

Open **History** and select a session. Saving starts with new Mac Live calls, including [Mac control from iPhone](/docs/phone-live). Earlier calls and phone-only camera conversations do not appear.

- **Transcript** shows available text from you and Live, including typed prompts. Some words may be missing.
- **Activity** shows tool requests, approvals, results and errors. When you share your screen, it also shows foreground apps with approximate timestamps.
- **Diagnostics** shows technical events stored on this Mac. **Copy diagnostics** copies a report without transcripts or app names. Review it before sharing.

After ending Live, turn off **Save future sessions** to stop adding entries. Existing entries stay on the Mac. Use the trash icon to delete one call or choose **Clear all history…** to remove all entries. Read [what History saves](/docs/privacy#local-history) before using a shared Mac.

## Mac keyboard shortcuts

Go to **Settings → Shortcuts** to turn on **Enable global shortcuts for Live and handoff**. Starting can activate your microphone, use the sharing options you chose and bill your OpenAI project. The start shortcut stays off until you enable it.

In Mac preview build 47, click any shortcut and press a new combination with Control, Option or Command. Escape cancels. Scubadive saves changes immediately and checks for duplicates and unavailable global shortcuts. A global shortcut can still override an app’s local shortcut. **Restore defaults** resets all four together.

| Action | Default shortcut |
| --- | --- |
| Start or stop Live (Mac preview build 32) | Control + Space |
| Hand off at the cursor (Mac preview build 47) | Control + S |
| Mute or unmute during a call | Control + Option + M |
| End Live | Control + Option + Escape |

Select text in a supported editor and press **Control + S**. Review the selection and type your request. Return sends it to Live. Escape closes the draft. In Mac preview build 51, you can also press the shortcut without selecting text. Start typing or click the orange mask beside the caret. Click **Ask…** at the top for a follow-up or the square stop button to end Live. If you use Control + S in a terminal, choose a different handoff shortcut.

Keep Scubadive running to use the shortcuts in other apps. Mute and End Live register during a call even if you leave the start shortcut off. If a shortcut is unavailable, check for conflicts in macOS Keyboard settings and choose **Retry shortcuts**. You can still use the bubble.

## Choose what Live can do

- Ask for a [checklist or sketch on Mac](/docs/canvas) without sharing your display.
- Ask “Open my browser” and review the launch prompt if it appears. Your regular browser may restore tabs from your profile.
- For a separate Mac reader, enable **Browse in a separate Scubadive window** before starting. Approve each suggested public HTTPS address. Live can then read the title and short excerpts and scroll without further prompts. Use the final address because the reader rejects redirects. Ending the call closes the reader.
- To ask about an app or request clicks and typing, review [screen sharing and approvals](/docs/screen) first.

For a call on your phone, follow [Start Live from your iPhone](/docs/phone-live). See [privacy and saved credentials](/docs/privacy) before using a shared computer.
