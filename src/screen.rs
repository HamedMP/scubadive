use anyhow::{Context, Result, ensure};
use axum::http::StatusCode;
use std::{io::BufRead, path::Path, process::Stdio, sync::Arc};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::{Child, Command},
    sync::{Mutex, watch},
    time::{Duration, Instant, timeout},
};

// The menu owns consent. A fresh worker is bound to the primary display
// for each grant. Revocation interrupts a pending capture without waiting
// for its response or holding the microphone session lock.
#[derive(Clone)]
pub struct Sharing {
    grant: watch::Sender<Option<Arc<Mutex<Screen>>>>,
    // Invalidates permission requests still waiting on the macOS picker.
    revision: Arc<std::sync::Mutex<u64>>,
}

fn helper() -> Result<std::path::PathBuf> {
    Ok(std::env::current_exe()?.with_file_name("ScubadiveScreen"))
}

impl Sharing {
    pub fn new(enabled: bool) -> Result<Self> {
        let grant = Self {
            grant: watch::channel(None).0,
            revision: Arc::default(),
        };
        if enabled {
            grant.start(&helper()?)?;
        }
        Ok(grant)
    }

    pub fn enabled(&self) -> bool {
        self.grant.borrow().is_some()
    }

    fn start(&self, path: &Path) -> Result<()> {
        let screen = Screen::new(path)?;
        self.grant.send_replace(Some(Arc::new(Mutex::new(screen))));
        Ok(())
    }

    pub(crate) fn stop(&self) {
        let mut revision = self.revision.lock().unwrap();
        *revision += 1;
        self.grant.send_replace(None);
    }

    // Only the parent menu's private stdin pipe can grant access. The
    // approval reader has already consumed and verified the six digits.
    pub fn listen(
        &self,
        session: Arc<std::sync::Mutex<crate::session::Session>>,
        allow_screen: bool,
    ) {
        let (tx, mut rx) = tokio::sync::mpsc::channel::<String>(1);
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines().map_while(Result::ok) {
                if tx.blocking_send(line).is_err() {
                    break;
                }
            }
        });
        let sharing = self.clone();
        let executable = helper();
        tokio::spawn(async move {
            while let Some(line) = rx.recv().await {
                match line.as_str() {
                    _ if line.starts_with("local-input ") => {
                        let ok = session
                            .lock()
                            .unwrap()
                            .local_input(&line["local-input ".len()..]);
                        eprintln!(
                            "SCUBA {}",
                            if ok { "input-changed" } else { "input-denied" }
                        );
                    }
                    "audio-pause" | "audio-resume" => {
                        let pause = line == "audio-pause";
                        let mut state = session.lock().unwrap();
                        state.set_paused(pause);
                        if !state.ended {
                            eprintln!(
                                "SCUBA {}",
                                if pause {
                                    "audio-paused"
                                } else {
                                    "audio-resumed"
                                }
                            );
                        }
                    }
                    "screen-on" if allow_screen => {
                        let Ok(path) = &executable else {
                            eprintln!("SCUBA screen-denied");
                            continue;
                        };
                        if sharing.request(path).await.is_err() {
                            eprintln!("SCUBA screen-denied");
                            continue;
                        }
                        eprintln!("SCUBA screen-on");
                    }
                    "screen-off" => {
                        sharing.stop();
                        eprintln!("SCUBA screen-off");
                    }
                    _ => {}
                }
            }
            sharing.stop();
        });
    }

    pub(crate) async fn request(&self, path: &Path) -> Result<()> {
        if self.enabled() {
            return Ok(());
        }
        let revision = *self.revision.lock().unwrap();
        let mut check = Command::new(path)
            .arg("--request-access")
            .stdin(Stdio::null())
            .kill_on_drop(true)
            .spawn()?;
        ensure!(
            timeout(Duration::from_secs(60), check.wait())
                .await??
                .success(),
            "Screen Recording permission required"
        );
        let current = self.revision.lock().unwrap();
        ensure!(*current == revision, "Screen request canceled");
        self.start(path)
    }

    pub async fn frame(&self) -> Result<Vec<u8>, StatusCode> {
        let mut grant = self.grant.subscribe();
        let screen = grant
            .borrow_and_update()
            .clone()
            .ok_or(StatusCode::FORBIDDEN)?;
        let mut worker = screen
            .try_lock()
            .map_err(|_| StatusCode::TOO_MANY_REQUESTS)?;
        tokio::select! {
            biased;
            _ = grant.changed() => Err(StatusCode::FORBIDDEN),
            result = worker.frame() => {
                if grant.has_changed().unwrap_or(true) {
                    return Err(StatusCode::FORBIDDEN);
                }
                result.map_err(|_| StatusCode::SERVICE_UNAVAILABLE)
            }
        }
    }
}

struct Screen {
    worker: Option<Child>,
    last: Option<Instant>,
}

impl Screen {
    fn new(path: &Path) -> Result<Self> {
        let worker = Command::new(path)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .kill_on_drop(true)
            .spawn()?;
        Ok(Self {
            worker: Some(worker),
            last: None,
        })
    }
    pub async fn frame(&mut self) -> Result<Vec<u8>> {
        ensure!(
            self.last
                .is_none_or(|t| t.elapsed() >= Duration::from_millis(100)),
            "request too fast"
        );
        self.last = Some(Instant::now());
        // Drop the worker on cancellation or protocol errors. Never send a
        // partially consumed frame to a later request.
        let mut child = self.worker.take().context("screen has stopped")?;
        let image = timeout(Duration::from_secs(5), async {
            child.stdin.as_mut().unwrap().write_all(b"frame\n").await?;
            let pipe = child.stdout.as_mut().unwrap();
            let size = pipe.read_u32().await? as usize;
            ensure!((1..=2097152).contains(&size), "bad frame");
            let mut image = vec![0; size];
            pipe.read_exact(&mut image).await?;
            Ok::<_, anyhow::Error>(image)
        })
        .await??;
        self.worker = Some(child);
        Ok(image)
    }
}
