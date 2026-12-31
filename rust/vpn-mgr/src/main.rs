use std::env;
use std::fs;
use std::path::Path;
use std::process::{Command, Stdio};

/// Pure-Rust OpenWrt VPN management plugin backend (std-only, no C dependencies).
/// - et-render: renders EasyTier TOML strictly limited to quic:// and wss:// schemes
/// - zt ...: status / peers / join / leave wrapper for ZeroTier One control CLI
const VERSION: &str = env!("CARGO_PKG_VERSION");

fn toml_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' | '\r' => out.push(' '),
            c if (c as u32) < 0x20 => {}
            c => out.push(c),
        }
    }
    out
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 16);
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn is_quic_or_wss(uri: &str) -> bool {
    let u = uri.trim();
    if u.is_empty() || u.chars().any(char::is_whitespace) {
        return false;
    }
    let lower = u.to_ascii_lowercase();
    lower.starts_with("quic://") || lower.starts_with("wss://")
}

fn next_value(it: &mut impl Iterator<Item = String>, flag: &str) -> Result<String, String> {
    it.next().ok_or_else(|| format!("missing value for {flag}"))
}

fn cmd_et_render(args: Vec<String>) -> Result<(), String> {
    let mut it = args.into_iter();
    let mut out_path: Option<String> = None;
    let mut net_name = String::new();
    let mut net_secret = String::new();
    let mut ipv4 = String::new();
    let mut dhcp = false;
    let mut peers: Vec<String> = Vec::new();
    let mut listeners: Vec<String> = Vec::new();

    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--out" => out_path = Some(next_value(&mut it, "--out")?),
            "--net-name" => net_name = next_value(&mut it, "--net-name")?,
            "--net-secret" => net_secret = next_value(&mut it, "--net-secret")?,
            "--ipv4" => ipv4 = next_value(&mut it, "--ipv4")?,
            "--dhcp" => dhcp = next_value(&mut it, "--dhcp")? == "1",
            "--peer" => peers.push(next_value(&mut it, "--peer")?),
            "--listener" => listeners.push(next_value(&mut it, "--listener")?),
            other => return Err(format!("unknown et-render argument: {other}")),
        }
    }

    let out_path = out_path.ok_or("et-render requires --out <file>")?;

    let mut dropped = 0usize;
    let mut clean_peers: Vec<String> = Vec::new();
    for p in peers {
        if is_quic_or_wss(&p) {
            clean_peers.push(p.trim().to_string());
        } else {
            eprintln!("rust-vpn-mgr: dropping non-quic/wss peer: {p}");
            dropped += 1;
        }
    }

    let mut clean_listeners: Vec<String> = Vec::new();
    for l in listeners {
        if is_quic_or_wss(&l) {
            clean_listeners.push(l.trim().to_string());
        } else {
            eprintln!("rust-vpn-mgr: dropping non-quic/wss listener: {l}");
            dropped += 1;
        }
    }
    // Never emit an empty/missing listener list that could trigger EasyTier's default TCP/UDP listeners.
    if clean_listeners.is_empty() {
        clean_listeners.push("quic://0.0.0.0:11012".to_string());
        eprintln!("rust-vpn-mgr: no valid quic/wss listeners provided; using default quic://0.0.0.0:11012");
    }

    let mut toml = String::new();
    toml.push_str("instance_name = \"default\"\n");
    if !dhcp && !ipv4.trim().is_empty() {
        toml.push_str(&format!("ipv4 = \"{}\"\n", toml_escape(ipv4.trim())));
    }
    if dhcp {
        toml.push_str("dhcp = true\n");
    }
    toml.push_str("listeners = [");
    for (i, l) in clean_listeners.iter().enumerate() {
        if i > 0 {
            toml.push_str(", ");
        }
        toml.push_str(&format!("\"{}\"", toml_escape(l)));
    }
    toml.push_str("]\n\n[network_identity]\n");
    toml.push_str(&format!("network_name = \"{}\"\n", toml_escape(&net_name)));
    toml.push_str(&format!("network_secret = \"{}\"\n", toml_escape(&net_secret)));
    for p in &clean_peers {
        toml.push_str(&format!("\n[[peer]]\nuri = \"{}\"\n", toml_escape(p)));
    }

    let path = Path::new(&out_path);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("create_dir_all failed: {e}"))?;
    }
    fs::write(path, toml.as_bytes()).map_err(|e| format!("write {out_path} failed: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
    }

    println!(
        "{{\"path\":\"{}\",\"listeners\":{},\"peers\":{},\"dropped\":{}}}",
        json_escape(&out_path),
        clean_listeners.len(),
        clean_peers.len(),
        dropped
    );
    Ok(())
}

fn run_cmd(prog: &str, args: &[&str]) -> (i32, String, String) {
    match Command::new(prog).args(args).stdin(Stdio::null()).output() {
        Ok(out) => (
            out.status.code().unwrap_or(-1),
            String::from_utf8_lossy(&out.stdout).trim().to_string(),
            String::from_utf8_lossy(&out.stderr).trim().to_string(),
        ),
        Err(e) => (-1, String::new(), e.to_string()),
    }
}

fn zt_cli_bin() -> String {
    env::var("ZEROTIER_CLI").unwrap_or_else(|_| "/usr/bin/zerotier-cli".to_string())
}

fn cmd_zt(args: Vec<String>) -> Result<(), String> {
    let sub = args.first().map(String::as_str).unwrap_or("status");
    let cli = zt_cli_bin();
    let cli_ref = cli.as_str();

    match sub {
        "status" => {
            let (icode, iout, ierr) = run_cmd(cli_ref, &["-j", "info"]);
            let info_json = if icode == 0 && iout.starts_with('{') {
                iout
            } else {
                let (_, plain, _) = run_cmd(cli_ref, &["info"]);
                let body = if plain.is_empty() { ierr } else { plain };
                format!("{{\"error\":\"zerotier-cli info unavailable\",\"detail\":\"{}\"}}", json_escape(&body))
            };
            let (ncode, nout, nerr) = run_cmd(cli_ref, &["-j", "listnetworks"]);
            let net_json = if ncode == 0 && nout.starts_with('[') {
                nout
            } else {
                format!("{{\"error\":\"zerotier-cli listnetworks unavailable\",\"detail\":\"{}\"}}", json_escape(&nerr))
            };
            println!("{{\"info\":{},\"networks\":{}}}", info_json, net_json);
            Ok(())
        }
        "peers" => {
            let (code, out, err) = run_cmd(cli_ref, &["listpeers"]);
            let body: String = if err.is_empty() { out } else if out.is_empty() { err } else { format!("{out}\n{err}") };
            println!("{{\"code\":{},\"output\":\"{}\"}}", code, json_escape(&body));
            Ok(())
        }
        "join" | "leave" => {
            let id = args.get(1).ok_or("zt join/leave requires <16-hex-network-id>")?.trim();
            if id.len() != 16 || !id.chars().all(|c| c.is_ascii_hexdigit()) {
                return Err("ZeroTier Network ID must be exactly 16 hexadecimal characters".to_string());
            }
            let (code, out, err) = run_cmd(cli_ref, &[sub, id]);
            println!("{{\"code\":{},\"output\":\"{}\"}}", code, json_escape(&format!("{out} {err}")));
            if code == 0 {
                Ok(())
            } else {
                Err(format!("zerotier-cli {sub} failed with exit code {code}"))
            }
        }
        other => Err(format!("unknown zt subcommand: {other}")),
    }
}

fn print_usage() {
    eprintln!("usage: rust-vpn-mgr <et-render|zt> ...");
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let first: String = args.first().cloned().unwrap_or_default();
    if first == "--version" || first == "-V" {
        println!("rust-vpn-mgr {VERSION} (std-only pure Rust OpenWrt plugin)");
        return;
    }
    let rest: Vec<String> = args.into_iter().skip(1).collect();
    let result = match first.as_str() {
        "et-render" => cmd_et_render(rest),
        "zt" => cmd_zt(rest),
        _ => {
            print_usage();
            Err(format!("unknown command: {first}"))
        }
    };
    if let Err(e) = result {
        eprintln!("rust-vpn-mgr error: {e}");
        std::process::exit(1);
    }
}
