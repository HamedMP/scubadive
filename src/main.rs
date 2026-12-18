mod audio;
mod bridge;
mod screen;
mod session;
mod tailnet;

use anyhow::{Context, Result, ensure};
use axum::{
    Router,
    body::Bytes,
    extract::{DefaultBodyLimit, State},
    http::{HeaderMap, StatusCode as Code, Uri},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use hyper_util::{rt::TokioIo, service::TowerToHyperService};
use session::Session;
use std::{
    io::IsTerminal,
    sync::{Arc, Mutex},
    time::Duration,
};
use tokio::{net::TcpListener, time::timeout};
use tokio_rustls::{
    TlsAcceptor,
    rustls::{
        ServerConfig,
        pki_types::{CertificateDer, PrivateKeyDer, pem::PemObject},
    },
};

struct Approval {
    key: String,
    reply: Mutex<Option<tokio::sync::oneshot::Sender<String>>>,
}

#[derive(Clone)]
struct Host {
    session: Arc<Mutex<Session>>,
    origin: String,
    auto: bool,
    menu: bool,
    remember: bool,
    approval: Option<Arc<Approval>>,
    screen: screen::Sharing,
    menu_screen_control: bool,
    app_control: bool,
}

fn number(h: &HeaderMap, name: &str) -> u64 {
    h.get(name)
        .and_then(|v| v.to_str().ok()?.parse().ok())
        .unwrap_or(0)
}

async fn api(State(host): State<Host>, uri: Uri, h: HeaderMap, data: Bytes) -> Response {
    if h.get("origin").is_none_or(|o| o != host.origin.as_str()) {
        return Code::FORBIDDEN.into_response();
    }
    let auth = h
        .get("authorization")
        .and_then(|v| v.to_str().ok()?.strip_prefix("Bearer "))
        .unwrap_or("");
    if uri.path() == "/approve" {
        use subtle::ConstantTimeEq;
        let Some(gate) = &host.approval else {
            return Code::FORBIDDEN.into_response();
        };
        if !bool::from(gate.key.as_bytes().ct_eq(auth.as_bytes())) {
            return Code::FORBIDDEN.into_response();
        }
        let Some(reply) = gate.reply.lock().unwrap().take() else {
            return Code::CONFLICT.into_response();
        };
        let _ = reply.send(String::from_utf8_lossy(&data).into_owned());
        return Code::NO_CONTENT.into_response();
    }
    if uri.path() == "/pair" {
        let code = h.get("x-code").and_then(|v| v.to_str().ok()).unwrap_or("");
        if code.len() != 6 || !code.bytes().all(|x| x.is_ascii_digit()) {
            return Code::BAD_REQUEST.into_response();
        }
        let Some(key) = host.session.lock().unwrap().pair(auth) else {
            return Code::UNAUTHORIZED.into_response();
        };
        if !host.auto {
            if host.menu {
                eprintln!("SCUBA approve");
            } else {
                eprintln!("Enter the six digits shown on your phone within 60 seconds.");
            }
            let (send, recv) = tokio::sync::oneshot::channel();
            if let Some(gate) = &host.approval {
                *gate.reply.lock().unwrap() = Some(send);
            } else {
                std::thread::spawn(move || {
                    let mut line = String::new();
                    if std::io::stdin().read_line(&mut line).is_ok() {
                        let _ = send.send(line);
                    }
                });
            }
            if !matches!(timeout(Duration::from_secs(60), recv).await, Ok(Ok(line)) if line.trim()==code)
            {
                host.session.lock().unwrap().end();
                return Code::FORBIDDEN.into_response();
            }
        }
        if host.menu {
            host.screen
                .listen(host.session.clone(), host.menu_screen_control);
        }
        if host.menu {
            // This channel is the menu's private event pipe. Never print a
            // reusable credential to an interactive console or a normal CLI.
            if host.remember {
                eprintln!("SCUBA trust {key}");
            }
            eprintln!("SCUBA paired");
        } else {
            eprintln!("Paired. The microphone is off.");
        }
        return (
            [("content-type", "application/json")],
            serde_json::json!({"key":key,"screen":host.screen.enabled(),"skydive":host.app_control}).to_string(),
        )
            .into_response();
    }
    if uri.path() == "/frame" {
        if !host.session.lock().unwrap().authorized(auth) {
            return Code::UNAUTHORIZED.into_response();
        }
        let frame = match host.screen.frame().await {
            Ok(frame) => frame,
            Err(status) => return status.into_response(),
        };
        let mut session = host.session.lock().unwrap();
        session.tick();
        if !session.authorized(auth) {
            return Code::UNAUTHORIZED.into_response();
        }
        return ([("content-type", "image/jpeg")], frame).into_response();
    }
    let turn = number(&h, "x-turn");
    let seq = number(&h, "x-seq");
    let mut session = host.session.lock().unwrap();
    if !session.authorized(auth) {
        // A ping racing a helper failure must not erase the phone's Keychain
        // entry. Only explicit revocation invalidates a remembered credential.
        if host.menu && session.ended && session.recognizes(auth) {
            return Code::SERVICE_UNAVAILABLE.into_response();
        }
        return Code::UNAUTHORIZED.into_response();
    }
    match uri.path() {
        "/ping" => {
            if host.menu {
                eprintln!("SCUBA heartbeat");
            }
            let state = if host.screen.enabled() { "on" } else { "off" };
            let control = if host.app_control { "on" } else { "off" };
            return (
                Code::NO_CONTENT,
                [
                    ("x-scubadive-screen", state),
                    ("x-scubadive-skydive", control),
                    ("x-scubadive-input", control),
                    (
                        "x-scubadive-voice-tools",
                        if session.supports_tests() {
                            "on"
                        } else {
                            "off"
                        },
                    ),
                ],
            )
                .into_response();
        }
        "/skydive/open" | "/skydive/stop" | "/skydive/input-mac" | "/skydive/input-phone" => {
            if !host.app_control || !data.is_empty() {
                return Code::FORBIDDEN.into_response();
            }
            session.control(match uri.path() {
                "/skydive/open" => audio::AppAction::Open,
                "/skydive/stop" => audio::AppAction::Quit,
                "/skydive/input-mac" => audio::AppAction::BuiltInInput,
                "/skydive/input-phone" => audio::AppAction::PhoneInput,
                _ => unreachable!(),
            })
        }
        "/skydive/mute" if turn > 0 && data.is_empty() && host.app_control => {
            session.mute_skydive(turn)
        }
        "/disconnect" if turn > 0 && data.is_empty() => {
            if !session.disconnect(turn) {
                return Code::CONFLICT.into_response();
            }
            host.screen.stop();
            if host.menu {
                eprintln!("SCUBA disconnected");
            }
            if session.ended {
                Code::SERVICE_UNAVAILABLE
            } else {
                Code::NO_CONTENT
            }
        }
        "/end" => {
            if host.menu {
                eprintln!("SCUBA forget");
            }
            session.revoke();
            Code::NO_CONTENT
        }
        "/test-start" if turn > 0 && data.is_empty() && host.menu => {
            let status = session.start_test(turn);
            if status == Code::NO_CONTENT {
                eprintln!("SCUBA voice-test");
            }
            status
        }
        "/start" if turn > 0 => {
            let status = session.start(turn);
            if host.menu {
                match status {
                    Code::PRECONDITION_FAILED => eprintln!("SCUBA launcher-busy"),
                    Code::FORBIDDEN => eprintln!("SCUBA access-denied"),
                    Code::UNPROCESSABLE_ENTITY => eprintln!("SCUBA input-unavailable"),
                    Code::BAD_GATEWAY => eprintln!("SCUBA connection-failed"),
                    Code::FAILED_DEPENDENCY => eprintln!("SCUBA launcher-unavailable"),
                    Code::NO_CONTENT => eprintln!("SCUBA voice-ready"),
                    _ => (),
                }
            }
            status
        }
        "/audio" => session.write(turn, seq, &data),
        "/mute" if turn > 0 => {
            session.mute(turn);
            if session.ended {
                Code::SERVICE_UNAVAILABLE
            } else {
                Code::NO_CONTENT
            }
        }
        _ => Code::BAD_REQUEST,
    }
    .into_response()
}

async fn bounded_request(req: axum::extract::Request, next: axum::middleware::Next) -> Response {
    let seconds = if req.uri().path() == "/pair" { 65 } else { 12 };
    timeout(Duration::from_secs(seconds), next.run(req))
        .await
        .unwrap_or_else(|_| Code::REQUEST_TIMEOUT.into_response())
}

fn routes(state: Host) -> Router {
    let mut app = Router::new();
    if state.menu {
        app = app
            .route(
                "/relay",
                get(|| async { axum::response::Html(include_str!("../web/relay.html")) }),
            )
            .route(
                "/relay.js",
                get(|| async {
                    (
                        [("content-type", "application/javascript")],
                        include_str!("../web/relay.js"),
                    )
                }),
            );
    }
    for (path, kind, source) in [
        (
            "/",
            "text/html; charset=utf-8",
            include_str!("../web/index.html"),
        ),
        (
            "/host",
            "text/html; charset=utf-8",
            include_str!("../web/index.html"),
        ),
        (
            "/ocean.js",
            "application/javascript",
            include_str!("../web/ocean.js"),
        ),
        (
            "/qr.js",
            "application/javascript",
            include_str!("../web/qr.js"),
        ),
        (
            "/pairing.js",
            "application/javascript",
            include_str!("../web/pairing.js"),
        ),
        (
            "/receiver.js",
            "application/javascript",
            include_str!("../web/receiver.js"),
        ),
        (
            "/welcome.js",
            "application/javascript",
            include_str!("../web/welcome.js"),
        ),
        (
            "/reef.js",
            "application/javascript",
            include_str!("../web/reef.js"),
        ),
        (
            "/transport.js",
            "application/javascript",
            include_str!("../web/transport.js"),
        ),
        (
            "/favicon.svg",
            "image/svg+xml",
            include_str!("../web/favicon.svg"),
        ),
        (
            "/water.js",
            "application/javascript",
            include_str!("../web/water.js"),
        ),
        ("/style.css", "text/css", include_str!("../web/style.css")),
        (
            "/app.js",
            "application/javascript",
            include_str!("../web/app.js"),
        ),
        (
            "/mic.js",
            "application/javascript",
            include_str!("../web/mic.js"),
        ),
        (
            "/worklet.js",
            "application/javascript",
            include_str!("../web/worklet.js"),
        ),
    ] {
        app = app.route(
            path,
            get(move || async move { ([("content-type", kind)], source) }),
        );
    }
    app.route("/health",get(||async{Code::NO_CONTENT}))
    .route("/skydive/mute",post(api))
    .route("/skydive/open",post(api))
    .route("/skydive/stop",post(api))
    .route("/skydive/input-mac",post(api))
    .route("/skydive/input-phone",post(api))
    .route("/{action}",post(api)).layer(DefaultBodyLimit::max(session::FRAME))
    .layer(axum::middleware::from_fn(bounded_request))
    .layer(axum::middleware::map_response(async |mut response:Response|{
        for (name,value) in [
            ("cache-control","no-store"),("referrer-policy","no-referrer"),
            ("permissions-policy","microphone=(self), camera=(), geolocation=()"),
            ("content-security-policy","default-src 'self'; connect-src 'self' wss://scubadive.dev; img-src 'self' blob:; frame-ancestors 'none'; base-uri 'none'; object-src 'none'; form-action 'none'"),
            ("x-content-type-options","nosniff")
        ] { response.headers_mut().insert(name,value.parse().unwrap()); }
        response
    })).with_state(state)
}

fn tls(cert: &str, key: &str) -> Result<TlsAcceptor> {
    let chain = CertificateDer::pem_file_iter(cert)?.collect::<Result<Vec<_>, _>>()?;
    let cfg = ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(chain, PrivateKeyDer::from_pem_file(key)?)?;
    Ok(TlsAcceptor::from(Arc::new(cfg)))
}

async fn serve<S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static>(
    io: S,
    app: Router,
) {
    let _ = hyper::server::conn::http1::Builder::new()
        .timer(hyper_util::rt::TokioTimer::new())
        .header_read_timeout(Duration::from_secs(30))
        .serve_connection(TokioIo::new(io), TowerToHyperService::new(app))
        .await;
}

#[tokio::main(worker_threads = 4)]
async fn main() -> Result<()> {
    let mut args: Vec<_> = std::env::args().skip(1).collect();
    let usage = "scubadive <skydive|mac|linux|stdout|test> [--screen] [--web | --tailscale | --via https://host.ts.net | --tls ADDRESS:PORT https://host:port cert.pem key.pem]";
    if args.is_empty() || args[0] == "--help" {
        eprintln!("{usage}");
        return Ok(());
    }
    let share = args.get(1).is_some_and(|s| s == "--screen");
    if share {
        ensure!(
            matches!(args[0].as_str(), "skydive" | "mac"),
            "screen requires the Mac session guard"
        );
        args.remove(1);
        eprintln!("The paired phone may view the entire primary screen until this session ends.");
    }
    let menu = args
        .get(1)
        .is_some_and(|s| matches!(s.as_str(), "--menu" | "--menu-tailscale"));
    let restore = menu && args.get(2).is_some_and(|arg| arg == "--restore");
    if restore {
        ensure!(
            !share && !std::io::stdin().is_terminal(),
            "Restore requires a private menu pipe and sharing off"
        );
        args.remove(2);
    }
    let paused = restore && args.get(2).is_some_and(|arg| arg == "--paused");
    if paused {
        args.remove(2);
    }
    let remember = menu && !restore && args.get(2).is_some_and(|arg| arg == "--remember");
    if remember {
        ensure!(
            !std::io::stderr().is_terminal(),
            "Remembering a phone requires the private menu pipe"
        );
        args.remove(2);
    }
    if menu {
        args[1] = if args[1] == "--menu" {
            "--web"
        } else {
            "--tailscale"
        }
        .to_owned();
    }
    // A force-quit menu must never leave access running in an orphaned host.
    // SAFETY: getppid has no arguments or preconditions.
    let parent = menu.then(|| unsafe { libc::getppid() });
    ensure!(parent != Some(1), "Scubadive menu closed");
    let target = args[0].as_str();
    ensure!(
        target != "stdout" || !std::io::stdout().is_terminal(),
        "pipe stdout to a PCM consumer"
    );
    let (bind, origin, acceptor) = match &args[1..] {
        [] => ("127.0.0.1:8787", None, None),
        [flag] if flag == "--tailscale" || flag == "--web" => ("127.0.0.1:0", None, None),
        [flag, url] if flag == "--via" => ("127.0.0.1:8787", Some(url), None),
        [flag, addr, url, cert, key] if flag == "--tls" => {
            (addr.as_str(), Some(url), Some(tls(cert, key)?))
        }
        _ => anyhow::bail!("{usage}"),
    };
    let listener = TcpListener::bind(bind)
        .await
        .context("cannot bind Scubadive listener")?;
    let mut route = None;
    let origin = if args.get(1).is_some_and(|s| s == "--tailscale") {
        let (service, url) = tailnet::Route::start(listener.local_addr()?.port()).await?;
        route = Some(service);
        url
    } else if let Some(url) = origin {
        let uri = url.parse::<Uri>()?;
        ensure!(
            uri.scheme_str() == Some("https")
                && uri
                    .authority()
                    .is_some_and(|a| !a.as_str().contains('@') && format!("https://{a}") == *url),
            "use an HTTPS origin without a trailing slash"
        );
        url.clone()
    } else {
        format!("http://{}", listener.local_addr()?)
    };
    let mut session = Session::new(bridge::open(target, menu)?);
    if menu
        && matches!(target, "skydive" | "mac" | "test")
        && std::env::var("SCUBADIVE_TEST_PIPE").as_deref() == Ok("1")
        && !std::io::stdout().is_terminal()
    {
        // Only the local menu receives test clips. Never put PCM on the
        // diagnostics stream or let a slow reader stall voice or revocation.
        let (tx, rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(1);
        std::thread::spawn(move || {
            use std::io::Write;
            let mut out = std::io::stdout().lock();
            for clip in rx {
                if out
                    .write_all(&(clip.len() as u32).to_be_bytes())
                    .and_then(|_| out.write_all(&clip))
                    .and_then(|_| out.flush())
                    .is_err()
                {
                    break;
                }
            }
        });
        session.enable_tests(tx);
    }
    if restore {
        let mut saved = String::new();
        std::io::stdin().read_line(&mut saved)?;
        ensure!(saved.ends_with('\n'), "Missing saved phone");
        saved.pop();
        session.restore(saved)?;
        session.set_paused(paused);
    }
    let screen = screen::Sharing::new(share)?;
    let via_web = args.get(1).is_some_and(|s| s == "--web");
    let phone_origin = if via_web {
        "https://scubadive.dev/pair"
    } else {
        &origin
    };
    let manual = session::token()[..20].to_owned();
    let approval = (via_web && !menu).then(|| {
        Arc::new(Approval {
            key: session::token(),
            reply: Mutex::new(None),
        })
    });
    if via_web && !restore {
        session.set_code(&manual);
    }
    let link = format!("{phone_origin}#{}", session.invite());
    if let Some(gate) = &approval {
        let local = format!("{origin}/host#{manual}.{}", gate.key);
        if cfg!(target_os = "macos") && target != "test" {
            let opened = std::process::Command::new("/usr/bin/open")
                .arg(&local)
                .status()?;
            ensure!(opened.success(), "Open the Mac browser to pair");
        } else {
            eprintln!("Private host tab: {local}");
        }
    }
    if restore {
        if via_web {
            eprintln!(
                "SCUBA host {origin}/relay#resume.{}",
                session.approved_key()?
            );
        }
        eprintln!("SCUBA restored");
    } else if menu {
        if via_web {
            eprintln!("SCUBA host {origin}/relay#{}", session.invite());
            eprintln!("SCUBA manual {manual}");
        }
        eprintln!("SCUBA invite {link}");
    } else if via_web && target != "test" {
        eprintln!("Scan the QR in the Mac browser tab and enter your phone’s digits there.");
    } else {
        let qr = qrcode::QrCode::new(&link)
            .map_err(|_| anyhow::anyhow!("invitation too long"))?
            .render::<qrcode::render::unicode::Dense1x2>()
            .build();
        let qr = if std::io::stderr().is_terminal() {
            qr.lines()
                .map(|line| format!("\x1b[30;107m{line}\x1b[0m"))
                .collect::<Vec<_>>()
                .join("\n")
        } else {
            qr
        };
        eprintln!(
            "Private invitation, valid for two minutes. Keep this terminal private.\n{qr}\n{link}"
        );
    }
    let state = Host {
        session: Arc::new(Mutex::new(session)),
        origin,
        screen,
        approval,
        menu,
        remember,
        app_control: menu && target == "skydive",
        menu_screen_control: menu && matches!(target, "skydive" | "mac"),
        auto: target == "test" && args.len() == 1,
    };
    if restore {
        state
            .screen
            .listen(state.session.clone(), state.menu_screen_control);
    }
    let app = routes(state.clone());
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    let mut tick = tokio::time::interval(Duration::from_millis(100));
    let slots = Arc::new(tokio::sync::Semaphore::new(32));
    let mut jobs = tokio::task::JoinSet::new();
    loop {
        tokio::select! {
            _=tokio::signal::ctrl_c()=>break,
            _=term.recv()=>break,
            _=tick.tick()=>{
                // SAFETY: getppid has no arguments or preconditions.
                if parent.is_some_and(|id| id != unsafe { libc::getppid() }) {
                    break
                }
                if route.as_mut().is_some_and(tailnet::Route::exited) {
                    eprintln!("Private route closed.");
                    break
                }
                let mut s=state.session.lock().unwrap();
                s.tick();
                if s.ended {break}
            }
            Some(_)=jobs.join_next()=>(),
            client=listener.accept()=>{
                let (socket,_)=client?;
                let Ok(permit)=slots.clone().try_acquire_owned() else {continue};
                let app=app.clone();
                let acceptor=acceptor.clone();
                jobs.spawn(async move {
                    let _permit=permit;
                    if let Some(tls)=acceptor {
                        if let Ok(Ok(stream))=timeout(Duration::from_secs(10),tls.accept(socket)).await {
                            serve(stream,app).await;
                        }
                    } else {serve(socket,app).await;}
                });
            }
        }
    }
    state.session.lock().unwrap().end();
    jobs.shutdown().await;
    if menu {
        eprintln!("SCUBA ended");
    } else {
        eprintln!("Session ended.");
    }
    Ok(())
}

#[cfg(test)]
mod transport_tests;
