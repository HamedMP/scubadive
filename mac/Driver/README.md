# Scubadive Mic

Scubadive Mic is an experimental Core Audio loopback driver for Apple silicon and macOS 14 or later. It provides a virtual input without BlackHole. The Mac menu and CLI prefer Scubadive Mic when both devices are available. The **alpha.4** Mac app includes no driver. Install Scubadive Mic or BlackHole 2ch separately for phone audio.

The driver exposes one stereo device at 48 kHz. Scubadive writes phone audio directly to its output stream. The input reads the mix with 2,048 frames of delay (about 43 ms). Other apps can send or receive audio through this device. The device disallows default speaker and system sound output. The driver has no network connection, persistent recording or pairing key.

## Test without installing

From the repository root, run `./mac/Driver/build.sh`. The test uses Core Foundation to discover the plug-in factory, then exercises the driver in the test process with synthetic samples. It does not register a device or change any sound settings.

## Local installation

If you have Developer ID Application and Installer certificates in Keychain, run

```sh
./scripts/package-driver.sh "$APPLICATION_FINGERPRINT" "$INSTALLER_FINGERPRINT"
open target/package/Scubadive-Mic.pkg
```

The script verifies the signed plug-in, installer signature and extracted payload. It does not notarize or publish the installer. To build just the plug-in for development, use the test command above. See [Apple’s audio driver guide](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in) for local deployment.

Approve the installation as an administrator. The package installs only `/Library/Audio/Plug-Ins/HAL/Scubadive.driver`. Finish recordings before restarting your Mac. Open Scubadive again and check for **Scubadive Mic** in the paired menu. For an independent check, run `target/release/ScubadiveBridge --audio-uid` after building the menu. Expect `dev.scubadive.mic`. The menu uses BlackHole 2ch if only that driver is available.

## Restore normal audio

In the dive mask menu choose **Restore Mac audio**. This pauses incoming phone voice while keeping the phone paired. The helper repairs defaults still pointing to either supported virtual device, using the previous physical device or a built-in fallback. It leaves another selection alone. It will only switch back to a real microphone if it can confirm Skydive is muted or closed. If the check fails, mute or quit Skydive and use **Sound settings…**. Apps pinned to a specific input may need their own settings changed.

Choose **Resume phone audio** and tap the phone mic when ready. To remove the driver, restore your sound settings first, quit Scubadive, move only `Scubadive.driver` out of the system HAL folder with administrator approval, then restart when convenient.
