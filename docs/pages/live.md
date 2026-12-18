# Start a Live call on your computer

Scubadive Live lets you talk directly to GPT-Live on Mac, Windows or Linux. This experimental feature ships with [Mac alpha.5](/docs/installation). Windows and Linux clients are available from source.

## Prepare for your first call

You’ll need an OpenAI API project with access to GPT-Live 1.2 and GPT-6 Luna. The project pays for voice, optional video and delegated tasks. WebRTC setup can incur a charge even if the connection fails. Check your project’s usage before retrying.

- **Mac.** Install the [signed Mac app](/docs/installation). A regular Mac microphone works without an audio driver. Open **Getting started** in the main window to check permissions. Choose **Settings** in the same window to set up Live.
- **Windows or Linux.** Open the native desktop app. Linux needs PortAudio and Qt system libraries. Screen sharing and desktop actions require X11 on Linux.

To run the Windows or Linux app from the repository with Python 3.12 and uv, use these commands.

```sh
cd desktop
uv sync --frozen --python 3.12
uv run --frozen python main.py
```

## Try voice first

1. Plug in headphones to reduce echo. Choose your usual microphone and speakers in system settings.
2. Enter your API key in the masked field. On Mac, use it once or choose **Save in Keychain**. Turn on **Use key saved in Keychain** to reuse a stored key. **Forget saved key** removes the local copy. Leave screen sharing, browsing and remembered locations off for the first call.
3. Choose **Start Live** and allow microphone access. On Mac, you can start directly from Home or Settings once configured. Try “Help me plan a 20-minute walk before lunch.”
4. Choose **Mute** to pause your microphone. The call and any video continue. Choose **End Live** to finish. The ten-minute timer is a local safeguard and cannot guarantee a spending limit.

On a MacBook with a display notch, hover over the notch during Live to reveal controls. On displays without a notch, use the floating controls below the menu bar. Choose **Talk or type** to enter a request. Return sends a typed request and Escape cancels it. Typing leaves the microphone setting unchanged.

## Mac keyboard shortcuts

Go to **Settings → Shortcuts** to turn on **Enable global shortcut to start Live**. Starting can activate your microphone, use the sharing options you chose and bill your OpenAI project. The start shortcut stays off until you enable it. If macOS uses Control + Space to switch input sources, choose Control + Option + Space instead.

| Action | Keys |
| --- | --- |
| Start Live | Control + Space |
| Mute or unmute during a call | Control + Option + M |
| End Live | Control + Option + Escape |

Keep Scubadive running to use the shortcuts in other apps. Mute and End Live register during a call even if you leave the start shortcut off. If a shortcut is unavailable, you can still use the bubble.

## Choose what Live can do

- Ask for a [checklist or sketch on Mac](/docs/canvas) without sharing your display.
- Ask “Open my browser” and review the launch prompt. Your regular browser may restore tabs from your profile.
- For a separate Mac reader, enable **Browse in a separate Scubadive window** before starting. Approve each suggested public HTTPS address. Live can then read the title and short excerpts and scroll without further prompts. Use the final address because the reader rejects redirects. Ending the call closes the reader.
- To ask about an app or request clicks and typing, review [screen sharing and approvals](/docs/screen) first.

For a call on your phone, follow [Authorize iPhone Live](/docs/phone-live). See [privacy and saved credentials](/docs/privacy) before using a shared computer.
