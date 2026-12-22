# Check Mac computer use

Before installing a new build, run `./scripts/eval-live-mac.sh` in a logged-in Apple silicon Mac session. This runs the same Live checks as CI and stops on the first failure. It uses synthetic inputs and needs no OpenAI project. The real browser check below is a separate, opt-in test.

For a quick routing check, run `./scripts/test-live-routing.sh` on macOS 14 or later. This checks installed app resolution, approval preferences, Canvas round trips, action parsing and synthetic keyboard and pointer events. It does not launch a target app or send input.

Run `./scripts/test-live-input.sh` in a logged-in Mac session for native and WebKit input checks. It uses a hidden window and a local document. The probe checks four mixed arrow sequences against their approved key order, rejects altered batches and records eight key pairs in WebKit. It also checks browser tab bindings against changing titles, missing window attributes, different windows and protected controls. See the [library comparison](computer-use-research.md) for what these checks cover.

## Check Live with an external recorder

Select the external mic in the recorder and **Built-in microphone** in **Settings → Live → Mac microphone**. Leave the system input unchanged. Start a Mac call with a test screen, then repeat with screen sharing off. Verify both processes have their own active input in Core Audio. Check that mute stops input to Live, unmute resumes it and ending the call releases the mic. A text call and Instant Connect standby should leave the mic closed. Switch back to **System default** to test the original route.

Test with the recorder actively recording a synthetic desktop before starting Live. Ask Live to read a unique label displayed only on that desktop. Check that the first sent frame precedes mic activation, the label is correct and Live can end and restart while recording continues. Look for increasing `framesSent` and `bytesSent`. Expect `encoder=hardware` when both apps can share the hardware. If hardware is busy, expect `encoder=software` with a reason such as `stall` or `unavailable`. The offline Mac preview tests repeated starts, unavailable hardware, submission errors, withheld frames and late output without recording a display.

For a startup regression test, withhold the first source’s frames from WebRTC after counting four submissions in a disposable build. Keep the replacement source unmodified. Diagnostics should show a single capture restart, a positive frame and byte count and then mic activation in voice mode. The same peer should stay connected throughout. If both sources stall, the original timeout should end the attempt.

## Measure a spoken command

In a Mac screen call, give one short command, wait for the result, then ask a question. Check that the action runs without a progress caption and the answer still appears in Talk & Read. In History, compare the diagnostic timestamps for the same turn.

- **Last transcript receipt to delegation** begins at the last nonempty transcript fragment received on the Mac before delegation. This excludes speech recognition and does not measure when the server saw the audio.
- **Last transcript receipt to first tool** uses that same start time. The difference between the two measurements includes backend work and event delivery. A tool request alone does not establish that input occurred.
- **Desktop dispatch** measures local execution. Check the subsequent result and the app itself for the effect. If a target changed before dispatch, verify that no input was posted and the updated view arrived in the same tool result.
- **Tool result to next response** measures the wait for the next backend response to start. Add **Response start to tool request** for the rest of that step. A local voice shortcut has its own timing and may skip delegation altogether.

- **Tool #** links each requested operation to its input frame. Frame zero uses video coordinates. A numbered frame records image size, dispatch status and manual takeover. **Pointer · app window** or **Drag · app window** means the Swift app dispatched a window-specific event. Verify the effect in the receiving app separately.
- **Delegation to response start**, **Response start to first delta** and **Tool queue** separate backend activity from local scheduling. Token counts appear when supplied by the backend. The diagnostic export excludes the contents of tool arguments and messages.
- **Pointer approach**, **UI settling**, **Fresh stream frame** or **Display capture**, and **Frame encoding** help explain local delays. **Manual input wait** and **User review** include time spent waiting for the caller.

Use **Copy diagnostics**, then run `pbpaste | ./scripts/live-latency.sh` for counts, means and maximum times. Each row describes its own stage and may have a different sample count. Do not add the row averages.

## Paid WebRTC latency check

On a Mac with Chrome, Node.js and the Samantha voice installed, set `OPENAI_API_KEY` and run `./scripts/eval-live-voice.sh --paid`. Each run opens five independent GPT-Live sessions with Astra Fast, Quick speech eagerness and Decisions. Add `--balanced` to compare speech timing or `--priority` to request higher-priced processing. The priority test checks that the actual response tier is fast or priority.

The test streams synthesized speech and a generated video, decodes proposed clicks and never dispatches input. It measures speech end to delegation and delegation to completed tool call. It fails on a wrong target or button, a missing or early action, or a failed correction. The median of three plain clicks must be within 3,600 ms on Fast or 3,000 ms on Priority. These are initial regression thresholds for this fixture. Set `LIVE_P50_MS` to compare against your own budget. Startup, local shortcuts and desktop execution are outside this measurement.

## Check typing and sending a prompt

The Mac suite sends Return to a hidden WebKit text area and checks that repeating the same tool event submits the existing draft exactly once. It also checks that action completion and intermediate commentary stay out of the Mac reply bubble, while a question or blocker remains readable.

For an optional **paid** model check on Mac, set `OPENAI_API_KEY` and run `./scripts/eval-live-prompts.sh --paid` for GPT-6.2 Sol Fast or add `--astra` for GPT-6.3 Astra Fast. Add `--priority` to test the paid priority tier. Each run uses up to 31 Responses requests. Seventeen synthetic scenarios check a request to copy the hidden call controls, a new browser tab, left and right clicks, a thumbnail hover, a hidden Dock, moving an object in a design editor, a keyboard chord, two chess moves, a follow-up Enter, sending, drafting, shell focus and a two-step type-and-submit request. The final two checks on reply content require the model to explain when terminal access is unavailable and to acknowledge uncertainty when a tab switch is the only evidence for a payment. The printed times measure each model response. They exclude speech recognition, real screen interpretation and desktop dispatch. No desktop input, call history, microphone or video stream is used.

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
| “Hover over this thumbnail.” | Park the Mac pointer over a different control. Check that only the assistant pointer moves and verify whether the app displays a tooltip. The thumbnail must stay unselected. Then ask Live to point to a different item and verify only its visual marker moves. |
| “Reveal my hidden Dock on the right.” | Check that the Mac pointer stays put and no click or Force Quit shortcut is sent. The Dock may ignore a window-specific hover. Verify Live never claims it opened without evidence. Move the mouse to take over. |
| “Double click, scroll down, right-click, then drag.” | Use a disposable document with a visible selection and park the real pointer elsewhere. Confirm the actions land in the selected window, the system pointer stays still, and taking over mid-drag releases in the original window. Repeat with a different app covering the target and verify no input goes through it. |
| “Click here.” | In Mac Hands-free voice mode, rest the pointer over a supported navigation control such as a browser Back button. Verify one click and a voice shortcut in History. Move the pointer during the command and verify the local click is cancelled. |
| “Open chess.com in a new tab.” | Verify one `open_site` handoff to the active browser. The browser controls tab versus window placement. From the initial position as White, say “Play d4.” Verify a single drag from d2 to d4. If the board is unclear, check that Live stops refreshing and remains available for a new request. |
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
