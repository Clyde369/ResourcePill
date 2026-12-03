//! The recorder and the summaries without a window, for the SwiftUI notch app. One JSON object per
//! line: commands on stdin, events on stdout. Closing stdin stops, saves and exits.

#[path = "../../src/catalog.rs"]
#[allow(dead_code)] // shared with Windows, which uses more of it
mod catalog;
mod llm;
mod scribe;
#[path = "../../scribe/src/wav.rs"]
mod wav;

use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use scribe::{Ev, Options, Recorder};
use serde_json::{Value, json};

#[derive(Debug, PartialEq)]
enum Cmd {
    Start { audio: bool, accurate: bool, language: String },
    File { path: PathBuf, audio: bool, accurate: bool, language: String },
    Stop,
    Summarise(PathBuf),
    Quit,
}

enum Msg {
    Cmd(Cmd),
    Wake,   // the recorder has news
    Closed, // stdin ended: the app quit or crashed
}

fn yes(v: &Value) -> bool {
    *v == json!(true) || *v == json!("1")
}

fn language(v: &Value) -> String {
    v["language"].as_str().filter(|l| ["af", "en", "auto"].contains(l)).unwrap_or("af").into()
}

fn command(line: &str) -> Option<Cmd> {
    let v: Value = serde_json::from_str(line).ok()?;
    match v["cmd"].as_str()? {
        "start" => Some(Cmd::Start { audio: yes(&v["audio"]), accurate: yes(&v["accurate"]), language: language(&v) }),
        "file" => v["path"].as_str().filter(|p| p.starts_with('/')).map(|p| Cmd::File { path: p.into(), audio: yes(&v["audio"]), accurate: yes(&v["accurate"]), language: language(&v) }),
        "stop" => Some(Cmd::Stop),
        "summarise" => v["path"].as_str().map(|p| Cmd::Summarise(p.into())),
        "quit" => Some(Cmd::Quit),
        _ => None,
    }
}

fn event(e: Ev) -> Value {
    match e {
        Ev::Status(text) => json!({"event": "status", "text": text}),
        Ev::Download(name, mb, total) => json!({"event": "status", "text": scribe::downloading(&name, mb, total), "progress": (mb as f64 / total.max(1) as f64).min(1.0)}),
        Ev::Live => json!({"event": "live"}),
        Ev::Line(who, text) => json!({"event": "line", "who": who, "text": text}),
        Ev::Saved(path) => json!({"event": "saved", "path": path.to_string_lossy()}),
        Ev::Failed(message) => json!({"event": "failed", "message": message}),
    }
}

/// A closed pipe is ignored: the transcript still has to be saved after the app has gone.
fn send(v: Value) {
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{v}").and_then(|_| out.flush());
}

fn send_models() {
    let dir = scribe::models_dir();
    send(json!({"event": "models", "speech": scribe::installed(&dir), "summary": llm::installed(&dir)}));
}

/// One summary at a time, off the main thread.
fn summariser(jobs: mpsc::Receiver<PathBuf>, cancel: Arc<AtomicBool>) -> std::thread::JoinHandle<()> {
    std::thread::spawn(move || {
        for transcript in jobs {
            if cancel.load(Ordering::Relaxed) {
                break;
            }
            let path = transcript.to_string_lossy().into_owned();
            let say = |text: String, progress: Option<f32>| send(json!({"event": "summary", "path": path, "status": text, "progress": progress}));
            match llm::summarise(&scribe::models_dir(), &transcript, &cancel, &say) {
                Ok(file) => send(json!({"event": "summary", "path": path, "summary": file.to_string_lossy()})),
                Err(e) => send(json!({"event": "summary", "path": path, "error": e})),
            }
            send_models();
        }
    })
}

fn main() {
    let (tx, rx) = mpsc::channel();
    let input = tx.clone();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines() {
            let Ok(line) = line else { break };
            if let Some(c) = command(&line) {
                let _ = input.send(Msg::Cmd(c));
            }
        }
        let _ = input.send(Msg::Closed);
    });
    let cancel = Arc::new(AtomicBool::new(false));
    let (jobs, queue) = mpsc::channel();
    let worker = summariser(queue, cancel.clone());
    send_models();

    let mut recorder: Option<Recorder> = None;
    let (mut live, mut quitting) = (false, false);
    let mut metered = Instant::now();
    while !(quitting && recorder.is_none()) {
        let wait = if live { Duration::from_millis(80) } else { Duration::from_millis(500) };
        match rx.recv_timeout(wait) {
            Ok(Msg::Cmd(c @ (Cmd::Start { .. } | Cmd::File { .. }))) if recorder.is_none() && !quitting => {
                let (audio, accurate, language, file) = match c {
                    Cmd::Start { audio, accurate, language } => (audio, accurate, language, None),
                    Cmd::File { path, audio, accurate, language } => (audio, accurate, language, Some(path)),
                    _ => unreachable!(),
                };
                let wake = tx.clone();
                // for tests only: a wav file instead of the microphone and the Mac's sound,
                // and another folder instead of the user's Documents
                let options = Options {
                    test_wav: std::env::var_os("RP_TEST_WAV").map(PathBuf::from),
                    audio,
                    accurate,
                    language,
                    file,
                    recordings: std::env::var_os("RP_RECORDINGS").map(PathBuf::from),
                    denied: "No sound to record: allow this app under System Settings → Privacy & Security → Microphone, then press record again",
                };
                recorder = Some(Recorder::start_with(options, move || {
                    let _ = wake.send(Msg::Wake);
                }));
            }
            Ok(Msg::Cmd(Cmd::Start { .. } | Cmd::File { .. })) => {}
            Ok(Msg::Cmd(Cmd::Stop)) => {
                if let Some(r) = &recorder {
                    r.stop();
                }
            }
            Ok(Msg::Cmd(Cmd::Summarise(path))) => {
                let _ = jobs.send(path);
            }
            Ok(Msg::Cmd(Cmd::Quit) | Msg::Closed) => {
                quitting = true;
                cancel.store(true, Ordering::Relaxed); // a summary can be made again later
                if let Some(r) = &recorder {
                    r.stop();
                }
            }
            Ok(Msg::Wake) | Err(_) => {}
        }
        let mut over = false;
        if let Some(r) = &recorder {
            let dead = r.finished(); // read first, so its last events are not missed
            while let Ok(e) = r.events.try_recv() {
                live |= matches!(e, Ev::Live);
                let end = matches!(e, Ev::Saved(_) | Ev::Failed(_));
                send(event(e));
                if end {
                    over = true;
                }
            }
            if !over && dead {
                send(event(Ev::Failed("The recorder stopped unexpectedly. Lines heard so far are saved.".into())));
                over = true;
            }
            if live && !over && metered.elapsed() >= Duration::from_millis(125) {
                metered = Instant::now();
                send(json!({"event": "level", "value": (r.level() * 1000.0).round() / 1000.0}));
            }
        }
        if over {
            recorder = None;
            live = false;
            send_models();
        }
    }
    drop(jobs);
    let _ = worker.join(); // the summary server is gone before we are
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_are_read() {
        assert_eq!(command(r#"{"cmd":"start"}"#), Some(Cmd::Start { audio: false, accurate: false, language: "af".into() }));
        assert_eq!(command(r#"{"cmd":"start","audio":"1","accurate":"1","language":"en"}"#), Some(Cmd::Start { audio: true, accurate: true, language: "en".into() }));
        assert_eq!(command(r#"{"cmd":"start","language":"rm -rf"}"#), Some(Cmd::Start { audio: false, accurate: false, language: "af".into() }));
        assert_eq!(command(r#"{"cmd":"file","path":"/a b/talk.m4a","accurate":"1"}"#), Some(Cmd::File { path: "/a b/talk.m4a".into(), audio: false, accurate: true, language: "af".into() }));
        assert_eq!(command(r#"{"cmd":"file","path":"relative.m4a"}"#), None);
        assert_eq!(command(r#"{"cmd":"stop"}"#), Some(Cmd::Stop));
        assert_eq!(command(r#"{"cmd":"summarise","path":"/a b/transcript.md"}"#), Some(Cmd::Summarise("/a b/transcript.md".into())));
        assert_eq!(command(r#"{"cmd":"quit"}"#), Some(Cmd::Quit));
        assert_eq!(command(r#"{"cmd":"summarise"}"#), None);
        assert_eq!(command("nonsense"), None);
    }

    #[test]
    fn events_are_single_json_lines() {
        let line = event(scribe::Ev::Line("You".into(), "say \"hi\"\nnow".into())).to_string();
        assert!(!line.contains('\n'));
        let v: serde_json::Value = serde_json::from_str(&line).unwrap();
        assert_eq!((v["event"].as_str(), v["who"].as_str(), v["text"].as_str()), (Some("line"), Some("You"), Some("say \"hi\"\nnow")));
        let v = event(scribe::Ev::Download("Model".into(), 50, 200));
        assert_eq!((v["event"].as_str(), v["progress"].as_f64()), (Some("status"), Some(0.25)));
        assert_eq!(event(scribe::Ev::Failed("no".into()))["message"], "no");
    }
}
