# Share your screen with a phone or Live

Choose the recipient before sharing. A paired phone can view your computer through a read-only screen viewer. Experimental desktop Live can send video and screenshots to OpenAI and propose desktop actions. The public Mac alpha.2 download supports phone pairing only.

## View your computer on a paired phone

1. [Pair your phone](/docs/pairing) and close sensitive windows. Silence notifications before sharing a whole display.
2. In the Mac dive mask menu, choose **Share primary screen**. Allow [Screen Recording](/docs/permissions) if prompted. The Mac shares the entire primary display.
3. If you paired with a desktop browser instead, choose **Share screen** there. Select a single window to limit what the phone sees.
4. Tap **View screen** on your phone if the view does not open automatically. Pinch to zoom and drag to pan. In the iPhone app, double-tap to zoom or choose **Full screen**.
5. Choose **Stop sharing** on the laptop. Voice stays connected. Closing the viewer on your phone alone leaves sharing available.

Zooming and panning affect only the phone view. The viewer sends no clicks or keystrokes to your computer. Paired Skydive and [microphone controls](/docs/audio) are separate.

## Review a Live desktop action

Use a current [desktop Live build](/docs/live). Stay at the computer and open a blank scratch document. Keep terminals, password managers and payment pages closed.

1. Before starting, select **Share primary screen and allow actions** on Mac or **Share primary screen and review actions** on Windows or Linux X11. Wayland input is unsupported.
2. Start Live. Sharing sends primary-display video and permits screenshots without an extra prompt for each image.
3. Ask “Type hello in this blank document.” Inspect the screenshot, numbered targets and exact input. Check that the intended window still has focus.
4. Choose **Allow once** for that batch only. Decline if anything moved or looks unfamiliar. Declining a desktop input request stops the call.

An approval can cover up to eight actions. The app checks the display and foreground app, but content can move within a window. End the call before leaving the computer. Muting keeps video active.

For a black screen or permission problem, see [troubleshooting](/docs/troubleshooting).
