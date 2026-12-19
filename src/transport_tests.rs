// Exercise the HTTP server and browser wire format with a synthetic sink.
// A duplex stream requires neither an open port nor microphone privileges.
use super::*;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

#[derive(Default, Clone)]
struct Recorder(Arc<Mutex<Vec<u8>>>);
impl audio::Sink for Recorder {
    fn write(&mut self, pcm: &[u8]) -> Result<()> {
        self.0.lock().unwrap().extend_from_slice(pcm);
        Ok(())
    }
    fn mute(&mut self) -> Result<()> {
        Ok(())
    }
}

async fn request(app: &Router, path: &str, key: &str, origin: &str, body: &[u8]) -> (u16, String) {
    request_turn(app, path, key, origin, body, 1).await
}

async fn request_turn(
    app: &Router,
    path: &str,
    key: &str,
    origin: &str,
    body: &[u8],
    turn: u64,
) -> (u16, String) {
    let (mut client, server) = tokio::io::duplex(32768);
    let task = tokio::spawn(serve(server, app.clone()));
    let method = if path == "/" { "GET" } else { "POST" };
    let head = format!(
        "{method} {path} HTTP/1.1\r\nHost: laptop\r\nOrigin: {origin}\r\nAuthorization: Bearer {key}\r\nX-Code: 007001\r\nX-Turn: {turn}\r\nX-Seq: 1\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    client.write_all(head.as_bytes()).await.unwrap();
    client.write_all(body).await.unwrap();
    let mut result = String::new();
    client.read_to_string(&mut result).await.unwrap();
    task.await.unwrap();
    (result[9..12].parse().unwrap(), result)
}

#[tokio::test]
async fn pair_stream_mute_end() {
    let recorder = Recorder::default();
    let session = Session::new(Box::new(recorder.clone()));
    let invite = session.invite().to_owned();
    let origin = "https://laptop";
    let app = routes(Host {
        session: Arc::new(Mutex::new(session)),
        origin: origin.into(),
        auto: true,
        menu: false,
        remember: false,
        approval: None,
        screen: screen::Sharing::new(false).unwrap(),
        app_control: false,
        menu_screen_control: false,
    });
    let (status, page) = request(&app, "/", "", origin, &[]).await;
    assert_eq!(status, 200);
    assert!(page.contains("Scubadive") && !page.contains(&invite));
    assert_eq!(
        request(&app, "/pair", &invite, "https://other", &[])
            .await
            .0,
        403
    );
    assert_eq!(request(&app, "/pair", "bad", origin, &[]).await.0, 401);
    let (status, result) = request(&app, "/pair", &invite, origin, &[]).await;
    assert_eq!(status, 200);
    let key = result
        .split("\"key\":\"")
        .nth(1)
        .unwrap()
        .split('"')
        .next()
        .unwrap();
    assert_eq!(key.len(), 64);
    assert_eq!(
        request(&app, "/skydive/open", key, origin, &[]).await.0,
        403
    );
    assert_eq!(
        request(&app, "/skydive/stop", key, origin, &[]).await.0,
        403
    );
    assert_eq!(request(&app, "/pair", &invite, origin, &[]).await.0, 401);
    assert_eq!(request(&app, "/frame", "bad", origin, &[]).await.0, 401);
    assert_eq!(request(&app, "/frame", key, origin, &[]).await.0, 403);
    let pcm = [42; session::FRAME];
    assert_eq!(request(&app, "/start", &invite, origin, &[]).await.0, 401);
    assert_eq!(request(&app, "/audio", key, origin, &pcm).await.0, 409);
    assert_eq!(request(&app, "/start", key, origin, &[]).await.0, 204);
    assert_eq!(
        request(&app, "/audio", key, origin, &[0; 4000]).await.0,
        413
    );
    assert_eq!(request(&app, "/audio", key, origin, &pcm).await.0, 204);
    assert_eq!(request(&app, "/mute", key, origin, &[]).await.0, 204);
    assert_eq!(request(&app, "/audio", key, origin, &pcm).await.0, 409);
    assert_eq!(request(&app, "/end", key, origin, &[]).await.0, 204);
    assert_eq!(request(&app, "/ping", key, origin, &[]).await.0, 401);
    assert_eq!(*recorder.0.lock().unwrap(), pcm);
}

#[tokio::test]
async fn menu_sharing_is_local_revocable_and_independent_of_voice() {
    use std::path::Path;
    let fixture = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/screen-fixture.sh");
    let origin = "https://laptop";
    let screen = screen::Sharing::new(false).unwrap();
    let recorder = Recorder::default();
    let mut session = Session::new(Box::new(recorder.clone()));
    let invite = session.invite().to_owned();
    let key = session.pair(&invite).unwrap();
    let app = routes(Host {
        session: Arc::new(Mutex::new(session)),
        origin: origin.into(),
        auto: false,
        menu: true,
        remember: false,
        approval: None,
        screen: screen.clone(),
        app_control: false,
        menu_screen_control: true,
    });
    let call = |path| request(&app, path, &key, origin, &[]);
    assert_eq!(call("/start").await.0, 204);
    assert_eq!(call("/screen-on").await.0, 400);
    assert!(screen.request(Path::new("/usr/bin/false")).await.is_err());
    assert_eq!(call("/frame").await.0, 403);
    assert!(call("/ping").await.1.contains("x-scubadive-screen: off"));

    screen.request(&fixture).await.unwrap();
    assert!(call("/ping").await.1.contains("x-scubadive-screen: on"));
    assert_eq!(request(&app, "/frame", "bad", origin, &[]).await.0, 401);
    let (status, data) = call("/frame").await;
    assert_eq!(status, 200);
    assert!(data.ends_with("test"));

    tokio::time::sleep(Duration::from_millis(110)).await;
    let pending = call("/frame");
    tokio::pin!(pending);
    assert!(
        timeout(Duration::from_millis(50), &mut pending)
            .await
            .is_err()
    );
    assert_eq!(call("/frame").await.0, 429);
    screen.stop();
    assert_eq!(
        timeout(Duration::from_millis(250), pending)
            .await
            .unwrap()
            .0,
        403
    );
    assert_eq!(call("/frame").await.0, 403);
    let pcm = [12; session::FRAME];
    assert_eq!(request(&app, "/audio", &key, origin, &pcm).await.0, 204);
    assert_eq!(*recorder.0.lock().unwrap(), pcm);
    screen.request(&fixture).await.unwrap();
    assert_eq!(call("/frame").await.0, 200);
    assert_eq!(
        request(&app, "/disconnect", "invalid", origin, &[]).await.0,
        401
    );
    assert!(screen.enabled());
    assert_eq!(call("/disconnect").await.0, 204);
    assert!(!screen.enabled());
    assert_eq!(call("/frame").await.0, 403);
    assert_eq!(call("/ping").await.0, 204);
    assert_eq!(call("/start").await.0, 409);
    assert_eq!(request(&app, "/audio", &key, origin, &pcm).await.0, 409);
    assert_eq!(call("/end").await.0, 204);
    assert_eq!(call("/frame").await.0, 401);
}

#[tokio::test]
async fn paired_skydive_commands_are_scoped_and_mute_before_quitting() {
    struct Mock(Arc<Mutex<Vec<&'static str>>>);
    impl audio::Sink for Mock {
        fn write(&mut self, _: &[u8]) -> Result<()> {
            Ok(())
        }
        fn mute(&mut self) -> Result<()> {
            self.0.lock().unwrap().push("mute");
            Ok(())
        }
        fn control(&mut self, action: audio::AppAction) -> Result<bool> {
            self.0.lock().unwrap().push(match action {
                audio::AppAction::Open => "open",
                audio::AppAction::MuteSkydive => "mute-skydive",
                audio::AppAction::Quit => "quit",
                audio::AppAction::BuiltInInput => "built-in",
                audio::AppAction::PhoneInput => "phone",
            });
            Ok(true)
        }
    }
    let log = Arc::new(Mutex::new(Vec::new()));
    let mut session = Session::new(Box::new(Mock(log.clone())));
    let invite = session.invite().to_owned();
    let key = session.pair(&invite).unwrap();
    let origin = "https://laptop";
    let app = routes(Host {
        session: Arc::new(Mutex::new(session)),
        origin: origin.into(),
        auto: false,
        menu: true,
        remember: false,
        approval: None,
        screen: screen::Sharing::new(false).unwrap(),
        menu_screen_control: false,
        app_control: true,
    });
    let (_, ping) = request(&app, "/ping", &key, origin, &[]).await;
    assert!(ping.contains("x-scubadive-skydive: on"));
    assert_eq!(
        request(&app, "/skydive/open", &invite, origin, &[]).await.0,
        401
    );
    assert_eq!(
        request(&app, "/skydive/stop", &key, "https://other", &[])
            .await
            .0,
        403
    );
    assert_eq!(
        request(&app, "/skydive/open", &key, origin, b"other")
            .await
            .0,
        403
    );
    assert_eq!(
        request(&app, "/skydive/other", &key, origin, &[]).await.0,
        404
    );
    assert!(ping.contains("x-scubadive-input: on"));
    assert_eq!(
        request(&app, "/skydive/mute", &invite, origin, &[]).await.0,
        401
    );
    assert_eq!(
        request(&app, "/skydive/mute", &key, origin, b"other")
            .await
            .0,
        400
    );
    for path in ["/skydive/input-mac", "/skydive/input-phone"] {
        assert_eq!(request(&app, path, &invite, origin, &[]).await.0, 401);
        assert_eq!(request(&app, path, &key, origin, b"other").await.0, 403);
    }
    assert_eq!(
        request(&app, "/skydive/open", &key, origin, &[]).await.0,
        204
    );
    assert_eq!(request(&app, "/start", &key, origin, &[]).await.0, 204);
    assert_eq!(
        request_turn(&app, "/skydive/mute", &key, origin, &[], 2)
            .await
            .0,
        204
    );
    assert_eq!(
        request(&app, "/skydive/mute", &key, origin, &[]).await.0,
        409
    );
    assert_eq!(request(&app, "/start", &key, origin, &[]).await.0, 409);
    for path in [
        "/skydive/input-mac",
        "/skydive/input-phone",
        "/skydive/stop",
        "/end",
    ] {
        assert_eq!(request(&app, path, &key, origin, &[]).await.0, 204);
    }
    assert_eq!(
        request(&app, "/skydive/open", &key, origin, &[]).await.0,
        401
    );
    assert_eq!(
        *log.lock().unwrap(),
        ["open", "mute", "mute-skydive", "built-in", "phone", "quit"]
    );
}

#[tokio::test]
async fn trusted_menu_distinguishes_an_outage_from_revocation() {
    let origin = "https://laptop";
    let key = session::token();
    let mut saved = Session::new(audio::open("test").unwrap());
    saved.restore(key.clone()).unwrap();
    let session = Arc::new(Mutex::new(saved));
    let app = routes(Host {
        session: session.clone(),
        origin: origin.into(),
        auto: false,
        menu: true,
        remember: false,
        approval: None,
        screen: screen::Sharing::new(false).unwrap(),
        app_control: false,
        menu_screen_control: false,
    });
    // Phone Live is exclusively a native WebRTC relay operation. Even an
    // approved bearer cannot submit an offer through the HTTP helper.
    let offer = br#"{"sdp":"v=0","hint":""}"#;
    assert_eq!(request(&app, "/live", &key, origin, offer).await.0, 400);
    assert_eq!(request(&app, "/live", "wrong", origin, offer).await.0, 401);
    let ping = || request(&app, "/ping", &key, origin, &[]);
    let (status, response) = ping().await;
    assert_eq!(status, 204);
    assert!(response.contains("x-scubadive-screen: off"));
    assert!(response.contains("x-scubadive-skydive: off"));
    assert_eq!(request(&app, "/pair", &key, origin, &[]).await.0, 401);
    assert_eq!(request(&app, "/end", "wrong", origin, &[]).await.0, 401);
    assert_eq!(ping().await.0, 204);
    session.lock().unwrap().end();
    assert_eq!(ping().await.0, 503);
    assert_eq!(request(&app, "/ping", "wrong", origin, &[]).await.0, 401);
    session.lock().unwrap().revoke();
    assert_eq!(ping().await.0, 401);
}
