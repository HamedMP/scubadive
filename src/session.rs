use crate::audio::Sink;
use axum::http::StatusCode;
use std::time::{Duration, Instant};
use subtle::ConstantTimeEq;

pub const FRAME: usize = 3840;
const TEST_FRAMES: usize = 63; // Five seconds at 80 ms per frame.
struct VoiceTest {
    started: Instant,
    pcm: Vec<u8>,
}

const GAP: Duration = Duration::from_millis(1500);

pub struct Session {
    invite: String,
    key: Option<String>,
    deadline: Instant,
    turn: u64,
    seq: u64,
    last_audio: Option<Instant>,
    sink: Box<dyn Sink>,
    pub ended: bool,
    paused: bool,
    test_output: Option<std::sync::mpsc::SyncSender<Vec<u8>>>,
    recording: Option<VoiceTest>,
}

pub fn token() -> String {
    rand::random::<[u8; 32]>()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

fn matches(secret: &str, supplied: &str) -> bool {
    bool::from(secret.as_bytes().ct_eq(supplied.as_bytes()))
}

impl Session {
    pub fn new(sink: Box<dyn Sink>) -> Self {
        Self {
            invite: token(),
            key: None,
            deadline: Instant::now() + Duration::from_secs(120),
            turn: 0,
            seq: 0,
            last_audio: None,
            sink,
            ended: false,
            paused: false,
            test_output: None,
            recording: None,
        }
    }
    /// Only the parent menu can supply an approved key on a new private pipe.
    /// Never restore an invitation, a live turn, or a screen grant.
    pub fn restore(&mut self, key: String) -> anyhow::Result<()> {
        anyhow::ensure!(
            !self.ended
                && self.key.is_none()
                && self.turn == 0
                && key.len() == 64
                && key
                    .bytes()
                    .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c)),
            "Invalid saved phone"
        );
        self.invite.clear();
        self.key = Some(key);
        Ok(())
    }
    pub fn set_code(&mut self, code: &str) {
        self.invite = ring::digest::digest(&ring::digest::SHA256, code.as_bytes())
            .as_ref()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
    }
    pub fn invite(&self) -> &str {
        &self.invite
    }
    pub fn pair(&mut self, auth: &str) -> Option<String> {
        if self.ended
            || self.key.is_some()
            || Instant::now() >= self.deadline
            || !matches(&self.invite, auth)
        {
            return None;
        }
        self.invite.clear();
        let key = token();
        self.key = Some(key.clone());
        Some(key)
    }
    pub fn approved_key(&self) -> anyhow::Result<&str> {
        self.key
            .as_deref()
            .ok_or_else(|| anyhow::anyhow!("No saved phone"))
    }
    pub fn recognizes(&self, auth: &str) -> bool {
        self.key.as_ref().is_some_and(|k| matches(k, auth))
    }
    pub fn authorized(&self, auth: &str) -> bool {
        !self.ended && self.recognizes(auth)
    }
    pub fn tick(&mut self) {
        if self.sink.closed() || (self.key.is_none() && Instant::now() >= self.deadline) {
            self.ended = true;
        }
        if self.last_audio.is_some_and(|t| t.elapsed() >= GAP)
            || self
                .recording
                .as_ref()
                .is_some_and(|test| test.started.elapsed() > Duration::from_secs(7))
        {
            self.mute(self.turn);
        }
    }
    pub fn mute(&mut self, turn: u64) {
        if turn < self.turn {
            return;
        }
        self.turn = turn;
        if let Some(recording) = self.recording.take() {
            self.last_audio = None;
            if !recording.pcm.is_empty()
                && let Some(output) = &self.test_output
            {
                let _ = output.try_send(recording.pcm);
            }
            return;
        }
        if self.last_audio.take().is_some()
            && let Err(e) = self.sink.mute()
        {
            eprintln!("Cannot mute audio device: {e:#}");
            self.ended = true;
        }
    }
    // Controlled only by the Mac menu over the private stdin pipe.
    pub fn set_paused(&mut self, paused: bool) {
        self.paused = paused;
        if paused {
            self.mute(self.turn);
        }
    }
    pub fn enable_tests(&mut self, output: std::sync::mpsc::SyncSender<Vec<u8>>) {
        self.test_output = Some(output);
    }
    pub fn supports_tests(&self) -> bool {
        self.test_output.is_some()
    }

    // Test turns are isolated from the real device and never start Skydive.
    pub fn start_test(&mut self, turn: u64) -> StatusCode {
        if !self.supports_tests() {
            return StatusCode::FORBIDDEN;
        }
        if turn <= self.turn {
            return StatusCode::CONFLICT;
        }
        self.mute(turn);
        if self.ended {
            return StatusCode::SERVICE_UNAVAILABLE;
        }
        if self.paused {
            return StatusCode::LOCKED;
        }
        self.seq = 0;
        self.last_audio = Some(Instant::now());
        self.recording = Some(VoiceTest {
            started: Instant::now(),
            pcm: Vec::new(),
        });
        StatusCode::NO_CONTENT
    }
    pub fn start(&mut self, turn: u64) -> StatusCode {
        if turn <= self.turn {
            return StatusCode::CONFLICT;
        }
        self.mute(turn);
        if self.ended {
            return StatusCode::SERVICE_UNAVAILABLE;
        }
        if self.paused {
            return StatusCode::LOCKED;
        }
        match self.sink.start() {
            Ok(crate::audio::Start::Ready) => (),
            Ok(crate::audio::Start::LauncherUnavailable) => return StatusCode::FAILED_DEPENDENCY,
            Ok(crate::audio::Start::AccessibilityDenied) => return StatusCode::FORBIDDEN,
            Ok(crate::audio::Start::InputUnavailable) => return StatusCode::UNPROCESSABLE_ENTITY,
            Ok(crate::audio::Start::ConnectionFailed) => return StatusCode::BAD_GATEWAY,
            Ok(crate::audio::Start::AlreadyListening) => return StatusCode::PRECONDITION_FAILED,
            Err(e) => {
                eprintln!("Cannot start microphone: {e:#}");
                self.ended = true;
                return StatusCode::SERVICE_UNAVAILABLE;
            }
        }
        self.seq = 0;
        self.last_audio = Some(Instant::now());
        StatusCode::NO_CONTENT
    }
    pub fn write(&mut self, turn: u64, seq: u64, pcm: &[u8]) -> StatusCode {
        self.tick();
        if self.ended {
            return StatusCode::UNAUTHORIZED;
        }
        if pcm.len() != FRAME || turn == 0 || seq == 0 {
            return StatusCode::BAD_REQUEST;
        }
        if turn != self.turn || self.last_audio.is_none() || seq == self.seq {
            return StatusCode::CONFLICT;
        }
        if seq < self.seq {
            // A newer upload overtook this one. Do not play old sound.
            return StatusCode::ACCEPTED;
        }
        if let Some(recording) = &mut self.recording {
            // Keep gaps audible instead of joining syllables across late packets.
            if seq > TEST_FRAMES as u64 {
                return StatusCode::ACCEPTED;
            }
            recording.pcm.resize((seq as usize - 1) * FRAME, 0);
            recording.pcm.extend_from_slice(pcm);
        } else if let Err(e) = self.sink.write(pcm) {
            eprintln!("Audio output failed: {e:#}");
            self.ended = true;
            return StatusCode::SERVICE_UNAVAILABLE;
        }
        self.seq = seq;
        self.last_audio = Some(Instant::now());
        StatusCode::NO_CONTENT
    }
    // A device UID is only accepted on the local menu's private pipe.
    pub fn local_input(&mut self, encoded: &str) -> bool {
        self.mute(self.turn);
        if self.ended {
            return false;
        }
        self.sink.local_input(encoded).unwrap_or_else(|_| {
            self.ended = true;
            false
        })
    }
    pub fn mute_skydive(&mut self, turn: u64) -> StatusCode {
        if turn <= self.turn {
            return StatusCode::CONFLICT;
        }
        self.mute(turn);
        self.control(crate::audio::AppAction::MuteSkydive)
    }
    pub fn control(&mut self, action: crate::audio::AppAction) -> StatusCode {
        // A phone can send commands before its mute request arrives.
        self.mute(self.turn);
        if self.ended {
            return StatusCode::SERVICE_UNAVAILABLE;
        }
        if self.paused
            && matches!(
                action,
                crate::audio::AppAction::PhoneInput | crate::audio::AppAction::BuiltInInput
            )
        {
            return StatusCode::LOCKED;
        }
        match self.sink.control(action) {
            Ok(true) => StatusCode::NO_CONTENT,
            Ok(false) => StatusCode::CONFLICT,
            Err(_) => {
                self.ended = true;
                StatusCode::SERVICE_UNAVAILABLE
            }
        }
    }
    // Fence late uploads without invalidating the credential. A delayed
    // disconnect from a previous connection must not stop a newer turn.
    pub fn disconnect(&mut self, turn: u64) -> bool {
        if turn < self.turn {
            return false;
        }
        self.discard_test();
        self.mute(turn);
        true
    }
    fn discard_test(&mut self) {
        if self.recording.take().is_some() {
            self.last_audio = None;
        }
    }
    pub fn revoke(&mut self) {
        self.key = None;
        self.end();
    }
    pub fn end(&mut self) {
        self.discard_test();
        self.mute(self.turn);
        self.ended = true;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn test_recording_is_bounded_and_never_plays_to_the_sink() {
        struct NoPlayback;
        impl Sink for NoPlayback {
            fn start(&mut self) -> anyhow::Result<crate::audio::Start> {
                panic!("started real voice");
            }
            fn write(&mut self, _: &[u8]) -> anyhow::Result<()> {
                panic!("played test voice");
            }
            fn mute(&mut self) -> anyhow::Result<()> {
                panic!("touched real device");
            }
        }
        let mut s = Session::new(Box::new(NoPlayback));
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        assert_eq!(s.start_test(1), 403);
        s.enable_tests(tx);
        assert_eq!(s.start_test(1), 204);
        assert_eq!(s.write(1, 1, &[3; FRAME]), 204);
        assert_eq!(s.write(1, 3, &[7; FRAME]), 204);
        assert_eq!(s.write(1, 2, &[9; FRAME]), 202);
        assert_eq!(s.write(1, u64::MAX, &[9; FRAME]), 202);
        s.mute(1);
        assert_eq!(
            rx.try_recv().unwrap(),
            [[3; FRAME], [0; FRAME], [7; FRAME]].concat()
        );
        assert_eq!(s.write(1, 4, &[8; FRAME]), 409);
        assert_eq!(s.start_test(1), 409);
        s.set_paused(true);
        assert_eq!(s.start_test(2), 423);
        assert!(rx.try_recv().is_err());
    }
    #[test]
    fn only_completed_tests_are_available_for_playback() {
        let mut s = Session::new(crate::audio::open("test").unwrap());
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        s.enable_tests(tx);
        assert_eq!(s.start(1), 204);
        assert_eq!(s.write(1, 1, &[1; FRAME]), 204);
        s.mute(1);
        assert!(rx.try_recv().is_err());

        assert_eq!(s.start_test(2), 204);
        assert_eq!(s.write(2, 1, &[2; FRAME]), 204);
        assert!(s.disconnect(3));
        assert!(rx.try_recv().is_err());

        assert_eq!(s.start_test(4), 204);
        assert_eq!(s.write(4, TEST_FRAMES as u64, &[4; FRAME]), 204);
        assert_eq!(s.write(4, TEST_FRAMES as u64 + 1, &[5; FRAME]), 202);
        s.mute(4);
        assert_eq!(rx.try_recv().unwrap().len(), TEST_FRAMES * FRAME);

        assert_eq!(s.start_test(5), 204);
        assert_eq!(s.write(5, 1, &[5; FRAME]), 204);
        s.revoke();
        assert!(rx.try_recv().is_err());
    }
    #[test]
    fn local_pause_mutes_and_fences_old_audio_without_revoking_trust() {
        let mut s = Session::new(crate::audio::open("test").unwrap());
        let key = s.pair(&s.invite.clone()).unwrap();
        assert_eq!(s.start(1), 204);
        s.set_paused(true);
        assert!(s.authorized(&key));
        assert_eq!(s.write(1, 1, &[0; FRAME]), 409);
        assert_eq!(s.start(2), 423);
        for action in [
            crate::audio::AppAction::BuiltInInput,
            crate::audio::AppAction::PhoneInput,
        ] {
            assert_eq!(s.control(action), 423);
        }
        s.set_paused(false);
        assert_eq!(s.start(2), 409);
        assert_eq!(s.start(3), 204);
        s.revoke();
        assert!(!s.recognizes(&key));
    }
    #[test]
    fn restored_session_is_exclusive_and_starts_muted() {
        let mut s = Session::new(crate::audio::open("test").unwrap());
        let invite = s.invite.clone();
        let key = token();
        for bad in [
            "".to_string(),
            "a".repeat(63),
            "G".repeat(64),
            "0".repeat(65),
        ] {
            assert!(s.restore(bad).is_err());
        }
        s.restore(key.clone()).unwrap();
        assert!(s.restore(token()).is_err());
        assert!(s.pair(&invite).is_none());
        assert!(s.pair(&key).is_none());
        assert!(!s.authorized(&invite));
        assert!(s.authorized(&key));
        assert_eq!(s.write(1, 1, &[0; FRAME]), 409);
        assert_eq!(s.start(2), 204);
        s.end();
        assert!(!s.authorized(&key));
        assert!(s.restore(key).is_err());
    }
    #[test]
    fn unavailable_launcher_keeps_pairing_and_requires_fresh_turn() {
        use crate::audio::Start;
        struct Launcher(bool);
        impl Sink for Launcher {
            fn start(&mut self) -> anyhow::Result<Start> {
                if std::mem::replace(&mut self.0, true) {
                    Ok(Start::Ready)
                } else {
                    Ok(Start::LauncherUnavailable)
                }
            }
            fn write(&mut self, _: &[u8]) -> anyhow::Result<()> {
                Ok(())
            }
            fn mute(&mut self) -> anyhow::Result<()> {
                Ok(())
            }
        }
        let mut s = Session::new(Box::new(Launcher(false)));
        let key = s.pair(&s.invite.clone()).unwrap();
        assert_eq!(s.start(1), 424);
        assert!(s.authorized(&key));
        assert_eq!(s.write(1, 1, &[0; FRAME]), 409);
        assert_eq!(s.start(1), 409);
        assert_eq!(s.start(2), 204);
        assert_eq!(s.write(2, 1, &[0; FRAME]), 204);
    }
    #[test]
    fn only_unused_invites_expire() {
        let mut s = Session::new(crate::audio::open("test").unwrap());
        let invite = s.invite.clone();
        assert!(s.pair("bad").is_none());
        let key = s.pair(&invite).unwrap();
        assert!(s.pair(&invite).is_none());
        assert!(!s.authorized(&invite));
        assert!(s.authorized(&key));
        s.deadline = Instant::now();
        s.tick();
        assert!(s.authorized(&key));
        s.end();
        assert!(!s.authorized(&key));
        let mut s = Session::new(crate::audio::open("test").unwrap());
        s.deadline = Instant::now();
        assert!(s.pair(&s.invite.clone()).is_none());
        s.tick();
        assert!(s.ended);
    }
    #[test]
    fn delayed_audio_cannot_reopen_muted_turn() {
        let mut s = Session::new(crate::audio::open("test").unwrap());
        let frame = [0; FRAME];
        assert_eq!(s.write(1, 1, &frame), 409);
        assert_eq!(s.start(1), 204);
        assert_eq!(s.write(1, 1, &frame), 204);
        assert_eq!(s.write(1, 1, &frame), 409);
        s.last_audio = Some(Instant::now() - GAP);
        assert_eq!(s.write(1, 2, &frame), 409);
        s.mute(2);
        assert_eq!(s.write(2, 1, &frame), 409);
        assert_eq!(s.start(2), 409);
        assert_eq!(s.start(3), 204);
        assert_eq!(s.write(3, 1, &frame), 204);
        s.mute(2);
        assert_eq!(s.write(3, 3, &frame), 204);
        assert_eq!(s.write(3, 2, &frame), 202);
        s.end();
        assert_eq!(s.write(4, 1, &frame), 401);
    }
}
