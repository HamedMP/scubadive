# Permissions

Grant access for the feature you’re using. To hear your phone in a laptop browser, you only need the phone microphone and permission to play audio on the laptop.

## Check the Mac

In Mac alpha.6, choose **Getting started** in the main window. Opening this guide checks access without starting a call. **Ready** means permission is available. **Asked when you start** means the first request is still ahead. **Check access** or **Access needed** means you should review the corresponding setting.

![Getting started shows the microphone status under Talk on this Mac, with sections for screen sharing and phone setup.](/shots/guide.png "Expand the feature you need. After changing access in macOS, choose Check again at the bottom of the guide.")

You can also use **System Settings → Privacy & Security**.

- **Microphone** lets [Live](/docs/live) hear the Mac input. A receiving app may also need microphone permission to use a virtual input.
- **Screen Recording** lets the Mac share the primary display with a paired phone or with Live. Leave it off for voice alone.
- **Accessibility** lets Scubadive operate Skydive’s microphone controls or perform approved desktop input during Live. On macOS 27.0 through 27.2, look under **Device Control and Data Access**. For voice in another app, turn off **Control Skydive’s microphone** before pairing.

Enable the copy of Scubadive you actually run. If macOS asks you to reopen it, quit from the dive mask menu and relaunch. Check again after replacing a local build with the signed preview.

## Check the iPhone

- **Camera** lets the app scan a QR code. You can [enter the code manually](/docs/pairing) instead. Sharing the rear camera during [Phone Live](/docs/phone-live) requires a separate action.
- **Microphone** is requested when you speak. If you previously declined, open **Settings → Privacy & Security → Microphone** and enable Scubadive.
- **Local Network** may be requested for a direct connection. Allow it when connecting to a trusted laptop on your network.

If you use Safari, check the website’s microphone and camera permissions. The native app and Safari have separate permissions.

## Withdraw access

Mute on the phone to stop sending speech. Choose **Stop sharing** on the computer to stop screen capture. Hiding the phone viewer leaves the sharing permission active. To revoke the device’s approval, [unpair it](/docs/pairing).
