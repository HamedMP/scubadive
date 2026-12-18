//! Each write is 80 ms of signed little-endian 24 kHz mono PCM.
use anyhow::{Result, bail, ensure};
use std::io::Write;

const FRAME: usize = 24_000 * 2 * 80 / 1000;

pub enum Start {
    Ready,
    LauncherUnavailable,
    AlreadyListening,
    AccessibilityDenied,
    InputUnavailable,
    ConnectionFailed,
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum AppAction {
    Open,
    Quit,
    BuiltInInput,
    PhoneInput,
    MuteSkydive,
}

pub trait Sink: Send {
    fn control(&mut self, _action: AppAction) -> Result<bool> {
        Ok(false)
    }
    fn local_input(&mut self, _encoded: &str) -> Result<bool> {
        Ok(false)
    }
    fn start(&mut self) -> Result<Start> {
        Ok(Start::Ready)
    }
    fn closed(&mut self) -> bool {
        false
    }
    fn write(&mut self, pcm: &[u8]) -> Result<()>;
    fn mute(&mut self) -> Result<()>;
}

pub fn open(target: &str) -> Result<Box<dyn Sink>> {
    match target {
        #[cfg(target_os = "linux")]
        "linux" => Ok(Box::new(pulse::Microphone::open()?)),
        "stdout" => Ok(Box::new(Output(Some(std::io::stdout())))),
        "test" => Ok(Box::new(Output(None))),
        _ => bail!(
            "unsupported audio target {target:?} on {}",
            std::env::consts::OS
        ),
    }
}

// Use poll before writing a frame to a blocking pipe. A stalled consumer
// should fail this turn instead of delaying mute behind old speech.
#[cfg(unix)]
fn writable(fd: &impl std::os::fd::AsRawFd) -> Result<()> {
    let mut event = libc::pollfd {
        fd: fd.as_raw_fd(),
        events: libc::POLLOUT,
        revents: 0,
    };
    // SAFETY: event references one initialized pollfd for the entire call.
    let ready = unsafe { libc::poll(&mut event, 1, 25) };
    ensure!(
        ready > 0 && event.revents == libc::POLLOUT,
        "audio output stalled or closed"
    );
    Ok(())
}

struct Output(Option<std::io::Stdout>);

impl Sink for Output {
    fn write(&mut self, pcm: &[u8]) -> Result<()> {
        ensure!(pcm.len() == FRAME, "invalid audio frame");
        if let Some(output) = &mut self.0 {
            #[cfg(unix)]
            writable(output)?;
            output.write_all(pcm)?;
            output.flush()?;
        }
        Ok(())
    }

    fn mute(&mut self) -> Result<()> {
        Ok(())
    }
}

#[cfg(target_os = "linux")]
mod pulse {
    use super::*;
    use anyhow::Context;
    use std::process::{Child, Command, Stdio};

    struct Module(u32);

    impl Module {
        fn load(args: &[&str]) -> Result<Self> {
            let out = Command::new("pactl")
                .arg("load-module")
                .args(args)
                .output()
                .context("install pulseaudio-utils for pactl and pacat")?;
            ensure!(
                out.status.success(),
                "loading {} failed: {}",
                args[0],
                String::from_utf8_lossy(&out.stderr)
            );
            Ok(Self(std::str::from_utf8(&out.stdout)?.trim().parse()?))
        }
    }

    impl Drop for Module {
        fn drop(&mut self) {
            let status = Command::new("pactl")
                .arg("unload-module")
                .arg(self.0.to_string())
                .stdout(Stdio::null())
                .status();
            if !status.is_ok_and(|s| s.success()) {
                eprintln!("Could not unload PulseAudio module {}", self.0);
            }
        }
    }

    pub(super) struct Microphone {
        playback: Option<Child>,
        name: String,
        // Field drop order matters. Remove the source before its master.
        _source: Module,
        _sink: Module,
    }

    impl Microphone {
        pub(super) fn open() -> Result<Self> {
            ensure!(
                Command::new("pacat")
                    .arg("--version")
                    .output()
                    .context("install pulseaudio-utils for pactl and pacat")?
                    .status
                    .success(),
                "pacat unavailable"
            );
            let name = format!("scubadive_{}", std::process::id());
            let sink = Module::load(&[
                "module-null-sink",
                &format!("sink_name={name}"),
                "sink_properties=device.description=Scubadive-Bridge",
                "rate=24000",
                "channels=1",
                "channel_map=mono",
            ])?;
            let source = Module::load(&[
                "module-remap-source",
                &format!("source_name={name}_mic"),
                &format!("master={name}.monitor"),
                "source_properties=device.description=Scubadive",
                "rate=24000",
                "channels=1",
                "channel_map=mono",
                "master_channel_map=mono",
            ])?;
            Ok(Self {
                playback: None,
                name,
                _source: source,
                _sink: sink,
            })
        }

        fn send(&mut self, pcm: &[u8]) -> Result<()> {
            if self.playback.is_none() {
                let child = Command::new("pacat")
                    .args([
                        "--playback",
                        "--raw",
                        "--rate=24000",
                        "--format=s16le",
                        "--channels=1",
                        "--latency-msec=100",
                        "--process-time-msec=20",
                        "--device",
                        &self.name,
                    ])
                    .stdin(Stdio::piped())
                    .stdout(Stdio::null())
                    .spawn()?;
                self.playback = Some(child);
            }
            let child = self.playback.as_mut().unwrap();
            ensure!(child.try_wait()?.is_none(), "pacat exited");
            let pipe = child.stdin.as_mut().context("missing pacat stdin")?;
            // 3840 bytes fits Linux PIPE_BUF. Prevent a stalled reader
            // accumulating multiple frames even if the kernel pipe is large.
            use std::os::fd::AsRawFd;
            let mut pending = 0i32;
            // SAFETY: FIONREAD stores one int, pipe is alive during the call.
            let status = unsafe { libc::ioctl(pipe.as_raw_fd(), libc::FIONREAD, &mut pending) };
            ensure!(
                status == 0 && pending <= FRAME as i32,
                "pacat is falling behind"
            );
            writable(pipe)?;
            pipe.write_all(pcm)?;
            Ok(())
        }
    }

    impl Sink for Microphone {
        fn write(&mut self, pcm: &[u8]) -> Result<()> {
            ensure!(pcm.len() == FRAME, "invalid audio frame");
            if let Err(e) = self.send(pcm) {
                self.mute()?;
                return Err(e);
            }
            Ok(())
        }

        fn mute(&mut self) -> Result<()> {
            if let Some(mut child) = self.playback.take() {
                // Closing stdin alone would drain queued samples.
                let _ = child.kill();
                child.wait()?;
            }
            Ok(())
        }
    }

    impl Drop for Microphone {
        fn drop(&mut self) {
            let _ = self.mute();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_invalid_frames_and_reuses_after_mute() {
        let mut output = open("test").unwrap();
        assert!(output.write(&[0; FRAME - 1]).is_err());
        assert!(output.write(&[0; FRAME + 1]).is_err());
        output.write(&[0; FRAME]).unwrap();
        output.mute().unwrap();
        output.mute().unwrap();
        output.write(&[10; FRAME]).unwrap();
    }

    #[test]
    fn never_falls_back_to_default_device() {
        assert!(open("default").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn stalled_output_times_out() {
        use std::os::fd::AsRawFd;
        let (_reader, mut output) = std::io::pipe().unwrap();
        // SAFETY: this test owns both ends of a private pipe.
        assert_eq!(
            unsafe { libc::fcntl(output.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) },
            0
        );
        let err = loop {
            if let Err(e) = output.write_all(&[0; FRAME]) {
                break e;
            }
        };
        assert_eq!(err.kind(), std::io::ErrorKind::WouldBlock);
        assert!(writable(&output).is_err());
    }
}

// Minimal AudioToolbox binding. Bind an explicit virtual mic UID *before*
// enqueueing any audio. Device errors must never redirect to speakers.
#[cfg(target_os = "macos")]
pub(crate) mod apple {
    use super::*;
    use anyhow::Context;
    use std::{
        ffi::{c_char, c_void},
        ptr::{null, null_mut},
        sync::atomic::{AtomicBool, Ordering},
    };

    type Handle = *mut c_void;
    #[repr(C)]
    struct Format {
        rate: f64,
        format: u32,
        flags: u32,
        packet_bytes: u32,
        packet_frames: u32,
        frame_bytes: u32,
        channels: u32,
        bits: u32,
        reserved: u32,
    }

    // Only the leading members of AudioQueueBuffer are accessed.
    #[repr(C)]
    struct Buffer {
        capacity: u32,
        data: *mut u8,
        size: u32,
        user: Handle,
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFStringCreateWithCString(
            allocator: Handle,
            value: *const c_char,
            encoding: u32,
        ) -> Handle;
        fn CFRelease(value: Handle);
    }

    #[link(name = "AudioToolbox", kind = "framework")]
    unsafe extern "C" {
        fn AudioQueueNewOutput(
            format: *const Format,
            callback: unsafe extern "C" fn(Handle, Handle, *mut Buffer),
            data: Handle,
            run_loop: Handle,
            mode: Handle,
            flags: u32,
            out: *mut Handle,
        ) -> i32;
        fn AudioQueueSetProperty(
            queue: Handle,
            property: u32,
            value: *const Handle,
            size: u32,
        ) -> i32;
        fn AudioQueueAllocateBuffer(queue: Handle, size: u32, buffer: *mut *mut Buffer) -> i32;
        fn AudioQueueEnqueueBuffer(
            queue: Handle,
            buffer: *mut Buffer,
            count: u32,
            descriptions: *const c_void,
        ) -> i32;
        fn AudioQueueStart(queue: Handle, when: *const c_void) -> i32;
        fn AudioQueueDispose(queue: Handle, immediately: u8) -> i32;
    }

    fn check(status: i32) -> Result<()> {
        ensure!(status == 0, "AudioQueue OSStatus {status}");
        Ok(())
    }

    unsafe extern "C" fn returned(_: Handle, _: Handle, buffer: *mut Buffer) {
        // SAFETY: user points to a stable per-buffer flag owned by the queue
        // wrapper until synchronous disposal completes. No locks or allocation.
        unsafe { (*(*buffer).user.cast::<AtomicBool>()).store(true, Ordering::Release) }
    }

    struct Queue {
        handle: Handle,
        buffers: [*mut Buffer; 3],
        free: Box<[AtomicBool; 3]>,
        started: bool,
    }

    // SAFETY: exclusive access from the sink. AudioQueue uses its internal
    // threads (no run loop supplied) and communicates via atomic flags only.
    unsafe impl Send for Queue {}

    impl Queue {
        fn new(uid: &str) -> Result<Self> {
            let format = Format {
                rate: 24_000.,
                format: u32::from_be_bytes(*b"lpcm"),
                flags: 4 | 8, // signed integer, packed
                packet_bytes: 2,
                packet_frames: 1,
                frame_bytes: 2,
                channels: 1,
                bits: 16,
                reserved: 0,
            };
            let mut handle = null_mut();
            // SAFETY: pointers reference initialized C-layout storage. AudioQueue
            // owns its buffers. Queue::drop covers partially initialized queues.
            unsafe {
                check(AudioQueueNewOutput(
                    &format,
                    returned,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    0,
                    &mut handle,
                ))?;
                let mut queue = Self {
                    handle,
                    buffers: [null_mut(); 3],
                    free: Box::new(std::array::from_fn(|_| AtomicBool::new(true))),
                    started: false,
                };
                // Never route private speech to the system speakers, even if a
                // stale environment variable names another playback device.
                let device = match uid {
                    "dev.scubadive.mic" => c"dev.scubadive.mic",
                    "BlackHole2ch_UID" => c"BlackHole2ch_UID",
                    _ => anyhow::bail!("Unsupported virtual microphone"),
                };
                let uid = CFStringCreateWithCString(null_mut(), device.as_ptr(), 0x08000100);
                ensure!(!uid.is_null(), "cannot create virtual mic UID");
                let status = AudioQueueSetProperty(
                    handle,
                    u32::from_be_bytes(*b"aqcd"),
                    &uid,
                    size_of::<Handle>() as u32,
                );
                CFRelease(uid);
                check(status).context("check the selected virtual microphone")?;
                for (slot, flag) in queue.buffers.iter_mut().zip(queue.free.iter()) {
                    check(AudioQueueAllocateBuffer(handle, FRAME as u32, slot))?;
                    (**slot).user = std::ptr::from_ref(flag).cast_mut().cast();
                }
                Ok(queue)
            }
        }

        fn send(&mut self, pcm: &[u8]) -> Result<()> {
            let index = self
                .free
                .iter()
                .position(|f| f.swap(false, Ordering::Acquire))
                .context("Virtual mic playback stalled")?;
            let buffer = self.buffers[index];
            // SAFETY: caller validated frame size. Only a fresh or returned
            // buffer is writable, and the callback marks it free after use.
            unsafe {
                ensure!(
                    (*buffer).capacity as usize >= pcm.len(),
                    "short audio buffer"
                );
                std::ptr::copy_nonoverlapping(pcm.as_ptr(), (*buffer).data, pcm.len());
                (*buffer).size = pcm.len() as u32;
                check(AudioQueueEnqueueBuffer(self.handle, buffer, 0, null()))?;
                if !self.started {
                    check(AudioQueueStart(self.handle, null()))?;
                    self.started = true;
                }
            }
            Ok(())
        }

        fn dispose(mut self) -> Result<()> {
            let handle = std::mem::replace(&mut self.handle, null_mut());
            // SAFETY: the queue is exclusively owned and disposed once.
            let status = unsafe { AudioQueueDispose(handle, 1) };
            if status != 0 {
                // A failed disposal cannot guarantee callbacks have stopped.
                std::mem::forget(self);
            }
            check(status)
        }
    }

    impl Drop for Queue {
        fn drop(&mut self) {
            if !self.handle.is_null() {
                // SAFETY: synchronous disposal as above, including setup errors.
                if unsafe { AudioQueueDispose(self.handle, 1) } != 0 {
                    std::mem::forget(std::mem::take(&mut self.free));
                    eprintln!("Failed to dispose virtual mic queue");
                }
            }
        }
    }

    pub(crate) struct Microphone(Option<Queue>, String);
    impl Microphone {
        pub(crate) fn open(uid: String) -> Result<Self> {
            Ok(Self(Some(Queue::new(&uid)?), uid))
        }
    }

    impl Sink for Microphone {
        fn write(&mut self, pcm: &[u8]) -> Result<()> {
            ensure!(pcm.len() == FRAME, "invalid audio frame");
            if self.0.is_none() {
                self.0 = Some(Queue::new(&self.1)?);
            }
            if let Err(e) = self.0.as_mut().unwrap().send(pcm) {
                self.mute()?;
                return Err(e);
            }
            Ok(())
        }
        fn mute(&mut self) -> Result<()> {
            if let Some(queue) = self.0.take() {
                queue.dispose()?;
            }
            Ok(())
        }
    }
}
