# Security

## Report a vulnerability

Use [GitHub’s private vulnerability reporting form](https://github.com/HamedMP/scubadive/security/advisories/new). Include the affected commit or release, platform, expected behavior, observed impact and minimal steps using synthetic data. Keep details out of public issues and pull requests while the report is private.

Omit QR codes, pairing links, approval digits, keys, private network addresses, raw logs, screen captures and recordings. If a live credential was exposed, revoke it on the laptop first.

## Trust boundaries

Pair only devices and browser profiles you control. Scan the invitation in person and enter the six digits from your phone on the intended laptop. Reject unexpected prompts. A remembered pairing can reconnect without repeating approval. Anyone controlling that phone or its browser profile may be able to send audio and view a screen the laptop has shared.

- **Voice** can trigger actions in Skydive. Other apps using the selected Mac input can also hear it. Mute stops new speech. Check the laptop for actions already underway.
- **Screen sharing** can expose private windows and notifications. The Mac host shares the whole primary display. Hiding the phone viewer leaves the laptop’s grant in place. Stop sharing on the laptop to revoke it.
- **Network access** requires trusted endpoints. Use a private HTTPS route or the built-in WebRTC flow. A proxy terminating HTTPS can read credentials and media. Keep loopback services private and do not forward host ports publicly.

## If a device is lost

Choose **Unpair phone** in the Mac menu or desktop browser. If the Mac host is unreachable from the phone, stop it locally. Verify that sharing has stopped, Skydive is muted and the expected input is selected. An offline peer may retain its local record. Unpair there too when possible. Closing a browser tab alone can leave a pairing saved.

See [Privacy](PRIVACY.md) for storage and transport details.
