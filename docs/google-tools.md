# Read Google Calendar and search Gmail

Ask Live “What's my first meeting tomorrow?” or “Any unread mail from Mara?” The Mac can answer from Google APIs without driving a browser. This optional developer integration uses your own Google Cloud desktop client and one account at a time.

## Connect on your Mac

1. In [Google Cloud](https://console.cloud.google.com/), select your own project. Enable the Google Calendar API, the Gmail API, or both, according to what you want to use.
2. In [Google Auth Platform](https://console.cloud.google.com/auth/overview), configure branding and audience. For an external app in testing, add your own Google account as a test user. In Data Access, add only the scopes you select below.
3. Create a **Desktop app** OAuth client and download its JSON file. Keep this file private, outside your checkout. Scubadive only accepts the desktop format. [Google’s desktop OAuth guide](https://developers.google.com/identity/protocols/oauth2/native-app) explains the flow.
4. With Live stopped, open **Settings → Live → Google Calendar and Gmail**. Select the services you want. Click **Choose JSON and connect…**, select your file and grant the chosen read permissions in your system browser. Return to Settings to check the connection.
5. For a paired iPhone, turn on **Allow requests from this paired iPhone** on your Mac. This grant applies to the current pairing only. Start a new call controlling that Mac.

Scubadive opens a temporary loopback listener on the Mac during authorization. It checks the OAuth state and uses PKCE. The OAuth client and refresh token stay in a separate Mac Keychain entry. The phone never receives them.

## What a read shares

Review the proposed lookup before approving it, including in Hands-free mode. Google receives the query. Live sends selected results to OpenAI so it can answer. Subjects and titles can contain sensitive information. Answers may also appear in transcripts and local History.

| Service | Scope | Results sent to Live |
| --- | --- | --- |
| [Primary calendar](https://developers.google.com/workspace/calendar/api/v3/reference/events/list) | `https://www.googleapis.com/auth/calendar.events.owned.readonly` | Up to 25 event titles and times, including recurring and all-day events. Today, tomorrow, a date or the next seven days use the Mac’s time zone. |
| [Gmail search](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list) | `https://www.googleapis.com/auth/gmail.readonly` | Up to five [message headers](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/get), limited to sender, subject and date. Google requires broader read access because its metadata-only scope cannot search by query. |

The integration cannot send mail, change events or fetch attachments. The Calendar scope permits reading owned calendars, and Scubadive queries only the primary one. Screen sharing and desktop control have separate permissions.

## Disconnect or troubleshoot

- Choose **Disconnect on this Mac** to remove the stored grant and clear phone access. To revoke access at Google, remove your client in [Google Account connections](https://myaccount.google.com/connections).
- If access expires, disconnect and reconnect. External test projects with these permissions typically have [seven-day refresh tokens](https://developers.google.com/identity/protocols/oauth2#expiration).
- If Google rejects the request, check that the correct API is enabled and the chosen account belongs to the project’s audience. Workspace admins may restrict access.
- Before distributing a shared OAuth client, review [Google’s Gmail verification requirements](https://developers.google.com/workspace/gmail/api/auth/scopes) and [Calendar scopes](https://developers.google.com/workspace/calendar/api/auth). Gmail read access is restricted. Transmitting restricted data can require a security assessment.
