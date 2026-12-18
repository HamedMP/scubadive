# Scubadive Live

[Mac alpha.6](https://github.com/HamedMP/scubadive/releases/tag/v0.1.0-alpha.6) includes experimental Live. Windows and Linux clients are available from source. Use your own paid OpenAI API project with access to GPT-Live 1.2 and GPT-6 Luna. To talk on an iPhone, authorize one call on a paired Mac. The hosted invite service is unavailable.

Check [model pricing](https://developers.openai.com/api/docs/models/gpt-live-1.2) before starting. Video and delegated work can increase usage, and [WebRTC initialization can incur a charge](https://developers.openai.com/api/docs/guides/voice-webrtc?api=live) even when setup fails. Mute keeps the call and any video running. Choose **End Live** to stop. The clients have a ten-minute timer after startup. It cannot enforce a spending limit.

## Start a desktop call

On Mac, launch [Scubadive](../mac/Menu/README.md) from the Dock. Choose **Getting started** in Home to check permissions and find the iPhone setup guide. The guide never starts a call or asks for your key.

In **Settings → Live**, enter your OpenAI API key and choose **Save in Keychain**. Scubadive automatically reuses the saved key. Saving it or reopening the app never starts a call. On Windows and Linux, enter a key for one request or choose a saved key. Review screen sharing, browsing and remembered locations. Leave these off for a voice-only call. Choose **Start Live**. On Mac, starting from Home or Settings takes you straight to the call controls once configured. Headphones help prevent echo. Try “Tell me what you can help me with in one sentence.”

On Mac, **Settings → Shortcuts** lets you opt in to starting Live with **Control + Space** or **Control + Option + Space** from another app. Starting this way can turn on your microphone, use your sharing settings and incur charges. During a call, **Control + Option + M** toggles mute and **Control + Option + Escape** ends Live.

| Platform | API key storage |
| --- | --- |
| Mac | The key is stored only in this Mac’s Keychain. Choose **Forget saved key** before saving a replacement. |
| Windows | **Remember this key in secure system storage** saves or replaces the current user’s local Windows Credential Manager entry when you start. |
| Linux | The same option uses the Secret Service keyring via `/usr/bin/secret-tool` (Ubuntu package `libsecret-tools`). A running, unlocked keyring is required for saved keys. |

Windows and Linux offer **Use saved key** at startup and **Forget saved key…** with confirmation. A failed save or load prevents the call from starting. Uncheck Remember to use an unsaved key. Removing a local copy does not revoke a key at OpenAI. Keep keys out of QR codes, build files and location hints.

## Start on iPhone with a Mac authorization

1. Build the [iPhone app](../ios/README.md) and install Mac alpha.6 with a separate virtual microphone driver. [Pair](guide.md) through the Mac’s WebRTC website pairing option. Stay connected, mute the phone-to-laptop feed and bring the iPhone app to the foreground. Private HTTPS, Tailscale and the browser receiver cannot authorize Live.
2. On the Mac, open **Settings → Live** in Scubadive. If you haven’t saved a project key yet, choose **Save in Keychain** after entering it. Choose **Allow one phone call**. Keep the app running. Cancel an unused grant there if needed.
3. On iPhone, choose **Scubadive Live → Paired Mac**. Check any location hint, then tap **Start Live** within two minutes. One valid setup request consumes the grant even if connection fails. Authorize again for a retry.
4. Choose **Share camera** to send rear-camera video. End the call on the iPhone. Leaving the app ends Live, even if background audio is enabled for pairing.

The Mac’s project pays. The phone sends WebRTC setup details and the optional hint through the paired relay. The Mac authenticates the request and returns connection details. Voice, optional camera video and replies flow directly between the phone and OpenAI. The phone receives no OpenAI API key, desktop tools or Mac screen through Live. The existing pairing remains a separate permission. Disconnecting the relay or cancelling authorization cannot end a call already established.

**Hosted preview** is a source-only alternative. The [optional broker](../cloud/README.md) has not been deployed for this preview. It would require a single-use invite from a trusted host who pays for usage. A pairing code or an API key cannot substitute for that invite.

## Talk or type on Mac

During Live on a MacBook with a display notch, hover over the notch to reveal the controls. On displays without a notch, use the floating controls below the menu bar. Use the microphone button to mute. Click **Talk or type** to type a request of up to 2,048 UTF-8 bytes. Return sends the request to the same [Responses delegation](https://developers.openai.com/api/docs/guides/live-delegation#accept-typed-input) as a user message. Escape cancels. Typing leaves the current microphone setting unchanged. Choose the square to stop. The time shown is the remainder of the local ten-minute limit.

## What you can ask for

- **Open the default browser.** Even with sharing off, ask “Open my browser.” Review the local prompt for each launch. The `open_browser` function takes no arguments. macOS activates the registered browser app, which may restore existing tabs. Windows and Linux request `about:blank` in a recognized default browser. Custom handlers and some sandboxed installations are unsupported. A launch request cannot verify which page appeared.
- **Mac canvas.** Ask for a checklist, short note or simple diagram. Live can display and update this panel without granting desktop control. Hide it to keep it out of the way. The transparent canvas can stay open after a call. Choose **Aa** to write or the pen to sketch. Your local edits stay on this Mac and last until you replace or close the canvas. Copy the text or drawing before asking Live for another canvas. Use × to clear it.
- **Mac background reader.** Enable **Browse in a separate Scubadive window** before starting. Approve each requested public HTTPS address, or enter an address yourself. This gives Live access to the page title and bounded text excerpts, including pages you open there. Read and scroll requests need no additional approval. The reader uses an ephemeral, separate window and sends no keyboard or pointer input to your other apps. It fetches HTML up to 2 MB, rejects redirects and omits forms, scripts and external resources. Sign-ins, interactive sites and JavaScript-rendered pages may not work. Use the final public URL directly. Ending Live closes it.
- **Desktop input.** Enable **Share primary screen and allow actions** on Mac or **Share primary screen and review actions** on Windows or Linux X11. Grant required OS permissions. Close sensitive windows, silence notifications and focus a scratch document. Ask “Type hello in this blank document.” Check the screenshot, numbered targets and exact input before choosing **Allow once**. Declining a desktop input request stops the session.

**Stay nearby.** Sharing sends live primary-display video and permits screenshots without another prompt. Each input batch requires local approval against a screenshot less than 20 seconds old. Targets can move even while the same app stays focused. Keep terminals, password managers and payment pages closed. Stop before locking or leaving the computer. Wayland input and secure desktops are unsupported. Linux screen saver detection cannot identify every lock screen.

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

1. The native clients use the [Live API](https://developers.openai.com/api/docs/guides/live-conversations) and wait for `session.started`. Mac voice-only sessions use WebSocket and 24 kHz mono PCM. Mac screen calls, iPhone and the Qt apps use WebRTC with an ordered events channel. Desktop H.264 video targets up to four frames per second. The browser pairing channel stays separate.
2. GPT-Live handles conversation and visual questions. [Responses delegation](https://developers.openai.com/api/docs/guides/live-delegation) invokes GPT-6 Luna for tasks. Desktop clients expose the computer tool only with screen sharing enabled. The Mac’s separate reader requires its own opt-in. The strict functions `remember_location` and `find_location` are available only with memory enabled.
3. The app reads completed calls inside `response.event`, rejects duplicate execution and blocks pending safety checks. A screenshot establishes the coordinates. The driver validates up to eight actions, shows an approval preview, then checks the foreground process and display before sending input. Supported actions include click, double-click, move, scroll, keypress and short single-line text. There is no shell tool.
4. The app returns a JPEG of the resulting screen or a JSON function result, matching the original call ID. It sends `response.item.create` followed by `response.create` so the backend can verify progress. A desktop call allows up to 24 tool calls, of which at most 12 can request screen snapshots. Each delegated desktop response has a 2,048-token output budget.
5. Ending the call stops local media and cancels pending approvals. If the service does not confirm closure, check account usage before retrying.

## Memory and context

Desktop location hints are opt-in. Try “Remember that my receipts are in Documents, then Expenses.” Check the proposed wording and approve it locally. A maximum of eight hints of 160 UTF-8 bytes each stay in local preferences. A lookup returns at most two keyword matches. The session returns up to four distinct hints total. Forget entries from the Live setup screen. The iPhone supports one manually written hint of up to 300 UTF-8 bytes. The field’s current contents go to the selected host and OpenAI at startup, even without saving. **Remember** stores it on the phone for future calls. **Clear** removes it.

Hints are fallible clues. They never authorize input. Desktop captions roll off the display and the app does not build a transcript archive. These limits bound what the app adds, while the service manages live conversation context. Future work should measure retrieval quality with stale and ambiguous names before adding automatic suggestions, expiry or cross-device sync.

## Design references

The [colonelpanic8 Freefall project](https://github.com/colonelpanic8/freefall) informed the platform-specific capture and input boundary. [Walid Boulanouar's Freefall project](https://github.com/walidboulanouar/freefall) informed local approval and memory design. Scubadive uses the public Live endpoint and its own clients. Neither reference service runs as a dependency.
