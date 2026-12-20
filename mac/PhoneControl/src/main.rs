// One Mac-initiated iPhone call per process. Only the Mac UI can open the
// private pipes. No server, model-selected connection, shell or Mac fallback.
use base64::{Engine as _, engine::general_purpose::STANDARD};
use ed25519_dalek::{Signer, SigningKey};
use praefectus::iphone::{IphoneConfig, IphoneExecutor, IphoneScreen};
use praefectus::{
    AckState, Action, ActionRequest, ApplicationOperation, AuthorityGrant, CancellationToken,
    Direction, Ed25519AuthorityVerifier, Engine, Executor, InteractionMode, MouseButton,
    PROTOCOL_VERSION, SafetyClass, SignedAuthority, TargetRef, Terminal, VerificationPolicy,
    canonical_authority_bytes, normalized_action_hash,
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::io::{BufRead, IsTerminal, Read, Write};
use std::net::SocketAddr;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use uuid::Uuid;

type Result<T> = std::result::Result<T, &'static str>;
const UNKNOWN: &str =
    "Check your iPhone. The last action could not be verified. Do not retry automatically.";
const INVALID: &str = "Invalid iPhone request. No action sent.";
const STALE: &str = "The iPhone screen changed or expired. No input sent.";

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as i64
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Setup {
    endpoint: SocketAddr,
    pairing: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Request {
    action: String,
    frame_id: u32,
    x: i64,
    y: i64,
    end_x: i64,
    end_y: i64,
    text: String,
}

fn local(endpoint: SocketAddr) -> bool {
    use std::net::IpAddr;
    endpoint.port() != 0
        && match endpoint.ip() {
            IpAddr::V4(ip) => ip.is_private() || ip.is_link_local() || ip.is_loopback(),
            IpAddr::V6(ip) => {
                ip.is_unique_local() || ip.is_unicast_link_local() || ip.is_loopback()
            }
        }
}

fn read<T: serde::de::DeserializeOwned>(input: &mut impl BufRead, limit: u64) -> Result<Option<T>> {
    let mut line = Vec::new();
    let len = input
        .take(limit)
        .read_until(b'\n', &mut line)
        .map_err(|_| INVALID)?;
    if len == 0 {
        return Ok(None);
    }
    if line.last() != Some(&b'\n') {
        return Err(INVALID);
    }
    serde_json::from_slice(&line).map(Some).map_err(|_| INVALID)
}

fn send(value: Value) -> Result<()> {
    let mut out = std::io::stdout().lock();
    writeln!(out, "{value}")
        .and_then(|_| out.flush())
        .map_err(|_| UNKNOWN)
}

fn resolve<'a>(
    apps: &'a std::collections::BTreeMap<String, String>,
    name: &str,
) -> Result<&'a str> {
    if name.trim().is_empty() {
        return Err(INVALID);
    }
    let mut matches = apps
        .iter()
        .filter(|(id, label)| id.as_str() == name || label.to_lowercase() == name.to_lowercase());
    let (id, _) = matches
        .next()
        .ok_or("iPhone app not found. Check the installed app name.")?;
    if matches.next().is_some() {
        return Err("Ambiguous app name. No app opened.");
    }
    Ok(id)
}

impl Request {
    fn input(&self, point: impl Fn(i64, i64) -> Result<TargetRef>) -> Result<(Action, TargetRef)> {
        let start = point(self.x, self.y)?;
        if self.action != "swipe" && (self.end_x != 0 || self.end_y != 0)
            || self.action != "type" && !self.text.is_empty()
        {
            return Err(INVALID);
        }
        let action = match self.action.as_str() {
            "tap" | "long_press" => Action::Click {
                button: if self.action == "tap" {
                    MouseButton::Left
                } else {
                    MouseButton::Right
                },
                count: 1,
                allow_coordinate_fallback: false,
            },
            "swipe" if (self.x, self.y) != (self.end_x, self.end_y) => Action::Drag {
                button: MouseButton::Left,
                to: point(self.end_x, self.end_y)?,
            },
            "scroll_up" | "scroll_down" => Action::Scroll {
                direction: if self.action == "scroll_up" {
                    Direction::Up
                } else {
                    Direction::Down
                },
                amount: 1,
            },
            "home" => Action::Press {
                key: "home".into(),
                count: 1,
                delay_ms: None,
            },
            // Only allow direct key input. Other strings would replace the phone clipboard.
            "type" if direct_text(&self.text) => Action::TypeText {
                text: self.text.clone(),
                clear: false,
                press_return: false,
                delay_ms: None,
            },
            _ => return Err(INVALID),
        };
        Ok((action, start))
    }
}
fn direct_text(text: &str) -> bool {
    (1..=128).contains(&text.len())
        && text
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b' ' | b'.' | b'-' | b'/'))
}

// The fresh key, policy and session are private to the host. A tool call
// cannot supply an authority, a snapshot hash or an operation identifier.
struct Session {
    device: IphoneExecutor,
    engine: Engine<IphoneExecutor>,
    key: SigningKey,
    id: String,
    expires: Instant,
    frame: Option<IphoneScreen>,
    generation: u32,
}
impl Session {
    fn sign(&self, action: Action, target: TargetRef) -> Result<ActionRequest> {
        let remaining = self
            .expires
            .checked_duration_since(Instant::now())
            .ok_or(STALE)?;
        let deadline = now() + remaining.as_millis().min(15_000) as i64;
        let op = Uuid::new_v4().to_string();
        let mut request = ActionRequest {
            protocol_version: PROTOCOL_VERSION,
            action_version: PROTOCOL_VERSION,
            target_version: PROTOCOL_VERSION,
            verification_version: PROTOCOL_VERSION,
            operation_id: op.clone(),
            subject: "owner".into(),
            session_id: self.id.clone(),
            authority: SignedAuthority {
                grant: AuthorityGrant {
                    protocol_version: PROTOCOL_VERSION,
                    issuer: "scubadive".into(),
                    key_id: "local".into(),
                    operation_id: op,
                    subject: "owner".into(),
                    session_id: self.id.clone(),
                    risk: SafetyClass::External,
                    expires_at_ms: deadline,
                    policy_generation: "1".into(),
                    action_hash: String::new(),
                },
                signature: String::new(),
            },
            action,
            target,
            interaction_mode: InteractionMode::Interactive,
            deadline_at_ms: deadline,
            verification: VerificationPolicy::None,
            safety: SafetyClass::External,
        };
        request.authority.grant.action_hash =
            normalized_action_hash(&request).map_err(|_| INVALID)?;
        let bytes = canonical_authority_bytes(&request.authority.grant).map_err(|_| INVALID)?;
        request.authority.signature = hex::encode(self.key.sign(&bytes).to_bytes());
        Ok(request)
    }

    fn perform(&mut self, req: Request) -> Result<()> {
        if Instant::now() >= self.expires {
            return Err("iPhone authorization expired.");
        }
        let token = CancellationToken::default();
        let previous = self.frame.take();
        if req.action == "observe" {
            if req.frame_id != 0 {
                return Err(INVALID);
            }
        } else {
            if req.frame_id != self.generation {
                return Err(STALE);
            }
            let frame = previous.ok_or(STALE)?;
            let (action, target) = if req.action == "launch" {
                let apps = self
                    .device
                    .launch_catalog(&token, now() + 5000)
                    .map_err(|_| "Cannot read iPhone app names.")?;
                let name = resolve(&apps, &req.text)?.to_owned();
                (
                    Action::Application {
                        operation: ApplicationOperation::Launch,
                        name,
                    },
                    TargetRef::None,
                )
            } else {
                req.input(|x, y| frame.target(x, y).map_err(|_| INVALID))?
            };
            let request = self.sign(action, target)?;
            let report = self.engine.execute(&request, &token).map_err(|_| UNKNOWN)?;
            match report.acknowledgements.last().map(|ack| &ack.state) {
                Some(AckState::Terminal { terminal }) => match terminal.as_ref() {
                    Terminal::Succeeded { .. } => (),
                    Terminal::CancelledBeforeEffect | Terminal::ExpiredBeforeEffect => {
                        return Err(STALE);
                    }
                    Terminal::Rejected { .. } => {
                        return Err(
                            "iPhone rejected the action. Inspect the phone before continuing.",
                        );
                    }
                    _ => return Err(UNKNOWN),
                },
                _ => return Err(UNKNOWN),
            }
            std::thread::sleep(Duration::from_millis(if req.action == "launch" {
                650
            } else {
                240
            }));
        }
        let screen = self
            .device
            .observe_screen(&token, now() + 10_000)
            .map_err(|_| {
                if req.action == "observe" {
                    "iPhone capture unavailable."
                } else {
                    UNKNOWN
                }
            })?;
        if screen.png().len() > 16 * 1024 * 1024 {
            return Err(UNKNOWN);
        }
        self.generation = self.generation.checked_add(1).ok_or(STALE)?;
        send(json!({"frame_id":self.generation,"png":STANDARD.encode(screen.png())}))?;
        self.frame = Some(screen);
        Ok(())
    }
}

fn run() -> Result<()> {
    let mut input = std::io::stdin().lock();
    let setup: Setup = read(&mut input, 100_000)?.ok_or(INVALID)?;
    if !local(setup.endpoint) {
        return Err("Use a local iPhone address and RemotePairing port.");
    }
    let record = STANDARD.decode(setup.pairing).map_err(|_| INVALID)?;
    let config = IphoneConfig::computer_assisted(setup.endpoint, &record)
        .map_err(|_| "Select the device-pinned Praefectus pairing file.")?;
    let device = IphoneExecutor::connect(config)
        .map_err(|_| "Check iPhone pairing, developer services and the RemotePairing address.")?;
    let capabilities = device.capabilities().map_err(|_| INVALID)?;
    if !device.session().native_capture
        || !capabilities.supported_actions.iter().any(|a| a == "click")
    {
        return Err("This iPhone does not offer both screen capture and input.");
    }
    let dir = tempfile::tempdir().map_err(|_| INVALID)?;
    let mut seed = [0u8; 32];
    getrandom::fill(&mut seed).map_err(|_| INVALID)?;
    let key = SigningKey::from_bytes(&seed);
    let verifier = Ed25519AuthorityVerifier::new([(
        "scubadive".into(),
        "local".into(),
        "1".into(),
        key.verifying_key(),
    )])
    .map_err(|_| INVALID)?;
    let engine = Engine::new(
        device.clone(),
        dir.path().join("operations.jsonl"),
        verifier,
    );
    let mut session = Session {
        device,
        engine,
        key,
        id: Uuid::new_v4().to_string(),
        expires: Instant::now() + Duration::from_secs(900),
        frame: None,
        generation: 0,
    };
    send(json!({"ready":true}))?;
    while let Some(req) = read(&mut input, 16384)? {
        session.perform(req)?
    }
    Ok(())
}

fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    if std::io::stdin().is_terminal() || std::env::args_os().len() != 1 {
        return;
    }
    if let Err(message) = run() {
        let _ = send(json!({"error":message}));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn local_endpoints_only() {
        for addr in ["127.0.0.1:2345", "192.168.10.1:23", "[fd00::7]:555"] {
            assert!(local(addr.parse().unwrap()));
        }
        for addr in [
            "192.168.10.1:0",
            "0.0.0.0:123",
            "8.8.8.8:53",
            "[2001:4860::1]:123",
        ] {
            assert!(!local(addr.parse().unwrap()));
        }
    }
    #[test]
    fn exact_unique_apps() {
        let mut apps = std::collections::BTreeMap::from([("app.one".into(), "Example".into())]);
        assert_eq!(resolve(&apps, "example"), Ok("app.one"));
        assert!(resolve(&apps, "amp").is_err());
        apps.insert("app.two".into(), "Example".into());
        assert!(resolve(&apps, "Example").is_err());
        assert_eq!(resolve(&apps, "app.two"), Ok("app.two"));
    }
    #[test]
    fn strict_input() {
        assert!(read::<Setup>(&mut &b"{}\n"[..], 2).is_err());
        assert!(
            read::<Setup>(
                &mut &br#"{"endpoint":"[::1]:1234","pairing":"abc"}"#[..],
                1024
            )
            .is_err()
        );
        let mut req = Request {
            action: "type".into(),
            frame_id: 1,
            x: 0,
            y: 0,
            end_x: 0,
            end_y: 0,
            text: "Example 1-2".into(),
        };
        let point = |_, _| Ok(TargetRef::None);
        assert!(req.input(point).is_ok());
        for text in ["", "cmd\n", "🎉", &"a".repeat(129)] {
            req.text = text.into();
            assert!(req.input(point).is_err());
        }
        req.text.clear();
        req.action = "swipe".into();
        assert!(req.input(point).is_err());
        req.end_x = 4;
        assert!(req.input(point).is_ok());
        req.action = "tap".into();
        assert!(req.input(point).is_err());
    }
}
