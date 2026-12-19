# Share your screen with a phone or Live

Choose the recipient before sharing. A paired phone can view your computer through a read-only screen viewer. Experimental desktop Live can send video and screenshots to OpenAI and propose desktop actions.

## View your computer on a paired phone

1. [Pair your phone](/docs/pairing) and close sensitive windows. Silence notifications before sharing a whole display.
2. In the Mac dive mask menu, choose **Share primary screen**. Allow [Screen Recording](/docs/permissions) if prompted. The Mac shares the entire primary display.
3. If you paired with a desktop browser instead, choose **Share screen** there. Select a single window to limit what the phone sees.
4. Tap **View screen** on your phone if the view does not open automatically. Pinch to zoom and drag to pan. In the iPhone app, double-tap to zoom or choose **Full screen**.
5. Choose **Stop sharing** on the laptop. Voice stays connected. Closing the viewer on your phone alone leaves sharing available.

Zooming and panning affect only the phone view. The viewer sends no clicks or keystrokes to your computer. Paired Skydive and [microphone controls](/docs/audio) are separate.

## Check which display Live shares

The [public Mac alpha.6 download](/docs/installation) asks you to enable screen sharing for Live. In **Mac preview build 19**, **Share primary screen and allow actions** is on by default for calls started on the Mac. Turn it off before starting a voice-only call. The app remembers your choice. Sharing with the paired viewer is a separate setting.

In build 19 the controls follow your pointer onto an external display. The capture stays on the primary display. Check which windows and notifications are visible there before starting. [Local History](/docs/privacy#local-history-in-mac-preview-build-19) can record which apps were in front during screen-enabled calls.

## Review a Live desktop action

Use a current [desktop Live build](/docs/live). Stay at the computer and open a blank scratch document. Keep terminals, password managers and payment pages closed.

1. Before starting, check that **Share primary screen and allow actions** on Mac or **Share primary screen and review actions** on Windows or Linux X11 is on. Wayland input is unsupported.
2. Start Live. Sharing sends primary-display video and permits screenshots without an extra prompt for each image.
3. Ask “Type hello in this blank document.” Inspect the screenshot, numbered targets and exact input. Check that the intended window still has focus.
4. Choose **Allow once** for that batch only. Decline if anything moved or looks unfamiliar. On Mac preview build 22, declining cancels the proposed input and you can keep talking. On earlier builds, Windows and Linux, declining desktop input ends the call.

An approval can cover up to eight actions. The app checks the display and foreground app, but content can move within a window. End the call before leaving the computer. Muting keeps video active.

## Choose when Live asks on Mac

In Mac preview build 32, choose **Mac actions** on Home or in **Settings → Assistant**. The choice stays on this Mac between calls. Paired iPhone calls ask for approval by default. From Mac build 38 and iPhone build 18, you can separately [enable Hands-free for the remembered phone](/docs/phone-live#use-hands-free-from-your-phone).

- **Ask every time** is the default for new installs. Check the proposed input before you allow it.
- **Routine actions** can open the default browser, launch built-in apps, scroll, move the pointer and insert plain text in TextEdit.
- **Guided** keeps the earlier Hands-free setting. It recognizes common controls, Finder folders and supported drafts. Other actions can still prompt.
- **Hands-free** skips the review card for Mac actions when screen sharing is on. Live can click, type, replace selections, search and press shortcuts. This includes controls it cannot identify. Choose this only when you can watch the screen.

Live checks the foreground app and display, but mistakes can still change documents or submit information. Keep sensitive windows closed. Choose **Ask every time** before starting another call to restore reviews. Saving a memory and handing off to Passwords still require a separate decision.

To take over, click, drag, scroll or type in another app. In Hands-free, moving the mouse alone also pauses desktop input. After about 1.4 seconds of quiet, Live gets a fresh screenshot before continuing an interrupted action. To end the call, press your enabled start shortcut again or use **Control + Option + Escape**.

In Mac preview build 51, a dark pointer glides between targets with a short action label and fades after a second of inactivity. It can point independently. Supported controls use macOS Accessibility directly. Other clicks and drags can move the system pointer and change focus.

## Try a screen annotation

Open the [sample ocean scene](/shots/spot-the-fish.png) on your primary display. With screen sharing enabled, ask “Circle a fish, without clicking.” The mark floats over the screen and disappears after ten seconds. It leaves the image unchanged.

![A mint ring and arrow point to a fish in the sample scene.](/shots/annotated-fish.png "Example overlay rendered with a preset target in the Mac app.")

For a black screen or permission problem, see [troubleshooting](/docs/troubleshooting).
