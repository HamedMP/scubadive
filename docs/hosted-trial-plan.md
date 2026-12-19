# A ten-minute Live trial for Mac

**Future proposal.** This plan adds no sign-up flow, hosted service, charges or App Store listing. Keep the public download, existing pairing and [invite broker](../cloud/README.md) unchanged. Review this design before provisioning resources or enabling paid upstream traffic.

## The experience

Offer **Try 10 minutes free** alongside **Use my own API key**. Require Clerk sign-in and a verified identity only for the hosted trial. Keep pairing and local features available without an account. Show remaining time, microphone use, the hosted media route and the Mac’s History setting before starting. Start with voice only to limit cost and exposure. Defer hosted screen sharing and desktop control to a separate review.

Grant **600 seconds total per verified account**, across devices and calls, with one active call. Count connected time from upstream readiness, including mute and silence. Show the server deadline and warn before time runs out. At zero, end the call. Never start a paid session automatically.

**Bring your own key (BYOK)** remains optional before and after the trial. Keep the key in the Mac Keychain and connect directly to OpenAI. Scubadive charges no BYOK fee and deducts no trial seconds. OpenAI bills the user’s own project. Require a separate, explicit start.

## Identity and abuse controls

- Use a system browser for Clerk sign-in. Bind the return to the initiating app with state and PKCE. Validate each session token in the Worker against the configured issuer, signature, expiry, allowed client and audience where configured. Check verification status server-side. Follow [Clerk’s token verification guidance](https://clerk.com/docs/guides/sessions/manual-jwt-verification).
- Derive a stable trial identifier from the verified Clerk subject using a server-side HMAC. Before issuing a grant, atomically insert a D1 enrollment row with unique constraints on the subject digest and a keyed digest of the verified identity. Reuse an existing subject’s enrollment and reject duplicate identities on different accounts. Fail closed if enrollment cannot be verified. Never trust a client-supplied user ID, elapsed time or balance. Changing a verified address must not refresh the original grant.
- Rate-limit sign-ups and starts by account and network. Challenge suspicious bursts, cap global concurrency and spend, and provide an emergency stop. Multiple identities can still defeat account limits. Avoid permanent device fingerprinting.

## Reserve, run and settle

1. **Reserve.** Route every start to one [Durable Object](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/) per trial identifier. In one local transaction, check the request’s idempotency key, reject overlap or exhaustion, reserve the entire remaining balance, assign a unique lease and record a short setup deadline. Persist an outbox event with the reservation. A retried start returns the same state and never creates another upstream call.
2. **Connect.** Keep the dedicated project’s master key in [Worker secrets](https://developers.cloudflare.com/workers/configuration/secrets/). Use fixed upstream configuration, bounded audio rates and no client-selected models or tools. Give the app only a short-lived, single-use connection ticket bound to this lease. The hosted gateway owns the upstream connection and relays audio, so disclose that it processes the conversation.
3. **Enforce.** On readiness, persist the absolute deadline before forwarding media. Check the lease and deadline on each frame in both directions. At expiry, stop traffic and terminate upstream independently of the app. Add a watchdog for idle connections and recovery after crashes. Require a tested upstream expiry or independently enforceable termination path before launch. The existing direct WebRTC invite flow, client timer and delayed alarms alone cannot guarantee cutoff.
4. **Settle.** In a second local transaction, debit verified elapsed time once, release unused time and close the lease. Track milliseconds to avoid rounding gains. Refund confirmed pre-start failures. Quarantine uncertain starts until reconciliation confirms termination. Fence late callbacks by lease ID so they cannot affect a newer call.
5. **Reconcile.** Replay the durable outbox into an append-only [D1 ledger](https://developers.cloudflare.com/d1/worker-api/d1-database/) with unique event IDs. Store pseudonymous account and lease IDs, timestamps, state, elapsed time and coarse outcomes. The object owns the balance. D1 writes can lag or repeat. Alert on drift and pause new grants on unresolved mismatches.

## Release checks

- Prove the 600-second ceiling with a fake clock and mock upstream. Test simultaneous devices, repeated callbacks, dropped replies, app termination, expired tickets, revoked accounts, idle audio, gateway crashes and D1 outages. Require separate approval for paid testing or deployment.
- Keep audio, transcripts, app names, keys, tickets and tokens out of service logs and the ledger. Document retention, identity deduplication and deletion. Support in-app account deletion and stop active leases on revocation. Review any retained anti-abuse digest before launch.
- Test a separate [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox) build on a clean Mac. Check signing, networking, microphone access, Keychain and sign-in callbacks. Review screen capture, Accessibility, helper processes and virtual audio drivers separately. Omit unsupported features from the store build.
- Recheck [Apple’s App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) for sign-in choices, account deletion, privacy disclosures, external API keys, digital services and payments. Resolve BYOK eligibility before submission. Supply reviewers with a controlled test path and clear cost disclosures.
