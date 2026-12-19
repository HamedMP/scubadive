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

## Optional account check

`GET /api/account` accepts a Clerk session JWT in the `Authorization: Bearer` header. The only success payload is `{"userId":"user_…"}`. The Worker ignores cookies, returns non-cacheable responses, and does not create accounts, issue invites, grant trial time or authorize Live. Pairing and Live do not require this endpoint.

The server needs both values from the same Clerk application. Keep development configuration separate from production.

- `CLERK_ISSUER` is the exact HTTPS origin in the session’s `iss` claim, without a trailing slash.
- `CLERK_JWT_KEY` is the public RSA verification key in PEM format with real line breaks. Update this pin when rotating keys. Verification runs locally with the Clerk backend SDK. No Clerk API secret or network lookup is required.

The endpoint checks the signature, issuer, validity window and session identity. It rejects pending or impersonated sessions. Browser requests must come from `https://scubadive.dev` with that same authorized party. Native requests without an Origin header may omit `azp`. If supplied, it must match the site or the configured Clerk issuer. An absent Origin does not prove a request came from a native app. Offline verification cannot detect revocation before token expiry. See [Clerk session claims](https://clerk.com/docs/guides/sessions/session-tokens).

Missing configuration returns 503. Invalid credentials return 401 and foreign browser origins return 403. Run `pnpm exec node --test tests/account.test.mjs` to exercise the verifier with temporary synthetic signing keys.
