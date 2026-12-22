# Pair your phone

Pair in person so you can check both screens. A QR code or private link starts the connection. The six digits on your phone let you confirm the correct device.

## Choose a phone client

**Phone browser.** Open [scubadive.dev](https://scubadive.dev) and choose **Scan QR code**, or use your phone’s camera to open the invitation. Keep the page visible while speaking.

**iPhone app.** Scubadive isn’t on the App Store yet. With iOS 17 or newer, you can [download the source](https://github.com/HamedMP/scubadive/archive/refs/heads/main.zip) and open `ios/Scubadive.xcodeproj` in Xcode 16 or newer. Resolve the WebRTC package, select your signing team for the Scubadive target, choose your iPhone and run. The [iPhone build guide](https://github.com/HamedMP/scubadive/tree/main/ios) covers signing and device checks.

## Prepare the Mac app

If you’re using a laptop browser, skip to [Connect the devices](#connect-the-devices). In the Mac app, open **Phone** after installing a [virtual microphone](/docs/installation#set-up-phone-audio). For [Skydive](/docs/skydive), leave **Control Skydive’s microphone** on. For a different app, turn it off and select the virtual microphone in that app.

![Mac Phone tab with WebRTC selected, Remember this phone checked, screen sharing off and the Show pairing QR button.](/shots/phone.png "Check who can reconnect before showing the QR. For a temporary pairing, clear Remember this phone in Keychain.")

## Connect the devices

1. On your computer, open [browser pairing](https://scubadive.dev/pair) or open **Phone** in the Mac app, select **WebRTC** and choose **Show pairing QR**. The dive mask menu has the same controls.
2. Scan the invitation within two minutes. If you can’t scan, choose **Enter code** on the phone and enter the 20-character code under the QR. In Tailscale mode, use the private HTTPS link instead.
3. Read the six digits on your phone and enter them on the computer within one minute. One wrong answer ends the attempt. Generate a fresh invitation to try again.
4. Tap the phone mic, allow [microphone access](/docs/permissions) and wait for **Mic is live**. Tap again to mute.

Keep the QR, code, link and digits private. If another phone requests access, cancel and start over.

## Reconnect or remove trust

**Disconnect** keeps the approval where supported. Choose **Reconnect** on the device where you disconnected. If both sides disconnected, reconnect both. The mic stays muted. Start screen sharing again on the computer.

- Browsers remember one peer per site and browser profile. After a reload, choose **Resume laptop audio** if prompted.
- The iPhone app stores its pairing in the device Keychain. Safari has a separate pairing.
- In Mac alpha.7, **Remember this phone in Keychain** is on by default. Switch it off before pairing for temporary access.

Choose **Unpair** on the phone or **Unpair phone** on the computer to revoke trust. If one device was offline, unpair there too. Read [Privacy](/docs/privacy) for storage details.
