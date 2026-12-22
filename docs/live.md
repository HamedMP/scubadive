# Scubadive Live

[Mac alpha.7](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.7) includes experimental Live. Windows and Linux clients are available from source. Use your own paid OpenAI API project with access to GPT-Live 1.2 and GPT-6 Luna. To talk on an iPhone, authorize one call on a paired Mac. The hosted invite service is unavailable.

Check [model pricing](https://developers.openai.com/api/docs/models/gpt-live-1.2) before starting. Video and delegated work can increase usage, and [WebRTC initialization can incur a charge](https://developers.openai.com/api/docs/guides/voice-webrtc?api=live) even when setup fails. Mute keeps the call and any video running. Choose **End Live** to stop. Mac build 37 defaults to **No timer**. Set an optional 10-, 30- or 60-minute cutoff in **Settings → Live → Call duration**. Mac control from iPhone build 17 uses the same setting. Earlier builds, standalone iPhone calls and the Windows/Linux preview retain their ten-minute cutoff. [OpenAI can expire the session](https://developers.openai.com/api/docs/guides/live-conversations) independently. Scubadive never restarts a paid call automatically.

## Start a desktop call

On Mac, launch [Scubadive](../mac/Menu/README.md) from the Dock. Choose **Getting started** in Home to check permissions and find the iPhone setup guide. The guide never starts a call or asks for your key.

In **Settings → Live**, enter your OpenAI API key and choose **Save in Keychain**. Scubadive automatically reuses the saved key. Saving it or reopening the app never starts a call. On Windows and Linux, enter a key for one request or choose a saved key. Review screen sharing, browsing and remembered locations. Turn these off for a voice-only call. Choose **Start Live**. On Mac, starting from Home or Settings takes you straight to the call controls once configured. Headphones help prevent echo. Try “Tell me what you can help me with in one sentence.”

**Mac build 19 preview.** Calls started on the Mac share the primary screen by default. With the required permissions, OpenAI receives live video and can request snapshots. Hide private windows and notifications before starting. Review is on by default. Build 23 offers optional routine actions below. For voice only, turn off **Share primary screen and allow actions** before you start. Scubadive remembers your choice. This setting is separate from sharing with a paired phone.

On Mac, **Settings → Shortcuts** lets you opt in to starting and stopping Live from another app with **Control + Space** by default. Click any shortcut and press a new combination to change it. Escape cancels the edit and **Restore defaults** resets all four shortcuts. Starting this way can turn on your microphone, use your sharing settings and incur charges. During a call, **Control + Option + M** toggles mute and **Control + Option + Escape** ends Live.

| Platform | API key storage |
| --- | --- |
| Mac | The key is stored only in this Mac’s Keychain. Choose **Forget saved key** before saving a replacement. |
| Windows | **Remember this key in secure system storage** saves or replaces the current user’s local Windows Credential Manager entry when you start. |
| Linux | The same option uses the Secret Service keyring via `/usr/bin/secret-tool` (Ubuntu package `libsecret-tools`). A running, unlocked keyring is required for saved keys. |

Windows and Linux offer **Use saved key** at startup and **Forget saved key…** with confirmation. A failed save or load prevents the call from starting. Uncheck Remember to use an unsaved key. Removing a local copy does not revoke a key at OpenAI. Keep keys out of QR codes, build files and location hints.

### Voice and text on Mac (build 23 preview)

In preview build 30, choose **Talk & read** to give voice commands and see only written replies. The speaker button can enable audio for this call. The next Talk & read call starts silent. Hiding your words leaves History unchanged.

When you take over in another app, Live pauses desktop input. After about 1.4 seconds without clicks, scrolling, dragging or typing, it refreshes the screen before continuing. Use **End Live** to stop. If you ask for a saved Wi-Fi password, the Mac can offer to end Live and open Passwords so you can finish privately.

Choose **Voice** or **Text** on Home before starting. During a Mac call, hover over the edge of the floating dive mask to reveal **Talk or type**. Move onto the bar to keep it open. It hides when you leave and the text field no longer has focus. Click the mask to switch modes. Scubadive remembers your last choice. **Text** silences replies and keeps your mic off. It shows the latest exchange even when voice captions are off. Captions prefer quieter areas of the shared display. Ask for a specific position to override automatic placement. Press Return to send and Escape to release the keyboard. In voice mode, click the speaker to keep voice input and silence the model. The microphone button mutes your own voice.

Ask “Copy a screenshot of the bubble and Talk or type” during a Mac call. Scubadive reveals the controls and copies just those two panels as a transparent image to your clipboard. Your draft, desktop, captions and approvals stay out of the picture. The tool returns only the copy status to the model.

Text mode uses the same paid Live session. It does not turn off screen sharing or prevent OpenAI from generating audio. End the call with the stop button or **Control + Option + Escape**.

Under **Settings → Assistant** you can change the following.

- **Backend model** (Mac preview build 35) chooses GPT-6 Luna, GPT-6.2 Sol or GPT-6.3 Astra for the next call on this Mac, including Mac control from a paired iPhone. Luna is the default. Check project access and pricing before switching. GPT-Live 1.2 continues to handle voice and video. Phone-only calls use Luna.
- **Model speed** adjusts reasoning effort on the next call for delegated tasks. Fast uses low effort, Default leaves the API default unchanged, and Deliberate uses high effort. Priority combines low effort with paid priority processing for the selected backend, including paired phone calls. It requires project and model support. History records the processing tier returned by the API. [OpenAI's delegation guide](https://developers.openai.com/api/docs/guides/live-delegation#reduce-backend-latency) explains the latency trade-off.
- **Mouse speed** sets the pace of pointer movements. Preview the pointer without sending input or starting a call. A native app launch has no click target, so it shows no cursor animation.
- **Mac actions** remembers your choice between calls. Choose **Ask every time**, **Routine actions**, **Guided** or **Hands-free**. Routine actions cover browser and built-in app launches, pointer movement, scrolling and plain insertion in TextEdit. In Mac build 38, enable **Settings → Live → Allow Hands-free from this phone** for the remembered phone. On iPhone build 18, choose **Hands-free** before starting Live. Choose **Ask every time** to restore reviews.
- **Custom instructions** apply to calls started on the Mac. They are stored in local preferences and sent to OpenAI at startup. Keep them brief and leave out secrets. Instructions cannot change access permissions.

In Mac build 41, **Hands-free** can act on a short spoken request to open your default browser, open Google or check free disk space. Build 42 also recognizes “Open 2048” and opens play2048.co in your default browser. These shortcuts require a screen call started on the Mac. They wait for a brief pause after the last transcript fragment. The Mac sends the result to Live. Your browser determines whether a link opens in a new tab or window. History shows the time from the last fragment to the result, excluding speech recognition.

If the backend starts a response and then goes quiet, the Mac drops late actions after 20 seconds on Fast and Priority or 60 seconds on other speeds. This leaves the call open. When you stop a Mac screen call, local audio and video stop immediately and the connection waits up to 15 seconds in the background for the server to acknowledge closure.

In Mac preview build 32, **Guided** keeps the previous Hands-free behavior. It recognizes common navigation and draft fields and reviews unfamiliar targets. **Hands-free** is a separate choice. On screen-enabled Mac calls it runs clicks, typing, replacements, shortcuts, launches and workspace visits without action cards. Wrong input can change data or submit a form. Stay at the Mac. Move the mouse to pause, or press the enabled start shortcut again to end Live. Phone reviews, private handoffs and saved memory have separate controls. Run `./scripts/test-live-routing.sh` on macOS to check approval rules and synthetic events without starting a call.

The pointer follows the display refresh rate. Its label shows the action, such as “Moving window” or “Right click”. It fades about a second after the last action. Scubadive sends pointer actions to the active app window or uses Accessibility directly. It leaves your Mac cursor in place. Focus is still shared, and moving your mouse pauses Hands-free. Some apps and system gestures, such as revealing a hidden Dock, require the system pointer.

<img src="images/mac-action-pointer.png" alt="Coral pointer and Moving window label" width="300">

### Try a Mac task

Hover over the camera cutout and choose **Start Live**, or use the Live page. Disable the light trackpad tap in **Settings → Shortcuts**. A voice-only call checks your selected audio devices before connecting. If Apple voice processing fails, Scubadive retries once on the same devices without echo cancellation. Use headphones if you hear echo.

For computer use, check that **Share primary screen and allow actions** is on before starting. Hide private windows first. You can try these requests in an empty TextEdit document.

- “Write two sentences about the ocean here.” Review the proposed text and app, then choose **Insert text**. A selection will be replaced. If the editor, selection or text changes during review, the edit is cancelled.
- “Draw a wave on Canvas.” This creates a separate drawing.
- “Drag that shape to the right.” Check the path over the screenshot before approving. Stopping a drag releases the mouse at its current position.

Multiline insertion requires a supported native document exposing an editable text area to macOS Accessibility. The limit is 6,000 UTF-8 bytes per edit. Scubadive compares document contents locally to check the change. Check the document before retrying an unverified edit. Short single-line typing in other apps uses the separate computer action preview.

## Control your Mac from iPhone

Follow [phone setup](pages/phone-live.md). Starting with Mac build 17 and iPhone build 14, the phone handles microphone audio and forwards the primary display feed over WebRTC. The Mac uses the [sideband WebSocket](https://developers.openai.com/api/reference/resources/live/sideband-websocket) for tool calls and screenshot results. Neither the OpenAI API key nor authority to send tool results is delegated to the phone. Approvals travel over the authenticated pairing link. This mode currently targets one Mac at a time.

## Start a camera conversation with Mac alpha.7

1. Build the [iPhone app](../ios/README.md) and install Mac alpha.7 with a separate virtual microphone driver. [Pair](guide.md) through the Mac’s WebRTC website pairing option. Stay connected, mute the phone-to-laptop feed and bring the iPhone app to the foreground. Private HTTPS, Tailscale and the browser receiver cannot authorize Live.
2. On the Mac, open **Settings → Live** in Scubadive. If you haven’t saved a project key yet, choose **Save in Keychain** after entering it. Choose **Allow one phone call**. Keep the app running. Cancel an unused grant there if needed.
3. On iPhone, choose **Scubadive Live → Paired Mac**. Check any location hint, then tap **Start Live** within two minutes. One valid setup request consumes the grant even if connection fails. Authorize again for a retry.
4. Choose **Share camera** to send rear-camera video. End the call on the iPhone. Leaving the app ends Live, even if background audio is enabled for pairing.

The Mac’s project pays. The phone sends WebRTC setup details and the optional hint through the paired relay. The Mac authenticates the request and returns connection details. Voice, optional camera video and replies flow directly between the phone and OpenAI. The phone receives no OpenAI API key, desktop tools or Mac screen through Live. The existing pairing remains a separate permission. Disconnecting the relay or cancelling authorization cannot end a call already established.

**Hosted preview** is a source-only alternative. The [optional broker](../cloud/README.md) has not been deployed for this preview. It would require a single-use invite from a trusted host who pays for usage. A pairing code or an API key cannot substitute for that invite.

## Talk or type on Mac

During Live on a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar. Use the microphone button to mute. Click **Talk or type** to type a request of up to 2,048 UTF-8 bytes. Return sends the request to the same [Responses delegation](https://developers.openai.com/api/docs/guides/live-delegation#accept-typed-input) as a user message. Escape cancels. Typing leaves the current microphone setting unchanged. Choose the square to stop. The clock shows elapsed time, or time remaining if you set a timer.

## What you can ask for

- **Open the default browser.** Even with sharing off, ask “Open my browser.” By default, review the local prompt for each launch. The `open_browser` function takes no arguments. macOS activates the registered browser app, which may restore existing tabs. Windows and Linux request `about:blank` in a recognized default browser. Custom handlers and some sandboxed installations are unsupported. A launch request cannot verify which page appeared.
- **[Mac Canvas](pages/canvas.md)** works without desktop control. Ask for a checklist, a draft or a layered drawing. Mac build 39 adds solid RGB fills and strokes, curves and SVG export. Use × to hide the page or the trash button to clear it. Local edits stay on the Mac. Save them before replacing a page. An update supports up to 96 marks and 16 KiB per completed page. Paths use M, L, H, V, Q, C and Z commands, including relative forms, with up to 256 segments and 4 KiB per path. Raw SVG markup, scripts and external resources are excluded.
- **Mac background reader.** Enable **Browse in a separate Scubadive window** before starting. Approve each requested public HTTPS address, or enter an address yourself. This gives Live access to the page title and bounded text excerpts, including pages you open there. Read and scroll requests need no additional approval. The reader uses an ephemeral, separate window and sends no keyboard or pointer input to your other apps. It fetches HTML up to 2 MB, rejects redirects and omits forms, scripts and external resources. Sign-ins, interactive sites and JavaScript-rendered pages may not work. Use the final public URL directly. Ending Live closes it.
- **Desktop input.** Enable **Share primary screen and allow actions** on Mac or **Share primary screen and review actions** on Windows or Linux X11. Grant required OS permissions. Close sensitive windows, silence notifications and focus a scratch document. Ask “Type hello in this blank document.” Check the screenshot, numbered targets and exact input before choosing **Allow once**. On Mac preview build 22, declining cancels the proposed input and lets you continue the call. Earlier builds, Windows and Linux end the call on declined desktop input.

**Stay nearby.** Sharing sends live primary-display video and permits screenshots without another prompt. By default, each pointer or keyboard batch requires approval against a screenshot less than 20 seconds old. Targets can move even while the same app stays focused. Keep terminals, password managers and payment pages closed. Stop before locking or leaving the computer. Wayland input and secure desktops are unsupported. Linux screen saver detection cannot identify every lock screen.

## Build on Windows or Linux

Use Python 3.12 and uv. Linux needs X11 for sharing, PortAudio and Qt system libraries. See [the desktop workflow](../.github/workflows/desktop.yml) for Ubuntu packages. From the repository root run

```sh
cd desktop
uv sync --frozen --python 3.12
uv run --frozen python main.py
```

For offline checks and a local unsigned bundle run

```sh
uv run --frozen python -m pytest -q
uv run --frozen python main.py --self-test
uv run --frozen python build.py
```

The app lives in `desktop/dist/Scubadive/`. Keep its libraries alongside the executable. Build on each target OS. On Linux, `uv run --frozen python x11_smoke.py` starts a private Xvfb server, types a fixed string into its own test editor and verifies the before and after images. These tests require no OpenAI account. The Apple tests are in [CI](../.github/workflows/ci.yml) and the [iOS simulator smoke checks](../ios/Scubadive/SimulatorSmoke.swift).

## How a request becomes an action

1. The native clients use the [Live API](https://developers.openai.com/api/docs/guides/live-conversations) and wait for `session.started`. Mac voice-only sessions use WebSocket and 24 kHz mono PCM. Mac screen calls, iPhone and the Qt apps use WebRTC with an ordered events channel. Mac preview build 34 and later target up to eight frames per second on local screen calls. The browser pairing channel stays separate.
2. GPT-Live handles conversation and visual questions. [Responses delegation](https://developers.openai.com/api/docs/guides/live-delegation) uses the selected backend for tasks, with GPT-6 Luna as the default. The Mac keeps listening while tools run. It handles one desktop request at a time so focus changes and clicks stay in order. Desktop clients offer screen input only when sharing is enabled. Mac preview build 22 uses the strict function `mac_desktop` because the built-in computer tool rejected delegations containing multiple video frames. Windows and Linux still use the built-in tool. The Mac’s separate reader requires its own opt-in. Memory tools are available only with memory enabled.
3. The app reads completed calls inside `response.event`, rejects duplicate execution and blocks pending safety checks. A screenshot establishes the coordinates. On Mac build 22 each snapshot has a session-local frame ID. A stale ID gets a new snapshot without executing the input. The driver validates up to eight actions, shows an approval preview, then checks the foreground process and display before sending input. Supported actions include click, double-click, move, scroll, keypress and short single-line text. There is no shell tool.
4. The app returns a JPEG of the resulting screen or a JSON function result, matching the original call ID. It sends `response.item.create` followed by `response.create` so the backend can verify progress. On Mac preview build 36, a single delegation can make 48 tool calls. The Mac then pauses that task and keeps the conversation open. Separate requests no longer share a 12-snapshot budget. Each delegated desktop response has a 2,048-token output budget.
5. Ending the call stops local media and cancels pending approvals. If the service does not confirm closure, check account usage before retrying.

## Review Mac calls in History (build 19 preview)

Open **History** on the Mac to review a call. Saving is **on by default** for new Mac Live calls, including iPhone calls that control your Mac. For those calls, the Mac records events it receives over the sideband connection. Phone-only calls stay out of History even when this Mac authorized them. Earlier calls cannot be added retroactively.

- Choose **Transcript** to read the available text of what you and Live said, alongside typed prompts. Captions disappear from the call controls, but the saved text remains. Some words may be missing.
- Choose **Activity** to follow the timeline of tool requests, approval decisions, results and errors. Screen-enabled calls also show the foreground apps with approximate timestamps.
- End Live before changing or deleting history. Turn off **Save future sessions** to prevent new entries. Use the trash icon to delete one call, or choose **Clear all** to remove every session, including those hidden by a search.

History is stored locally. Optional memory lookups can share matching requests with OpenAI. It does not intentionally save raw audio, screenshots, video or API keys. The text can still reveal private details or secrets. History and remembered locations are separate. Deleting one leaves the other intact.

### Troubleshoot a call

Build 35 records the selected backend and reasoning effort. To compare configurations, start a new call for each one and repeat the same task from the same starting screen. Compare **Response start to tool request** with **Tool returned**. The first interval measures time between incoming backend events. The second covers local execution, including any review and screen capture. Neither includes the time it took Live to hear and delegate the request. Direct spoken 2048 moves bypass the backend and have a separate queue timer.

Diagnostic events stay on your Mac. Choose **Copy diagnostics** to put a report on your clipboard. The report excludes transcripts and app names. Review it before sharing.

## Memory and context

In Mac build 45, enable **Settings → Assistant → Use memory on this Mac**. You can use any combination of three sources.

- **Save preferences I teach Live** in Mac build 53 is off by default. With History enabled, it saves recognized caller preferences and browser tab corrections after calls. A paired call also needs its memory permission. With History recall enabled, **Learn from recent Mac calls** imports from up to 20 Mac screen calls in the last 30 days. Review **Saved notes** to forget a lesson. Deleting its source call does not delete a saved note.
- Try “Next tab” followed by “For tabs use Command Option Down.” On subsequent calls “Next tab” uses that browser’s saved shortcut. The supported pairs are ⌥⌘↓ and ⌥⌘↑, ⇧⌘] and ⇧⌘[, and Control-Tab and Control-Shift-Tab. A named key combination overrides this preference. Short standalone tab commands on Mac Hands-free calls can run locally after a brief pause.
- **Saved notes** hold up to 64 preferences or locations of 160 UTF-8 bytes each. Try “Remember that I keep meeting notes in Obsidian.” Review the proposed note or add it yourself. Forget individual notes or clear them all.
- **Learn from writing apps** lets you select TextEdit, Notes, Pages, Word, iA Writer, Byword or Bear. Grant Accessibility to Scubadive. While Live is idle and the Mac is unlocked, Scubadive checks every 15 seconds for a short visible line near the caret after a pause in typing. It skips protected fields and filters likely secrets, links and numbers. Filters can miss private text. Choose only apps where you are comfortable with this. In build 48, **Settings → Privacy → Pause** suspends new excerpts for 15 minutes, an hour or until you resume. Turn an app off to pause both collection and recall. Screen sharing during calls is independent. Review or delete captured lines separately.
- **Recall recent requests from History** searches eligible user requests from the last 30 days of saved calls. Try “Pick up where we left off.” Deleting a call removes it as a source. The lookup excludes assistant replies, tool output and screen images.

The Mac stores notes and up to 100 captured lines in `~/Library/Application Support/Scubadive/Memory/memory.sqlite3`. Each record’s content is encrypted with AES-GCM using a device-only Keychain key. Row IDs and record types are visible. Captured lines expire after 30 days and are pruned on use. Saved notes persist until forgotten.

Live can request up to two matches per lookup and four distinct results per call. Matching runs locally using keywords and recency. Matching text goes to OpenAI. Treat results as clues that may be outdated. A note never authorizes an action. **Share memory with this paired phone** separately permits lookups during Mac control from the current pairing.

Windows and Linux keep up to eight confirmed hints in preferences. For a standalone iPhone call, a manually written hint of up to 300 UTF-8 bytes goes to the selected host and OpenAI at startup, even without saving. **Remember** stores it on the phone for future calls. **Clear** removes it.

### Hand off a task at the cursor

In Mac preview build 51, enable global shortcuts in **Settings → Shortcuts**. Select a paragraph in an editor, press **Control + S** and type “Turn this into a checklist.” Scubadive reads the selection through Accessibility where supported. You can edit or remove it before sending. If the editor does not expose a selection you can still type a request. Sending starts a paid Text call with your current screen preference or uses your active Mac call. Escape dismisses the draft. Choose another shortcut if you use Control + S in a terminal.

With no text selected, press **Control + S**. Type your request straight away or click the orange mask to open the request box. If the editor can’t give Scubadive a precise insertion point, the box opens directly. Your request goes to Scubadive. The source field stays unchanged unless Live carries out an edit.

Press Return to send or Escape to cancel. Once you send, the mask at the caret disappears. The control at the top shows the current activity. Click **Ask…** to continue or the square stop button to end the paid call. The display icon means screen sharing is on.

<img src="images/mac-handoff.png" alt="Scubadive composer with a selected sentence ready for editing" width="342">
<img src="images/mac-handoff-writing.png" alt="Scubadive mask to the left of the caret in a sample message field" width="256">

### Direct tools

During a screen-enabled Mac call, ask for free disk space, battery status, local time, macOS version or the Wi-Fi network. These tools can answer without navigating the screen, including from a paired iPhone. macOS can hide the network name. Normal video sharing continues.

From the Mac, ask “Find names containing budget in Downloads” or “Run my Morning Briefing shortcut.” Approve each request locally. Search looks only at top-level names in Desktop, Documents or Downloads. A named Apple Shortcut runs without opening Terminal and may change files, send data or keep running after the call. There is no general shell access.

To look up messages or events directly, [connect Google Calendar or Gmail](google-tools.md). Each lookup requires approval. Paired iPhone access has its own switch.

### Memory design references

[Goldfish describes foreground Accessibility reads and local storage](https://docs.goldfish.sh/privacy/), a [cursor shortcut](https://docs.goldfish.sh/guides/the-goldfish-key/) and [local access for AI clients](https://docs.goldfish.sh/guides/ai-clients/). Scubadive uses its own SQLite implementation with a per-editor opt-in. The public description does not specify the ranking algorithm.

The [Goldfish Mac download](https://goldfish.sh/) examined for this comparison was version 0.1.80 for Apple silicon. Its bundle includes separate UI, background, speech and MCP executables. The main executable contains Tauri and WebKit references. The background helper references Accessibility selection ranges, range bounds, SQLite and FTS5. These are clues about the implementation. They do not establish which queries run or how results are ranked.

Goldfish documents [a tap to write and a caret indicator while working](https://docs.goldfish.sh/guides/the-goldfish-key/) and [a command bar for edits](https://docs.goldfish.sh/guides/edit-mode/). Scubadive uses a native, nonactivating AppKit panel. It opens on an explicit shortcut, keeps the source app in front and waits for Send. It uses the original caret bounds without continuously reading the field. The Live controls can end the call, including an existing one.

[Mem0](https://docs.mem0.ai/core-concepts/memory-operations/add) extracts facts from conversations. [Graphiti](https://github.com/getzep/graphiti) tracks how relationships change over time. [Claude-Mem](https://github.com/thedotmack/claude-mem) compresses observations across coding sessions. Scubadive keeps short, reviewable excerpts and performs lookup without a separate model call or external memory service.

## Design references

See the [comparison of memory, cursors and background execution](freefall-comparison.md) and [Computer use research](computer-use-research.md) for the comparison and suggested reliability tests.

The [colonelpanic8 Freefall project](https://github.com/colonelpanic8/freefall) informed the platform-specific capture and input boundary. [Walid Boulanouar's Freefall project](https://github.com/walidboulanouar/freefall) informed local approval and memory design. Scubadive uses the public Live endpoint and its own clients. Neither reference service runs as a dependency.
