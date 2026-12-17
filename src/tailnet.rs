// A foreground Serve session belongs only to this launch. Never reset a
// user's existing routes or bind the microphone server to a LAN interface.
use anyhow::{Context, Result, bail, ensure};
use serde_json::Value;
use std::{
    path::Path,
    process::{Child, Command, Stdio},
    time::Duration,
};

const PORT: u16 = 8443;
pub struct Route(Child);

fn cli() -> Command {
    let mac = "/Applications/Tailscale.app/Contents/MacOS/Tailscale";
    Command::new(if Path::new(mac).exists() {
        mac
    } else {
        "tailscale"
    })
}

fn query(args: &[&str]) -> Result<Value> {
    let result = cli()
        .args(args)
        .stdin(Stdio::null())
        .stderr(Stdio::inherit())
        .output()
        .context("Install Tailscale and sign in on the Mac and phone")?;
    ensure!(result.status.success(), "Tailscale status failed");
    Ok(serde_json::from_slice(&result.stdout)?)
}

fn origin(status: &Value) -> Result<String> {
    ensure!(
        status["BackendState"] == "Running",
        "Connect Tailscale first"
    );
    let host = status["Self"]["DNSName"]
        .as_str()
        .unwrap_or("")
        .trim_end_matches('.');
    ensure!(
        host.ends_with(".ts.net")
            && host
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'),
        "Enable Tailscale MagicDNS and HTTPS for your tailnet"
    );
    Ok(format!("https://{host}:{PORT}"))
}

fn port_used(value: &Value) -> bool {
    match value {
        Value::Object(map) => map
            .iter()
            .any(|(k, v)| k == "8443" || k.ends_with(":8443") || port_used(v)),
        Value::Array(items) => items.iter().any(port_used),
        _ => false,
    }
}

impl Route {
    pub async fn start(local: u16) -> Result<(Self, String)> {
        let url = origin(&query(&["status", "--json"])?)?;
        ensure!(
            !port_used(&query(&["serve", "status", "--json"])?),
            "Tailscale port {PORT} already configured. Use --via with a separate private origin."
        );
        let upstream = format!("http://127.0.0.1:{local}");
        let mut route = Self(
            cli()
                .args(["serve", &format!("--https={PORT}"), &upstream])
                .stdin(Stdio::null())
                .stdout(Stdio::inherit())
                .spawn()?,
        );
        for _ in 0..20 {
            tokio::time::sleep(Duration::from_millis(500)).await;
            if route.exited() {
                bail!("Tailscale Serve stopped before pairing")
            }
            let state = query(&["serve", "status", "--json"])?;
            if state.to_string().contains(&format!("\"{upstream}\"")) {
                return Ok((route, url));
            }
        }
        bail!("Private route unavailable. Check Tailscale Serve and HTTPS permissions, then retry.")
    }
    pub fn exited(&mut self) -> bool {
        !matches!(self.0.try_wait(), Ok(None))
    }
}

impl Drop for Route {
    fn drop(&mut self) {
        if !self.exited() {
            // Foreground Serve drops the route when its client disconnects.
            let _ = self.0.kill();
            let _ = self.0.wait();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn only_a_running_private_origin() {
        let mut state = json!({"BackendState":"Running","Self":{"DNSName":"mac.tail.ts.net."}});
        assert_eq!(origin(&state).unwrap(), "https://mac.tail.ts.net:8443");
        state["BackendState"] = json!("Stopped");
        assert!(origin(&state).is_err());
        state["BackendState"] = json!("Running");
        state["Self"]["DNSName"] = json!("foreign.example");
        assert!(origin(&state).is_err());
    }
    #[test]
    fn existing_services_are_preserved() {
        assert!(port_used(&json!({"Foreground":{"id":{"TCP":{"8443":{}}}}})));
        assert!(port_used(
            &json!({"AllowFunnel":{"mac.tail.ts.net:8443":true}})
        ));
        assert!(!port_used(&json!({"TCP":{"443":{}}})));
    }
}
