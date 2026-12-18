# Hosted Live preview

The optional broker is disabled unless both Worker secrets are configured. Pairing uses its own route and bindings. The broker accepts only a POST to `https://scubadive.dev/api/live` with a bearer invite and JSON containing `sdp` and `hint`. The request limit is 24 KiB. Use an empty hint or a single-line location clue up to 300 UTF-8 bytes. The browser origin must match the site. Native clients can omit Origin.

## Operator setup

1. Use a dedicated OpenAI project with Live access. Store its credential as the Cloudflare Worker secret `OPENAI_API_KEY`. Keep it out of source, app settings, client builds and command arguments.
2. Generate each invite privately from 32 cryptographically random bytes. Encode it as 64 lowercase hex characters. Compute SHA-256 over those 64 ASCII characters without a newline. Store **only the digest** in the Worker secret `LIVE_INVITES`, a JSON object mapping lowercase hex digests to integer Unix expiration times in seconds. Choose a short lifetime. The broker rejects expired values and those more than 24 hours ahead at redemption. It cannot infer when an invite was issued.
3. Use the Worker configuration in `wrangler.jsonc`. Migration v2 adds the SQLite-backed `LiveInvite` class. Do not reset its storage or reuse invite values. Remove expired entries when replacing the secret. Removing either secret disables new sessions.

An invite is a bearer credential. Anyone who obtains it can use it once. Keep it out of URLs and logs. A [Durable Object transaction](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/) persists the spent marker before the single upstream request. Even a timeout, lost response or upstream error spends it. Issue a new invite for another attempt. The [IP rate limit](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/) is approximate and local to each Cloudflare location, at eight attempts per minute.

## Trust and cost limits

The Worker sees the invite, SDP and clue. It forwards the SDP and clue to OpenAI using a fixed session configuration and returns only the SDP answer. The Worker does not log requests or responses. Media and the data channel then run directly between the client and OpenAI.

The broker sets `store: false`, disables tools, limits each delegated response to 512 output tokens and [allows only `session.close` from the client data channel](https://developers.openai.com/api/reference/resources/live/methods/create/). The client cannot request configuration overrides, `session.update` or `response.create` through that channel. A modified client can override local controls, supply arbitrary media or clues, bypass a UI timer and omit the close event. The broker provides **no hard session duration or spending cap**. Invite expiry and secret removal do not end existing sessions. Monitor project usage and restrict invites to trusted testers.

Run `pnpm exec node --test tests/live-broker.test.mjs` for offline tests with simulated storage and upstream responses.
