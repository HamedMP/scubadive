# Security

## Report a vulnerability

Use [GitHub’s private vulnerability reporting form](https://github.com/HamedMP/scubadive/security/advisories/new). Include the affected commit or release, platform, expected behavior, observed impact and minimal steps using synthetic data. Keep details out of public issues and pull requests while the report is private.

Omit QR codes, pairing links, approval digits, keys, private network addresses, raw logs, screen captures and recordings. If a pairing credential was exposed, unpair on the laptop first. Revoke exposed API keys at OpenAI.

## Trust boundaries

Pair only devices and browser profiles you control. Scan the invitation in person and enter the six digits from your phone on the intended laptop. Reject unexpected prompts. A remembered pairing can reconnect without repeating approval. Anyone controlling that phone or its browser profile may be able to send audio and view a screen the laptop has shared.

- **Voice** can trigger actions in Skydive. Other apps using the selected Mac input can also hear it. Mute stops new speech. Check the laptop for actions already underway.
- **Screen sharing** can expose private windows and notifications. The Mac host shares the whole primary display. Hiding the phone viewer leaves the laptop’s grant in place. Stop sharing on the laptop to revoke it.
- **Network access** requires trusted endpoints. Use a private HTTPS route or the built-in WebRTC flow. A proxy terminating HTTPS can read credentials and media. Keep loopback services private and do not forward host ports publicly.

## If a device is lost

Choose **Unpair phone** in the Mac menu or desktop browser. If the Mac host is unreachable from the phone, stop it locally. Verify that sharing has stopped, Skydive is muted and the expected input is selected. An offline peer may retain its local record. Unpair there too when possible. Closing a browser tab alone can leave a pairing saved.

See [Privacy](PRIVACY.md) for storage and transport details.

## Live calls and local approvals

Use a dedicated OpenAI project key. Keep it out of source, screenshots, invitations, saved hints and logs. Mac Live requires a device-only Keychain entry. It reuses that key for calls you start or authorize. Enable global start in **Settings → Shortcuts** only if you want to start a paid call from other apps. Windows and Linux clients can use an unsaved key or the platform credential store. Other software running under your account may have access to unlocked credentials. **Forget saved key** removes a local entry. If a key might have leaked, revoke it at OpenAI, check usage and replace it on every affected desktop.

- **Authorize the intended phone.** An online WebRTC pairing plus **Allow one phone call** on Mac permits one setup request within two minutes. A valid attempt spends the grant before the upstream response. The phone receives connection details and can use your project’s quota. No computer tools are offered in this call. A modified client can bypass its local timer. Cancel unused authorization on the Mac and end an active call on the iPhone. Unpair separately to revoke device access.
- **Protect invites.** The optional [hosted broker](cloud/README.md) is disabled. Its design treats an invite as a bearer secret. Whoever redeems it first can start a call billed to the host. Expiration, one-use checks and local timers do not impose a hard spending cap or end established calls.
- **Review every input batch.** Screen sharing permits screenshots without additional approval. The local preview binds a batch to a recent screenshot and expires after 20 seconds. The driver checks display and focus again. Windows and Linux also reject pointer targets with unknown ownership or Scubadive’s own process ID. Window contents can change between checks, and X11 window metadata is not a trusted security boundary. Decline unexpected input. Stop before entering credentials or leaving the desktop.
- **Treat model and page content as untrusted.** Even voice-only desktop sessions can request a locally approved browser launch. The launch function accepts no URL, keys or arguments. Your browser may restore sensitive tabs. Mac canvas updates can appear without a prompt. Neither a canvas nor a remembered hint grants input permission.
- **Use public pages only.** Mac reader access is optional and separate from desktop control. Each model-requested URL needs approval. Read and scroll operations can return text without another prompt. Inspect the full URL, including its query string, for secrets or unexpected destinations. The reader checks hostnames and resolved addresses, rejects redirects and omits scripts and forms. The HTTPS client resolves the host independently after preflight, so these checks cannot fully prevent DNS rebinding. Leave browsing disabled on sensitive networks.

See [Live controls and limitations](docs/live.md) for platform differences.
