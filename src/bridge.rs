use crate::audio::{self, Sink};
use anyhow::{Context, Result, ensure};
use std::{
    io::{BufRead, BufReader, Write},
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver},
    time::Duration,
};

struct Bridge {
    child: Child,
    replies: Receiver<String>,
    device: Box<dyn Sink>,
}

pub fn open(target: &str, menu: bool) -> Result<Box<dyn Sink>> {
    if !matches!(target, "mac" | "skydive") {
        return audio::open(target);
    }
    let bridge = std::env::current_exe()?.with_file_name("ScubadiveBridge");
    let mut cmd = Command::new(&bridge);
    #[cfg(target_os = "macos")]
    let device = {
        // Resolve once, pin both sides to that virtual device for every turn.
        let selected = Command::new(&bridge).arg("--audio-uid").output()?;
        ensure!(
            selected.status.success(),
            "Install Scubadive Mic or BlackHole 2ch"
        );
        let uid = String::from_utf8(selected.stdout)?.trim().to_owned();
        cmd.env("SCUBADIVE_AUDIO_UID", &uid);
        Box::new(audio::apple::Microphone::open(uid)?)
    };
    #[cfg(not(target_os = "macos"))]
    let device = audio::open("mac")?;
    if target == "mac" {
        cmd.arg("--guard-only");
    } else if menu {
        cmd.arg("--phone-control");
    }
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .context("compile ScubadiveBridge beside the Rust binary first")?;
    let out = child.stdout.take().unwrap();
    let (tx, replies) = mpsc::channel();
    std::thread::spawn(move || {
        for line in BufReader::new(out).lines().map_while(Result::ok) {
            if tx.send(line).is_err() {
                break;
            }
        }
    });
    Ok(Box::new(Bridge {
        child,
        replies,
        device,
    }))
}

impl Bridge {
    fn command(&mut self, command: &str) -> Result<String> {
        writeln!(
            self.child.stdin.as_mut().context("bridge unavailable")?,
            "{command}"
        )?;
        // A failed voice start may need to verify the rollback as well.
        let seconds = if command == "start" { 10 } else { 6 };
        Ok(self.replies.recv_timeout(Duration::from_secs(seconds))?)
    }
}
impl Sink for Bridge {
    fn control(&mut self, action: audio::AppAction) -> Result<bool> {
        let command = match action {
            audio::AppAction::Open => "open-skydive",
            audio::AppAction::MuteSkydive => "mute-skydive",
            audio::AppAction::Quit => "quit-skydive",
            audio::AppAction::BuiltInInput => "input-mac",
            audio::AppAction::PhoneInput => "input-phone",
        };
        match self.command(command)?.as_str() {
            "requested" => Ok(true),
            "declined" => Ok(false),
            _ => anyhow::bail!("Unexpected response from Mac helper"),
        }
    }
    fn local_input(&mut self, encoded: &str) -> Result<bool> {
        ensure!(
            encoded.len() <= 2048
                && encoded
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"+/=".contains(&b))
        );
        match self.command(&format!("local-input {encoded}"))?.as_str() {
            "requested" => Ok(true),
            "declined" => Ok(false),
            _ => anyhow::bail!("Unexpected response from Mac helper"),
        }
    }
    fn start(&mut self) -> Result<audio::Start> {
        match self.command("start")?.as_str() {
            "ready" => Ok(audio::Start::Ready),
            "busy" => Ok(audio::Start::AlreadyListening),
            "access" => Ok(audio::Start::AccessibilityDenied),
            "input" => Ok(audio::Start::InputUnavailable),
            "connection" => Ok(audio::Start::ConnectionFailed),
            "unavailable" => Ok(audio::Start::LauncherUnavailable),
            _ => anyhow::bail!("Mac did not confirm voice startup"),
        }
    }
    fn write(&mut self, pcm: &[u8]) -> Result<()> {
        self.device.write(pcm)
    }
    fn mute(&mut self) -> Result<()> {
        let stopped = self.device.mute();
        ensure!(self.command("stop")? == "muted", "Mac did not confirm mute");
        stopped
    }
    fn closed(&mut self) -> bool {
        !matches!(self.replies.try_recv(), Err(mpsc::TryRecvError::Empty))
    }
}
impl Drop for Bridge {
    fn drop(&mut self) {
        let _ = self.device.mute();
        drop(self.child.stdin.take());
        let _ = self.child.wait();
    }
}
