//! Summaries with llama.cpp: start llama-server only for this job (localhost, random port), send the
//! transcript, then shut it down so nothing stays in memory. Long transcripts are summarised in
//! parts first, then combined. Mirrors scribe/src/llm.rs on Windows.

use std::fs;
use std::io::{ErrorKind, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use crate::{catalog, scribe};

const SYSTEM: &str = "You summarise transcripts of meetings, calls and videos recorded on the user's Mac. \
Lines are labelled with the speaker: 'You' is the user (their microphone); 'Speaker N' are other voices heard through the Mac. \
Write concise, factual Markdown with these sections: \
'## Summary' (3-6 sentences), '## Key points' (bullets), '## Decisions' (bullets, or 'None'), \
'## Action items' (bullets with the owner when it is clear, or 'None'). \
Only use what is in the transcript; do not invent names or details. Reply in the transcript's language.";

const CHUNK_CHARS: usize = 60_000; // ~15-20k tokens per part
const CANCELLED: &str = "Summary cancelled";

const MODEL: &str = "qwen3.5-4b";

#[cfg(target_arch = "aarch64")]
const ENGINE_FILE: catalog::File = catalog::File {
    url: "https://github.com/ggml-org/llama.cpp/releases/download/b12317/llama-b12317-bin-macos-arm64.tar.gz",
    sha256: Some("ac453373fa09110df9edab032a00936dd834f85421c5333cb3a1ff9cbdc410ea"),
    unpack: true,
};
#[cfg(not(target_arch = "aarch64"))]
const ENGINE_FILE: catalog::File = catalog::File {
    url: "https://github.com/ggml-org/llama.cpp/releases/download/b12317/llama-b12317-bin-macos-x64.tar.gz",
    sha256: Some("0b2bb073bdf5bbe4e49587dc7665c2e0fe2c30b550313aadfae9eb1fffad4f32"),
    unpack: true,
};

const ENGINE: catalog::Model = catalog::Model {
    id: "llama.cpp-b12317", // the version is in the name, so a newer pin downloads afresh
    kind: catalog::Kind::Engine,
    name: "llama.cpp (summary engine)",
    about: "runs the summary model, only while needed",
    size_mb: 40,
    marker: "llama-server",
    files: &[ENGINE_FILE],
};

fn needed() -> [&'static catalog::Model; 2] {
    [&ENGINE, catalog::find(MODEL).expect("summary model is in the catalog")]
}

pub fn installed(models: &Path) -> bool {
    needed().iter().all(|m| models.join(m.id).join(m.marker).exists())
}

/// Summarise a transcript.md into summary.md beside it. Downloads what is missing (once).
/// `say` gets progress text and, while downloading, how far along it is (0 to 1).
pub fn summarise(models: &Path, transcript: &Path, cancel: &AtomicBool, say: &dyn Fn(String, Option<f32>)) -> Result<PathBuf, String> {
    let text = fs::read_to_string(transcript).map_err(|e| format!("Cannot read the transcript: {e}"))?;
    if !has_speech(&text) {
        return Err("Nothing was said, so there is nothing to summarise.".into());
    }
    for m in needed() {
        scribe::install(m, models, cancel, &|e| match e {
            scribe::Ev::Download(name, mb, total) => say(scribe::downloading(&name, mb, total), Some((mb as f32 / total.max(1) as f32).min(1.0))),
            scribe::Ev::Status(s) => say(s, None),
            _ => {}
        })
        .map_err(|e| if cancel.load(Ordering::Relaxed) { CANCELLED.into() } else { e.replace("press record again", "press Summarise again") })?;
    }
    say("Summarising on this Mac…".into(), None);
    let model = models.join(MODEL).join(needed()[1].marker);
    let summary = run(&models.join(ENGINE.id).join(ENGINE.marker), &model, &text, cancel, say)?;
    // write beside, then swap: never a half-written summary
    let done = transcript.with_file_name("summary.md");
    let tmp = transcript.with_file_name("summary.tmp");
    fs::write(&tmp, summary + "\n").and_then(|_| fs::rename(&tmp, &done)).map_err(|e| format!("Cannot save the summary: {e}"))?;
    Ok(done)
}

fn has_speech(transcript: &str) -> bool {
    transcript.lines().any(|l| l.starts_with("**["))
}

/// Parts of at most `max` bytes, cut between lines (a longer single line stays whole).
fn split(text: &str, max: usize) -> Vec<String> {
    if text.len() <= max {
        return vec![text.to_string()];
    }
    let mut parts = Vec::new();
    let mut cur = String::new();
    for line in text.lines() {
        if cur.len() + line.len() + 1 > max && !cur.is_empty() {
            parts.push(std::mem::take(&mut cur));
        }
        cur.push_str(line);
        cur.push('\n');
    }
    parts.push(cur);
    parts
}

fn run(exe: &Path, gguf: &Path, transcript: &str, cancel: &AtomicBool, say: &dyn Fn(String, Option<f32>)) -> Result<String, String> {
    let tokens_needed = transcript.len().min(CHUNK_CHARS) / 3 + 3_000;
    let server = Llama::start(exe, gguf, tokens_needed.clamp(8_192, 32_768), cancel)?;
    let parts = split(transcript, CHUNK_CHARS);
    if parts.len() == 1 {
        return server.chat(&format!("Transcript:\n\n{transcript}"), cancel);
    }
    // map-reduce for very long recordings
    let mut notes = String::new();
    for (i, p) in parts.iter().enumerate() {
        say(format!("Summarising part {} of {}…", i + 1, parts.len()), None);
        notes += &format!("### Part {}\n{}\n\n", i + 1, server.chat(&format!("Transcript:\n\n{p}"), cancel)?);
    }
    say("Combining the parts…".into(), None);
    server.chat(&format!("These are summaries of consecutive parts of one long recording. Merge them into one summary.\n\n{notes}"), cancel)
}

/// Runs the command given as arguments and stops it when our end of the pipe closes. The system
/// closes that pipe however we die, so the server can never be left holding the memory.
/// A server busy generating ignores the polite request, hence the `kill -9` after 2 s.
const GUARD: &str = r#"exec 3<&0
"$@" 3<&- & s=$!
{ cat <&3; kill $s; n=0; while kill -0 $s && [ $n -lt 10 ]; do sleep 0.2; n=$((n+1)); done; kill -9 $s; } >/dev/null 2>&1 &
wait $s"#;

/// The guard shell. It exits when the server does.
struct Server(Child);

impl Server {
    fn spawn(server: &mut Command) -> Result<Server, String> {
        let mut guard = Command::new("/bin/sh");
        guard.args(["-c", GUARD, "sh"]).arg(server.get_program()).args(server.get_args());
        for (k, v) in server.get_envs() {
            if let Some(v) = v {
                guard.env(k, v);
            }
        }
        let child = guard.stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null()).spawn();
        child.map(Server).map_err(|e| format!("Could not start the summary engine: {e}"))
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        drop(self.0.stdin.take()); // the guard now stops the server, within about 2 s
        let _ = self.0.wait();
    }
}

struct Llama {
    port: u16,
    key: String,
    _server: Server,
}

/// A one-off password, so web pages and other accounts cannot use the server while it runs.
fn random_key() -> Result<String, String> {
    let mut b = [0u8; 24];
    fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut b)).map_err(|e| e.to_string())?;
    Ok(b.iter().map(|b| format!("{b:02x}")).collect())
}

impl Llama {
    fn start(exe: &Path, gguf: &Path, ctx: usize, cancel: &AtomicBool) -> Result<Llama, String> {
        let port = TcpListener::bind("127.0.0.1:0").and_then(|l| l.local_addr()).map_err(|e| e.to_string())?.port();
        let key = random_key()?;
        let mut c = Command::new(exe);
        c.arg("-m").arg(gguf).args(["-c", &ctx.to_string(), "--host", "127.0.0.1", "--port", &port.to_string(), "--jinja", "-np", "1"]);
        c.env("LLAMA_API_KEY", &key); // in the environment: arguments are visible to everyone
        let mut server = Server::spawn(&mut c)?;
        let t = Instant::now();
        while t.elapsed() < Duration::from_secs(180) {
            if cancel.load(Ordering::Relaxed) {
                return Err(CANCELLED.into());
            }
            if !matches!(server.0.try_wait(), Ok(None)) {
                return Err("The summary engine stopped while starting. This Mac may be short of memory.".into());
            }
            if http(port, "GET", "/health", &key, "", cancel, Duration::from_secs(5)).is_ok_and(|(code, _)| code == 200) {
                return Ok(Llama { port, key, _server: server });
            }
            std::thread::sleep(Duration::from_millis(400));
        }
        Err("The summary model did not start within 3 minutes".into())
    }

    fn chat(&self, user: &str, cancel: &AtomicBool) -> Result<String, String> {
        let body = serde_json::json!({
            "messages": [
                {"role": "system", "content": SYSTEM},
                {"role": "user", "content": user}
            ],
            "temperature": 0.3,
            "max_tokens": 1500,
            "chat_template_kwargs": {"enable_thinking": false}
        });
        let (code, resp) = http(self.port, "POST", "/v1/chat/completions", &self.key, &body.to_string(), cancel, Duration::from_secs(900))?;
        answer(code, &resp)
    }
}

fn answer(code: u16, body: &str) -> Result<String, String> {
    if code != 200 {
        return Err(format!("The summary engine returned {code}: {}", body.chars().take(300).collect::<String>()));
    }
    let v: serde_json::Value = serde_json::from_str(body).map_err(|e| format!("Unreadable answer from the summary engine: {e}"))?;
    let text = v["choices"][0]["message"]["content"].as_str().unwrap_or_default();
    // drop any reasoning block a model emits despite enable_thinking=false
    let text = text.rsplit("</think>").next().unwrap_or(text).trim();
    if text.is_empty() {
        return Err("The summary came back empty. Please try again.".into());
    }
    Ok(text.to_string())
}

/// Minimal client for the local server. HTTP/1.0, so the reply is never chunked and ends when the
/// connection closes. Reads wake often enough to notice a cancel; hanging up also stops the model.
fn http(port: u16, method: &str, path: &str, key: &str, body: &str, cancel: &AtomicBool, limit: Duration) -> Result<(u16, String), String> {
    let lost = |e: std::io::Error| format!("Lost contact with the summary engine: {e}");
    let mut s = TcpStream::connect(("127.0.0.1", port)).map_err(lost)?;
    s.set_read_timeout(Some(Duration::from_millis(250))).map_err(lost)?;
    s.set_write_timeout(Some(Duration::from_secs(30))).map_err(lost)?;
    let req = format!("{method} {path} HTTP/1.0\r\nHost: 127.0.0.1\r\nAuthorization: Bearer {key}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
    s.write_all(req.as_bytes()).map_err(lost)?;
    let began = Instant::now();
    let (mut raw, mut buf) = (Vec::new(), [0u8; 16 * 1024]);
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err(CANCELLED.into());
        }
        if began.elapsed() > limit {
            return Err("The summary took too long and was stopped".into());
        }
        match s.read(&mut buf) {
            Ok(0) => return response(&raw),
            Ok(n) => raw.extend_from_slice(&buf[..n]),
            Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted) => {}
            Err(e) => return Err(lost(e)),
        }
    }
}

fn response(raw: &[u8]) -> Result<(u16, String), String> {
    let raw = String::from_utf8_lossy(raw);
    let (head, body) = raw.split_once("\r\n\r\n").ok_or("The summary engine sent a broken reply")?;
    let code = head.split_whitespace().nth(1).and_then(|c| c.parse().ok()).unwrap_or(0);
    Ok((code, body.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_transcripts_split_on_line_boundaries() {
        let text = "aaaa\nbbbb\ncccc\n";
        assert_eq!(split(text, 100), vec![text.to_string()]);
        assert_eq!(split(text, 10), vec!["aaaa\nbbbb\n".to_string(), "cccc\n".to_string()]);
        assert_eq!(split("a-very-long-line\nb", 4), vec!["a-very-long-line\n".to_string(), "b\n".to_string()]);
    }

    #[test]
    fn replies_are_parsed_and_reasoning_dropped() {
        assert_eq!(response(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi").unwrap(), (200, "hi".to_string()));
        assert!(response(b"HTTP/1.1 200 OK\r\n").is_err());
        let body = r###"{"choices":[{"message":{"content":"<think>hm</think>\n## Summary\nOk "}}]}"###;
        assert_eq!(answer(200, body).unwrap(), "## Summary\nOk");
        assert!(answer(500, "boom").unwrap_err().contains("500"));
        assert!(answer(200, r#"{"choices":[{"message":{"content":""}}]}"#).is_err());
    }

    #[test]
    fn nothing_said_is_not_summarised() {
        assert!(!has_speech("# Transcript\n\nNothing was said.\n"));
        assert!(has_speech("# Transcript\n\n**[00:01] You:** hello\n\n"));
    }

    #[cfg(unix)]
    fn running(marker: &str) -> bool {
        Command::new("/usr/bin/pgrep").args(["-f", marker]).stdout(Stdio::null()).status().unwrap().success()
    }

    #[cfg(unix)]
    fn soon(mut what: impl FnMut() -> bool) -> bool {
        (0..100).any(|_| {
            std::thread::sleep(Duration::from_millis(50));
            what()
        })
    }

    /// The pipe closing is all that happens when our process dies, even by kill -9.
    #[cfg(unix)]
    #[test]
    fn the_server_dies_when_the_pipe_closes() {
        let mut server = Server::spawn(Command::new("/bin/sleep").arg("61.731")).unwrap();
        assert!(soon(|| running("^/bin/sleep 61.731")));
        drop(server.0.stdin.take());
        assert!(soon(|| !running("^/bin/sleep 61.731")));
        assert!(soon(|| server.0.try_wait().unwrap().is_some()));
    }

    #[cfg(unix)]
    #[test]
    fn a_server_that_ignores_term_is_still_killed_and_an_early_exit_is_seen() {
        let stubborn = Server::spawn(Command::new("/bin/sh").args(["-c", "trap '' TERM; while :; do sleep 0.1; done # rp-stubborn"])).unwrap();
        assert!(soon(|| running("rp-stubborn$")));
        drop(stubborn);
        assert!(soon(|| !running("rp-stubborn$")));
        let mut gone = Server::spawn(&mut Command::new("/usr/bin/false")).unwrap();
        assert!(soon(|| gone.0.try_wait().unwrap().is_some()));
    }
}
