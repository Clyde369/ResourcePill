//! "Share stats with my Mac": a read-only answer on the home network for ResourcePill on a Mac.
//! Off by default. Only GET /stats, only from private addresses, only with the pairing code.
//! Nothing can be changed through it; it answers with numbers and drive names, nothing else.

use std::io::{Read, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use windows::Win32::Security::Cryptography::{BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom};
use windows::Win32::Storage::FileSystem::{GetDiskFreeSpaceExW, GetDriveTypeW, GetLogicalDrives, GetVolumeInformationW};
use windows::Win32::System::SystemInformation::{GetTickCount64, GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows::core::PCWSTR;

use crate::stats::{self, Shared};

pub const PORT: u16 = 47_123;
static ENABLED: AtomicBool = AtomicBool::new(false);
static CODE: Mutex<String> = Mutex::new(String::new());
/// When the Mac last asked (ms since boot): the sampler keeps going a while after, even with the pill hidden.
static LAST_ASKED: AtomicU64 = AtomicU64::new(0);

pub fn set(enabled: bool, code: &str) {
    *CODE.lock().unwrap_or_else(|e| e.into_inner()) = code.to_string();
    ENABLED.store(enabled && valid_code(code), Ordering::Relaxed);
}

/// The Mac asked in the last 30 seconds.
pub fn wanted() -> bool {
    ENABLED.load(Ordering::Relaxed) && unsafe { GetTickCount64() }.saturating_sub(LAST_ASKED.load(Ordering::Relaxed)) < 30_000
}

/// 12 characters from an alphabet without look-alikes: about 60 bits. Shown as XXXX-XXXX-XXXX.
pub fn new_code() -> String {
    const ABC: &[u8] = b"23456789ABCDEFGHJKMNPQRSTUVWXYZ";
    let mut raw = [0u8; 24];
    let _ = unsafe { BCryptGenRandom(None, &mut raw, BCRYPT_USE_SYSTEM_PREFERRED_RNG) };
    let chars: String = raw.iter().filter(|&&b| b < 248).take(12).map(|&b| ABC[b as usize % 31] as char).collect();
    format!("{}-{}-{}", &chars[0..4], &chars[4..8], &chars[8..12])
}

pub fn valid_code(c: &str) -> bool {
    c.len() == 14 && c.bytes().enumerate().all(|(i, b)| if i == 4 || i == 9 { b == b'-' } else { b.is_ascii_uppercase() || b.is_ascii_digit() })
}

/// The listener lives only while sharing is on.
pub fn start(shared: Arc<Shared>) {
    std::thread::spawn(move || {
        loop {
            if !ENABLED.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_secs(1));
                continue;
            }
            let Ok(listener) = TcpListener::bind(("0.0.0.0", PORT)) else {
                std::thread::sleep(Duration::from_secs(10));
                continue;
            };
            let _ = listener.set_nonblocking(true);
            while ENABLED.load(Ordering::Relaxed) {
                match listener.accept() {
                    Ok((s, peer)) => {
                        // one at a time: a wrong code costs a second, so guessing is hopeless
                        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| serve(s, peer.ip(), &shared)));
                    }
                    Err(_) => std::thread::sleep(Duration::from_millis(150)),
                }
            }
        }
    });
}

pub fn private(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => v.is_private() || v.is_link_local() || v.is_loopback(),
        IpAddr::V6(v) => v.is_loopback() || (v.segments()[0] & 0xfe00) == 0xfc00 || (v.segments()[0] & 0xffc0) == 0xfe80 || v.to_ipv4_mapped().is_some_and(|m| m.is_private()),
    }
}

fn serve(mut s: TcpStream, ip: IpAddr, shared: &Shared) {
    if !private(ip) {
        return;
    }
    let _ = s.set_nonblocking(false);
    let _ = s.set_read_timeout(Some(Duration::from_secs(2)));
    let _ = s.set_write_timeout(Some(Duration::from_secs(2)));
    let mut buf = Vec::with_capacity(1024);
    let mut chunk = [0u8; 1024];
    let began = Instant::now();
    while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
        match s.read(&mut chunk) {
            Ok(0) | Err(_) => return,
            Ok(n) => buf.extend_from_slice(&chunk[..n]),
        }
        if buf.len() > 4096 || began.elapsed() > Duration::from_secs(3) {
            return;
        }
    }
    let code = CODE.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let reply = match check(&String::from_utf8_lossy(&buf), &code) {
        Ok(()) => {
            LAST_ASKED.store(unsafe { GetTickCount64() }, Ordering::Relaxed);
            let snap = shared.snap.lock().unwrap_or_else(|e| e.into_inner()).clone();
            response("200 OK", &body(&snap))
        }
        Err(status) => {
            if status.starts_with("401") {
                std::thread::sleep(Duration::from_secs(1));
            }
            response(status, "{}")
        }
    };
    let _ = s.write_all(reply.as_bytes());
}

/// Only `GET /stats` with `Authorization: Bearer <code>`.
pub fn check(request: &str, code: &str) -> Result<(), &'static str> {
    let mut lines = request.split("\r\n");
    let first = lines.next().unwrap_or("");
    let mut p = first.split(' ');
    if p.next() != Some("GET") || p.next() != Some("/stats") {
        return Err("404 Not Found");
    }
    let given = lines.filter_map(|l| l.split_once(':')).find(|(k, _)| k.trim().eq_ignore_ascii_case("authorization")).map(|(_, v)| v.trim()).and_then(|v| v.strip_prefix("Bearer ")).unwrap_or("");
    if valid_code(code) && same(given.trim().as_bytes(), code.as_bytes()) { Ok(()) } else { Err("401 Unauthorized") }
}

fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |d, (x, y)| d | (x ^ y)) == 0
}

fn response(status: &str, body: &str) -> String {
    format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
}

fn body(s: &stats::Snap) -> String {
    let mut m = MEMORYSTATUSEX { dwLength: size_of::<MEMORYSTATUSEX>() as u32, ..Default::default() };
    let _ = unsafe { GlobalMemoryStatusEx(&mut m) };
    let used = m.ullTotalPhys.saturating_sub(m.ullAvailPhys);
    let t = |v: Option<f64>| v.map_or(serde_json::Value::Null, |x| serde_json::json!((x * 10.0).round() / 10.0));
    serde_json::json!({
        "host": std::env::var("COMPUTERNAME").unwrap_or_default(),
        "version": env!("CARGO_PKG_VERSION"),
        "ready": s.ready,
        "uptime": unsafe { GetTickCount64() } / 1000,
        "cpu": { "use": s.frac[stats::CPU], "temp": t(s.temp[stats::CPU]), "detail": s.detail[stats::CPU] },
        "gpu": { "use": s.frac[stats::GPU], "temp": t(s.temp[stats::GPU]), "detail": s.detail[stats::GPU], "vram": s.vram_used as u64 },
        "ram": { "use": s.frac[stats::RAM], "used": used, "total": m.ullTotalPhys },
        "disk": { "use": s.frac[stats::DISK], "detail": s.detail[stats::DISK] },
        "disks": s.disks.iter().map(|d| serde_json::json!({ "name": d.0, "use": d.1, "temp": t(d.2) })).collect::<Vec<_>>(),
        "volumes": volumes().into_iter().map(|(l, label, used, total)| serde_json::json!({ "letter": l, "label": label, "used": used, "total": total })).collect::<Vec<_>>(),
        "net": { "down": s.down, "up": s.up },
    })
    .to_string()
}

/// Fixed drives with a letter: C:, D:, … and how full each is.
fn volumes() -> Vec<(String, String, u64, u64)> {
    let mask = unsafe { GetLogicalDrives() };
    (0..26u8)
        .filter(|i| mask & (1 << i) != 0)
        .filter_map(|i| {
            let root: Vec<u16> = format!("{}:\\", (b'A' + i) as char).encode_utf16().chain([0]).collect();
            let p = PCWSTR(root.as_ptr());
            if unsafe { GetDriveTypeW(p) } != 3 {
                return None; // fixed drives only: no CD, network or USB sticks
            }
            let (mut free, mut total) = (0u64, 0u64);
            unsafe { GetDiskFreeSpaceExW(p, None, Some(&mut total), Some(&mut free)) }.ok()?;
            let mut name = [0u16; 64];
            let _ = unsafe { GetVolumeInformationW(p, Some(&mut name), None, None, None, None) };
            let label = String::from_utf16_lossy(&name[..name.iter().position(|&c| c == 0).unwrap_or(0)]);
            Some((format!("{}:", (b'A' + i) as char), label, total.saturating_sub(free), total))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_the_right_request() {
        let code = "ABCD-2345-WXYZ";
        assert!(valid_code(code) && !valid_code("abcd-2345-wxyz") && !valid_code("") && !valid_code("ABCD2345WXYZ"));
        assert_eq!(check("GET /stats HTTP/1.1\r\nAuthorization: Bearer ABCD-2345-WXYZ\r\n\r\n", code), Ok(()));
        assert_eq!(check("GET /stats HTTP/1.1\r\nauthorization:  Bearer ABCD-2345-WXYZ \r\n\r\n", code), Ok(()));
        assert!(check("GET /stats HTTP/1.1\r\nAuthorization: Bearer ABCD-2345-WXYA\r\n\r\n", code).is_err());
        assert!(check("GET /stats HTTP/1.1\r\n\r\n", code).is_err());
        assert!(check("POST /stats HTTP/1.1\r\nAuthorization: Bearer ABCD-2345-WXYZ\r\n\r\n", code).is_err());
        assert!(check("GET /../etc HTTP/1.1\r\nAuthorization: Bearer ABCD-2345-WXYZ\r\n\r\n", code).is_err());
        assert!(check("GET /stats HTTP/1.1\r\nAuthorization: Bearer \r\n\r\n", "").is_err()); // no code set: nothing opens
    }
    #[test]
    fn home_network_only() {
        for ok in ["192.168.0.9", "10.1.2.3", "172.16.5.5", "127.0.0.1", "fe80::1", "fd00::5"] {
            assert!(private(ok.parse().unwrap()), "{ok}");
        }
        for no in ["8.8.8.8", "100.64.0.1", "2001:4860::8888", "172.32.0.1"] {
            assert!(!private(no.parse().unwrap()), "{no}");
        }
    }
    #[test]
    fn codes() {
        let a = new_code();
        assert!(valid_code(&a), "{a}");
        assert_ne!(a, new_code());
    }
}
