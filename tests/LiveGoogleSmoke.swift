import Foundation

// No account, Keychain access, browser, network or interactive prompts.
@main struct LiveGoogleSmoke {
    static func main() throws {
        let clientFile = #"{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"synthetic","auth_uri":"https://example.invalid","token_uri":"https://example.invalid"}}"#
        let client = try LiveGoogle.Client(file: Data(clientFile.utf8))
        let login = LiveGoogle.Login(client: client, sources: [.calendar])
        let redirect = "http://127.0.0.1:12345/"
        let url = try login.authorize(redirect: redirect)
        func params(_ url: URL) -> [String: String] {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value!) })
        }
        let auth = params(url)
        precondition(url.host == "accounts.google.com" && url.scheme == "https")
        precondition(auth["code_challenge_method"] == "S256" && auth["code_challenge"]?.count == 43)
        precondition(auth["state"] == login.state && auth["redirect_uri"] == redirect)
        precondition(auth["scope"] == LiveGoogle.Source.calendar.scope && auth["client_secret"] == nil)
        precondition(login.verifier.count == 43 && !url.absoluteString.contains(login.verifier))
        let callback = "/?code=example%2Fvalue&state=" + login.state
        let code = try login.code(callback)
        precondition(code == "example/value")
        for bad in ["/?code=x", "/?state=wrong&code=x", callback + "&code=replay",
                    callback + "&state=changed", callback + "&error=denied", "/other" + callback] {
            precondition((try? login.code(bad)) == nil)
        }
        let timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = ISO8601DateFormatter().date(from: "2026-03-28T13:00:00Z")!
        let tomorrow = try LiveGoogle.parse(#"{"source":"calendar","query":"tomorrow"}"#, now: now, zone: timeZone)
        let day = params(tomorrow.url)
        precondition(day["timeMin"] == "2026-03-28T23:00:00Z" && day["timeMax"] == "2026-03-29T22:00:00Z")
        precondition(day["timeZone"] == "Europe/Berlin" && day["singleEvents"] == "true" && day["orderBy"] == "startTime")
        precondition(tomorrow.preview.contains("2026-03-29") && tomorrow.url.host == "www.googleapis.com")
        let sameDate = try LiveGoogle.parse(#"{"source":"calendar","query":"2026-03-29"}"#, now: now, zone: timeZone)
        precondition(sameDate.url == tomorrow.url)
        let mail = try LiveGoogle.parse(#"{"source":"gmail","query":"from:me+work@example.com &maxResults=30"}"#)
        let search = params(mail.url)
        precondition(mail.url.host == "gmail.googleapis.com" && mail.url.absoluteString.contains("%2B"))
        precondition(search["q"] == mail.query && search["maxResults"] == "5")
        precondition(!mail.summary.contains("example.com") && mail.preview.contains("example.com"))
        for bad in [#"{"source":"gmail","query":""}"#, #"{"source":"send","query":"hello"}"#,
                    #"{"source":"gmail","query":"x\nhidden"}"#, #"{"source":"gmail","query":"x","url":"other"}"#,
                    #"{"source":"calendar","query":"2026-02-29"}"#, #"{"source":"calendar","query":"anything"}"#] {
            precondition((try? LiveGoogle.parse(bad)) == nil)
        }
        let empty = try LiveGoogle.events([:])
        precondition(empty.isEmpty && (try? LiveGoogle.events(["items": "invalid"])) == nil)
        let meetings = try LiveGoogle.events(["items": [
            ["summary": "Holiday", "start": ["date":"2026-03-29"], "description":"private"],
            ["summary": "Cancelled", "status":"cancelled"],
            ["summary": "Planning", "start":["dateTime":"2026-03-29T09:00:00+02:00"], "location":"private"]
        ] as [LiveGoogle.JSON]])
        precondition(meetings.count == 2 && meetings[0]["start"] == "2026-03-29")
        precondition(meetings[1]["title"] == "Planning" && !String(describing: meetings).contains("private"))
        let headers = try LiveGoogle.headers(["payload": ["headers": [
            ["name":"Subject","value":"Planning"], ["name":"To","value":"private"]]], "snippet":"private"])
        precondition(headers == ["subject":"Planning"])
        print("PASS Google desktop OAuth callback, scope, DST agenda, bounded Gmail query and result projection")
    }
}
