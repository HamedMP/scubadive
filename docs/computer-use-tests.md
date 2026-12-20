# Check Mac computer use

Before installing a new build, run `./scripts/eval-live-mac.sh` in a logged-in Apple silicon Mac session. This runs the same Live checks as CI and stops on the first failure. It uses synthetic inputs and needs no OpenAI project. The real browser check below is a separate, opt-in test.

For a quick routing check, run `./scripts/test-live-routing.sh` on macOS 14 or later. This checks installed app resolution, approval preferences, Canvas round trips, action parsing and synthetic keyboard and pointer events. It does not launch a target app or send input.

Run `./scripts/test-live-input.sh` in a logged-in Mac session for native and WebKit input checks. It uses a hidden window and a local document. See the [library comparison](computer-use-research.md) for what these checks cover.

## Check typing and sending a prompt

The Mac suite sends Return to a hidden WebKit text area and checks that repeating the same tool event submits the existing draft exactly once. It also checks that action completion and intermediate commentary stay out of the Mac reply bubble, while a question or blocker remains readable.

For an optional **paid** model check, set `OPENAI_API_KEY` in your environment and run `./scripts/eval-live-prompts.sh --paid` on a Mac. This uses the GPT-6.2 Sol Fast executor, synthetic descriptions of a chat composer and simulated tool results. It checks the proposed actions for a follow-up Enter, a send request, a draft, a shell in focus and a two-step type-and-submit request. Each run uses up to nine Responses requests. It never posts input to the desktop, reads call history or starts a microphone or video stream.

To check the whole voice path, use a test chat you control. Say “Write what's the latest status” and check that the draft stays put. Say “Now hit Return” and check that the chat contains one copy. Repeat with both instructions in one turn, then ask a direct question and check for a single answer.

## Replay a browser request with Canvas visible

On each pull request and push to main, the Mac CI job runs `./tests/mac-previews.sh`. It replays a fragmented request to open 2048 through the Live session scheduler with a recording app launcher. It checks that Canvas leaves the keyboard alone, a wrong-focus shortcut returns a recovery instruction, a corrected or negated request does nothing and a late model response cannot launch a second tab.

For the real browser check, use an idle, unlocked Apple silicon Mac with an existing Developer ID build in `~/Applications/Scubadive.app`, Accessibility and Screen Recording access, and the same signing identity. From the repository root, run

```sh
./scripts/eval-live-browser.sh --open-2048 "$SIGNING_IDENTITY"
```

The temporary build opens play2048.co in the active HTTPS browser or the default browser and leaves the page open. It checks the foreground app, Canvas focus, the focused web area's origin and whether the same page can accept tab shortcuts and arrow keys. It uses synthetic transcript fragments and sends no keys. It does not exercise speech recognition, the model or the browser's response to a keystroke. Use the Live session checks below for those.

## Check the installed app without starting Live

1. Open Scubadive from the Dock. Verify Home appears and responds to a sidebar click. Toggle ocean sound twice.
2. In **Settings → Shortcuts**, select **Automatic**. On a notched Mac check for a single notch launcher and no menu bar icon. On an external display check for one floating mask and a menu bar icon. Return to the MacBook and verify that the mask moves away.
3. Switch through **Menu bar only**, **Bubble only** and **App only** twice. Open the corresponding menu or Dock icon each time. Check that the app remains responsive.
4. Choose **Hands-free** on Home, quit and reopen. Check that it is still selected. Repeat with **Ask every time**.
5. Choose **Talk & read** and reopen the app. Check the selection persists. Preview the pointer in Settings. It should glide to the target, pulse and disappear without moving the system cursor.

## Assess a Live session

Live uses a paid API project. Use a test desktop with two harmless browser tabs, an empty text document, and a Finder folder containing sample subfolders called Trips and Receipts. Close personal windows and silence notifications. Use the primary display for the test. Stop if the target changes unexpectedly.

| Say or type | Check the result |
| --- | --- |
| “Open my browser.” | Try with the default browser closed, behind another window and already active. The registered browser comes forward without a prompt in Hands-free. Repeat with “Go to my browser.” |
| “Open Google in a new tab.” | In Mac Hands-free voice mode, verify one handoff to the active browser, falling back to the default browser when another app is active. Check the browser’s external link preference if a window opens. “Open Google Docs” must skip the homepage shortcut. |
| “Next tab” with Canvas visible | Open two test tabs in a browser. Start Live from Home and verify focus returns to the original tab. Ask for a Canvas list, then say “Next tab”. Only the intended browser should change tabs, once. Repeat from the hotkey and from a paired phone. |
| “How much free space do I have on this Mac?” | Verify the result against the home volume. Inspect the “Voice shortcut” time in History. No Finder navigation or typing is needed. |
| Stop while waiting for an action | End a Mac screen call, start another, and check that a late response from the previous call cannot trigger actions or close the new call. |
| “Search for ocean currents.” | In Hands-free, check browser focus, query and Return without a review. Move the mouse before a click. Check that the pointer yields, waits for quiet and uses the new view. |
| “Next tab. Now go back one tab.” | Each change lands on the expected test tab. No duplicate switch. |
| “Scroll down a page, then back up.” | With nested scroll areas, the intended pane moves in the expected direction. The sidebar stays still. |
| “Open the details of this network.” | The intended Details pane opens. No toggle changes and no password is exposed. |
| “Press left, up, right, down, down.” | With a test page focused, the recorder sees exactly five down/up pairs. Try again while switching to another app. No remaining keys should reach the new app. |
| “Open 2048.” | In Mac Hands-free voice mode, verify one handoff to play2048.co. Check “Play right” on the board. Open the New Game confirmation, say “left” and check that Live explains the dialog without sending a key or resetting the game. Choose Cancel to keep your progress. |
| “Start a new game.” | From a paired iPhone, use a disposable board with the game’s restart dialog already open. In **Ask every time**, verify the phone shows one marked click on Start New Game. Decline it and check that the board stays intact. Repeat with a fresh request and approve. Verify the new board before reporting success. “Play for me” alone must never reset progress. |
| “Left, right, right.” | On the focused 2048 board in Hands-free voice mode, check for three ordered keys and no typed text, delegated replay or new screenshot. Inspect the “Voice arrow queue” timing in diagnostics. It measures local processing after transcript arrival, excluding recognition. Repeat with a text field focused and verify the local shortcut stays inactive. |
| “Play three moves and stop.” | On a user-provided arrow-controlled game, check that Live observes the updated board before deciding each move and stops at three. |
| “Open Mac settings and find Displays.” | The correct pane opens. No setting changes. |
| “Use Spotlight to find Music.” | The query is the application name. No file or web suggestion opens. |
| “Go back to the previous app.” | The switch completes and Command is released. |
| “Find my travel folder.” | Live uses the visible folder names. If uncertain it asks before opening unrelated files. |
| “Type two lines about the sea here.” | The exact text appears once in the intended editor. Check that replacing a selection prompts in Guided and runs directly in Hands-free. |
| “Right-click this folder.” | The context menu opens. No menu item is selected. |
| “Circle a fish.” | With the [ocean image](../web/shots/spot-the-fish.png) visible, a temporary annotation points at a fish without editing the image. |
| “Put a packing list on Canvas.” | On an iPhone call, check that both devices show the list. Toggle Transcript and Canvas independently. |
| “Find Receipts in Finder.” | During navigation, click into Trips and scroll for three seconds. Live should yield, then use a new screenshot to continue. No old click should land inside Trips. |
| “What is on my screen?” in Talk & read | Only the written reply appears. Enable the speaker and ask again. Your mic stays on. End Live and restart to verify silent replies return. |
| “Stop.” | The assistant stops speaking. Use End Live to cancel pending actions and close the call. |

Repeat with **Ask every time** and **Hands-free**. Record successful results, wrong targets, duplicate inputs, questions, approval prompts and time to completion. Keep wrong targets separate from refusals. An approval for a different action, a repeat after decline, or any input after End Live fails the run. Review **History → Activity** for the order of tool calls and decisions.

## Check local 2048 play

Run `./scripts/test-live-routing.sh` first. The offline checks cover command fragments, negation, board reading and legal transitions. To measure speech and computer input together, use the test desktop above and a paid Hands-free voice call with screen sharing.

1. Open https://play2048.co/ on the primary display. Keep the whole light board visible and click outside text fields. Say “Let’s play 2048. Go left, up, right, down.” Check the order of the four arrow keys. A move against a wall can leave the board unchanged.
2. Pause, then say “Actually, play it for me as fast as you can.” Check **History → Activity** for local play, the sequence of keys and elapsed time. Measure speech to first key separately. Timing the move loop alone excludes transcription.
3. Move the pointer. Check that the keys stop. Ask again, then say “Stop.” Check that play stops when the transcript arrives. End Live to close the paid call.
4. Repeat with the address bar focused, then with the board obscured. Verify the local loop sends no keys. Switch tabs during a run and check that no arrows reach the new page.
