//! Meeting recorder: the Mac's own sound (CoreAudio tap) plus the microphone, transcribed live on
//! this Mac with Parakeet TDT v3 (same model and engine as the Windows app). Nothing is uploaded.
//! The recognition half mirrors scribe/src/main.rs on Windows.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use sherpa_onnx::*;

use crate::catalog;

const RATE: i32 = 16_000;
const NEEDED: [&str; 3] = ["vad", "voiceprint", "parakeet-v3"];

pub enum Ev {
    Status(String),
    Download(String, u64, u32), // model, megabytes so far, about how many in all
    Live,                 // recording has started
    Line(String, String), // who, text
    Saved(PathBuf),       // the transcript; the recorder has finished
    Failed(String),       // the recorder has finished
}

pub fn downloading(name: &str, mb: u64, total: u32) -> String {
    format!("Downloading {name} (once) · {mb} of about {total} MB")
}

pub struct Options {
    /// For tests: hear this wav file instead. No sound device is touched.
    pub test_wav: Option<PathBuf>,
    /// Keep what was heard, the Mac and the microphone mixed, as recording.wav beside the transcript.
    pub audio: bool,
    /// After stopping, transcribe again with Fluister (Afrikaans and English) on the GPU, when installed.
    pub accurate: bool,
    /// "af" (Afrikaans and English, also mixed), "en", or "auto".
    pub language: String,
    /// Transcribe this sound file instead of recording.
    pub file: Option<PathBuf>,
    /// Where recordings go, if not the usual folder.
    pub recordings: Option<PathBuf>,
    /// What to say when macOS lets us record nothing.
    pub denied: &'static str,
}

impl Default for Options {
    fn default() -> Self {
        Options { test_wav: None, audio: false, accurate: false, language: "af".into(), file: None, recordings: None, denied: "No sound to record: allow ResourcePill under System Settings → Privacy & Security → Microphone" }
    }
}

pub struct Recorder {
    stop: Arc<AtomicBool>,
    level: Arc<AtomicU32>, // loudness right now (f32 bits), for the moving bars
    pub events: mpsc::Receiver<Ev>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl Recorder {
    /// `wake` is called after every event so the window repaints.
    #[allow(dead_code)] // the pill's way in; the headless helper passes options
    pub fn start(wake: impl Fn() + Send + 'static) -> Recorder {
        Recorder::start_with(Options::default(), wake)
    }

    #[allow(dead_code)] // used by the headless helper
    pub fn finished(&self) -> bool {
        self.thread.as_ref().is_none_or(|t| t.is_finished())
    }

    pub fn start_with(options: Options, wake: impl Fn() + Send + 'static) -> Recorder {
        let stop = Arc::new(AtomicBool::new(false));
        let (tx, events) = mpsc::channel();
        let level = Arc::new(AtomicU32::new(0));
        let (s, l) = (stop.clone(), level.clone());
        let thread = std::thread::spawn(move || {
            let emit = |e: Ev| {
                let _ = tx.send(e);
                wake();
            };
            let result = match &options.file {
                Some(f) => transcribe_file(&options, f, &s, &emit),
                None => run(&options, &s, &l, &emit),
            };
            emit(match result {
                Ok(p) => Ev::Saved(p),
                Err(e) => Ev::Failed(e),
            });
        });
        Recorder { stop, level, events, thread: Some(thread) }
    }

    /// 0 (quiet) to 1 (loud).
    pub fn level(&self) -> f32 {
        f32::from_bits(self.level.load(Ordering::Relaxed))
    }

    pub fn stop(&self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

impl Drop for Recorder {
    /// Quitting mid-recording still saves the transcript.
    fn drop(&mut self) {
        self.stop();
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

fn home() -> PathBuf {
    PathBuf::from(std::env::var_os("HOME").unwrap_or_default())
}

pub fn models_dir() -> PathBuf {
    home().join("Library/Application Support/ResourcePill/models")
}

pub fn recordings_dir() -> PathBuf {
    home().join("Documents/ResourcePill/Recordings")
}

// ---------- models ----------

#[allow(dead_code)] // used by the headless helper
pub fn installed(models: &Path) -> bool {
    NEEDED.iter().all(|id| catalog::find(id).is_some_and(|m| models.join(id).join(m.marker).exists()))
}

fn sha256(p: &Path) -> Option<String> {
    let out = Command::new("/usr/bin/shasum").args(["-a", "256"]).arg(p).output().ok()?;
    Some(String::from_utf8_lossy(&out.stdout).split_whitespace().next()?.to_string())
}

/// Download one model with macOS's own curl (resumable), check it, and move it into place whole.
pub fn install(m: &catalog::Model, models: &Path, stop: &AtomicBool, emit: &dyn Fn(Ev)) -> Result<(), String> {
    let dir = models.join(m.id);
    if dir.join(m.marker).exists() {
        return Ok(());
    }
    let tmp = models.join(format!("{}.download", m.id));
    let staged = tmp.join("files");
    let _ = fs::remove_dir_all(&staged);
    fs::create_dir_all(&staged).map_err(|e| e.to_string())?;
    for f in m.files {
        let name = f.url.rsplit('/').next().unwrap_or("download");
        let part = tmp.join(name);
        let good = || f.sha256.is_some_and(|want| sha256(&part).as_deref() == Some(want));
        if !(part.exists() && good()) {
            let mut curl = Command::new("/usr/bin/curl")
                .args(["-fsSL", "--proto", "=https", "--proto-redir", "=https", "--retry", "3", "-C", "-", "-o"])
                .arg(&part)
                .arg(f.url)
                .stdin(Stdio::null())
                .spawn()
                .map_err(|e| format!("Could not start the download: {e}"))?;
            let status = loop {
                if stop.load(Ordering::Relaxed) {
                    let _ = curl.kill();
                    let _ = curl.wait();
                    return Err("Download stopped. Press record to carry on.".into());
                }
                if let Some(s) = curl.try_wait().map_err(|e| e.to_string())? {
                    break s;
                }
                let mb = fs::metadata(&part).map_or(0, |d| d.len() / 1_000_000);
                emit(Ev::Download(m.name.to_string(), mb, m.size_mb));
                std::thread::sleep(Duration::from_millis(500));
            };
            if !status.success() {
                return Err(format!("Could not download {}. Check your internet and press record again.", m.name));
            }
        }
        if f.sha256.is_some() && !good() {
            let _ = fs::remove_file(&part);
            return Err(format!("{} failed its safety check, so it was deleted. Please try again.", m.name));
        }
        if f.unpack {
            emit(Ev::Status(format!("Unpacking {}…", m.name)));
            let ok = Command::new("/usr/bin/tar").arg("-xf").arg(&part).arg("-C").arg(&staged).arg("--strip-components=1").status();
            if !ok.is_ok_and(|s| s.success()) {
                return Err(format!("Could not unpack {}", m.name));
            }
        } else {
            fs::rename(&part, staged.join(name)).map_err(|e| e.to_string())?;
        }
    }
    if !staged.join(m.marker).exists() {
        return Err(format!("{} downloaded but looks incomplete", m.name));
    }
    let _ = fs::remove_dir_all(&dir);
    fs::rename(&staged, &dir).map_err(|e| e.to_string())?;
    let _ = fs::remove_dir_all(&tmp);
    Ok(())
}

fn path(p: PathBuf) -> Option<String> {
    Some(p.to_string_lossy().into_owned())
}

fn recognizer(models: &Path) -> Result<OfflineRecognizer, String> {
    let dir = models.join("parakeet-v3");
    let mut c = OfflineRecognizerConfig::default();
    c.model_config.num_threads = 4; // the M-series performance cores
    c.model_config.tokens = path(dir.join("tokens.txt"));
    c.model_config.transducer = OfflineTransducerModelConfig {
        encoder: path(dir.join("encoder.int8.onnx")),
        decoder: path(dir.join("decoder.int8.onnx")),
        joiner: path(dir.join("joiner.int8.onnx")),
    };
    c.model_config.model_type = Some("nemo_transducer".into());
    OfflineRecognizer::create(&c).ok_or_else(|| "Could not load the speech model".into())
}

// ---------- phrases ----------

/// One audio source: resampled to 16 kHz, gaps filled with silence, cut into phrases.
struct Track {
    vad: VoiceActivityDetector,
    pending: Vec<f32>,
    produced: u64, // 16 kHz samples so far, i.e. where this track is on the shared timeline
    resampler: Option<(u32, LinearResampler)>,
    /// The sound itself, at 16 kHz, on the shared timeline.
    wav: Option<crate::wav::Writer>,
}

type Phrase = (f64, Vec<f32>); // start in seconds, samples

/// Silence needed to bring a track that has `produced` samples up to `t` seconds (0.2 s tolerance).
fn gap(produced: u64, t: f64) -> usize {
    let expected = (t.max(0.0) * RATE as f64) as u64;
    if expected > produced + RATE as u64 / 5 { (expected - produced) as usize } else { 0 }
}

impl Track {
    fn new(models: &Path) -> Result<Track, String> {
        let c = VadModelConfig {
            silero_vad: SileroVadModelConfig {
                model: path(models.join("vad").join("silero_vad.onnx")),
                threshold: 0.5,
                min_silence_duration: 0.5,
                min_speech_duration: 0.25,
                window_size: 512,
                max_speech_duration: 20.0,
            },
            sample_rate: RATE,
            num_threads: 1,
            ..Default::default()
        };
        let vad = VoiceActivityDetector::create(&c, 60.0).ok_or("Could not load voice detection")?;
        Ok(Track { vad, pending: Vec::new(), produced: 0, resampler: None, wav: None })
    }

    fn push(&mut self, samples: &[f32]) -> Vec<Phrase> {
        self.produced += samples.len() as u64;
        if let Some(w) = &mut self.wav {
            w.write(samples);
        }
        self.pending.extend_from_slice(samples);
        let whole = self.pending.len() / 512 * 512;
        for w in self.pending[..whole].chunks(512) {
            self.vad.accept_waveform(w);
        }
        self.pending.drain(..whole);
        self.drain()
    }

    fn pad_to(&mut self, t: f64) -> Vec<Phrase> {
        match gap(self.produced, t) {
            0 => Vec::new(),
            n => self.push(&vec![0.0; n]),
        }
    }

    /// Audio captured at `rate`, whose first sample is `start` seconds into the recording.
    fn capture(&mut self, rate: u32, start: f64, samples: &[f32]) -> Vec<Phrase> {
        let mut out = self.pad_to(start);
        if self.resampler.as_ref().is_none_or(|r| r.0 != rate) {
            self.resampler = LinearResampler::create(rate as i32, RATE).map(|r| (rate, r));
        }
        if let Some((_, r)) = &self.resampler {
            let s = r.resample(samples, false);
            out.extend(self.push(&s));
        }
        out
    }

    fn drain(&mut self) -> Vec<Phrase> {
        let mut out = Vec::new();
        while !self.vad.is_empty() {
            if let Some(s) = self.vad.front() {
                out.push((s.start() as f64 / RATE as f64, s.samples().to_vec()));
            }
            self.vad.pop();
        }
        out
    }

    fn finish(&mut self) -> Vec<Phrase> {
        self.vad.flush();
        self.drain()
    }
}

/// Tells the other people apart: cosine similarity against running average voiceprints.
struct Speakers {
    extractor: SpeakerEmbeddingExtractor,
    known: Vec<(Vec<f32>, f32)>, // unit centroid, phrases heard
    last: usize,
}

fn unit(v: &mut [f32]) {
    let n = v.iter().map(|x| x * x).sum::<f32>().sqrt().max(1e-6);
    v.iter_mut().for_each(|x| *x /= n);
}

impl Speakers {
    fn new(models: &Path) -> Result<Speakers, String> {
        let c = SpeakerEmbeddingExtractorConfig { model: path(models.join("voiceprint").join("nemo_en_titanet_large.onnx")), num_threads: 1, debug: false, provider: None };
        Ok(Speakers { extractor: SpeakerEmbeddingExtractor::create(&c).ok_or("Could not load the speaker model")?, known: Vec::new(), last: 0 })
    }

    fn label(&mut self, samples: &[f32]) -> String {
        if let Some(e) = self.embed(samples) {
            self.last = self.assign(e);
        }
        format!("Speaker {}", self.last + 1)
    }

    fn embed(&self, samples: &[f32]) -> Option<Vec<f32>> {
        if samples.len() < RATE as usize {
            return None; // under a second a voiceprint is unreliable: keep the previous speaker
        }
        let st = self.extractor.create_stream()?;
        st.accept_waveform(RATE, samples);
        st.input_finished();
        if !self.extractor.is_ready(&st) {
            return None;
        }
        let mut e = self.extractor.compute(&st)?;
        unit(&mut e);
        Some(e)
    }

    fn assign(&mut self, e: Vec<f32>) -> usize {
        let sim = |c: &[f32]| c.iter().zip(&e).map(|(a, b)| a * b).sum::<f32>();
        let best = self.known.iter().enumerate().map(|(i, (c, _))| (i, sim(c))).max_by(|a, b| a.1.total_cmp(&b.1));
        match best {
            Some((i, s)) if s >= 0.5 => {
                let (c, n) = &mut self.known[i];
                let w = 1.0 / (*n + 1.0);
                c.iter_mut().zip(&e).for_each(|(a, b)| *a = *a * (1.0 - w) + b * w);
                unit(c);
                *n += 1.0;
                i
            }
            _ => {
                self.known.push((e, 1.0));
                self.known.len() - 1
            }
        }
    }
}

struct Line {
    t: f64,
    who: String,
    text: String,
}

impl Line {
    fn md(&self) -> String {
        format!("**[{:02}:{:02}] {}:** {}\n\n", self.t as u64 / 60, self.t as u64 % 60, self.who, self.text)
    }
}

/// Turns phrases into transcript lines.
struct Writer {
    rec: OfflineRecognizer,
    speakers: Speakers,
    heard: Vec<(f64, f64)>, // when the Mac's own sound had speech, to recognise its echo in the mic
    lines: Vec<Line>,
}

impl Writer {
    fn new(models: &Path) -> Result<Writer, String> {
        Ok(Writer { rec: recognizer(models)?, speakers: Speakers::new(models)?, heard: Vec::new(), lines: Vec::new() })
    }

    fn add(&mut self, src: Src, (t, samples): Phrase) -> Option<&Line> {
        let end = t + samples.len() as f64 / RATE as f64;
        // without headphones the mic hears the speakers: skip phrases mostly covered by Mac sound
        // ponytail: only sees Mac phrases that already ended, so some echo can slip through; headphones avoid it
        if src == Src::Mic && self.heard.iter().map(|&(a, b)| (b.min(end) - a.max(t)).max(0.0)).sum::<f64>() > 0.6 * (end - t) {
            return None;
        }
        if src == Src::Mac {
            self.heard.push((t, end));
        }
        let st = self.rec.create_stream();
        st.accept_waveform(RATE, &samples);
        self.rec.decode(&st);
        let text = st.get_result().map(|r| r.text.trim().to_string()).filter(|s| !s.is_empty())?;
        let who = if src == Src::Mic { "You".into() } else { self.speakers.label(&samples) };
        self.lines.push(Line { t, who, text });
        self.lines.last()
    }
}

// ---------- capture ----------

#[derive(Clone, Copy, PartialEq)]
enum Src {
    Mac,
    Mic,
}

struct Chunk {
    src: Src,
    rate: u32,
    end: f64, // seconds into the recording
    mono: Vec<f32>,
}

fn device(src: Src) -> Option<cpal::Device> {
    let host = cpal::default_host();
    if src == Src::Mac { host.default_output_device() } else { host.default_input_device() }
}

/// Rises at once, falls gently; both sources feed the one meter.
fn meter(level: &AtomicU32, mono: &[f32]) {
    let rms = (mono.iter().map(|x| x * x).sum::<f32>() / mono.len().max(1) as f32).sqrt();
    let was = f32::from_bits(level.load(Ordering::Relaxed));
    level.store((rms * 6.0).min(1.0).max(was * 0.9).to_bits(), Ordering::Relaxed);
}

/// The test input: a wav file played into the pipeline at its natural speed, as the Mac's sound.
fn play(file: &Path, tx: mpsc::Sender<Chunk>, t0: Instant, level: Arc<AtomicU32>) -> Result<Arc<AtomicBool>, String> {
    let wav = Wave::read(&file.to_string_lossy()).ok_or("Could not read the test wav")?;
    let (rate, samples) = (wav.sample_rate() as u32, wav.samples().to_vec());
    let quit = Arc::new(AtomicBool::new(false));
    let q = quit.clone();
    std::thread::spawn(move || {
        for (i, c) in samples.chunks(rate as usize / 20).enumerate() {
            let due = Duration::from_millis(50 * (i as u64 + 1));
            std::thread::sleep(due.saturating_sub(t0.elapsed()));
            if q.load(Ordering::Relaxed) {
                return;
            }
            meter(&level, c);
            let _ = tx.send(Chunk { src: Src::Mac, rate, end: t0.elapsed().as_secs_f64(), mono: c.to_vec() });
        }
        level.store(0f32.to_bits(), Ordering::Relaxed);
    });
    Ok(quit)
}

/// cpal records an output-only device through a CoreAudio tap, i.e. what it is playing.
fn open(src: Src, tx: mpsc::Sender<Chunk>, t0: Instant, broken: Arc<AtomicBool>, level: Arc<AtomicU32>) -> Result<cpal::Stream, String> {
    let d = device(src).ok_or("no device")?;
    let cfg = if src == Src::Mac {
        if d.supports_input() {
            // cpal would record this device's microphone instead
            return Err("this headset is a speaker and microphone in one; switch the output to the Mac's speakers or other headphones".into());
        }
        d.default_output_config()
    } else {
        d.default_input_config()
    };
    let cfg = cfg.map_err(|e| e.to_string())?.config();
    let (rate, ch) = (cfg.sample_rate, cfg.channels as usize);
    let stream = d
        .build_input_stream::<f32, _, _>(
            cfg,
            move |data, _| {
                let mono: Vec<f32> = data.chunks(ch).map(|f| f.iter().sum::<f32>() / ch as f32).collect();
                meter(&level, &mono);
                let _ = tx.send(Chunk { src, rate, end: t0.elapsed().as_secs_f64(), mono });
            },
            move |_| broken.store(true, Ordering::Relaxed),
            None,
        )
        .map_err(|e| e.to_string())?;
    stream.play().map_err(|e| e.to_string())?;
    Ok(stream)
}

fn open_all(tx: &mpsc::Sender<Chunk>, t0: Instant, broken: &Arc<AtomicBool>, level: &Arc<AtomicU32>, emit: &dyn Fn(Ev)) -> Vec<cpal::Stream> {
    let mut out = Vec::new();
    for (src, name) in [(Src::Mac, "Mac sound"), (Src::Mic, "Microphone")] {
        match open(src, tx.clone(), t0, broken.clone(), level.clone()) {
            Ok(s) => out.push(s),
            Err(e) => emit(Ev::Status(format!("{name} is not being recorded: {e}"))),
        }
    }
    out
}

fn devices() -> [Option<String>; 2] {
    [Src::Mac, Src::Mic].map(|s| device(s)?.id().ok().map(|i| i.id().to_string()))
}

fn run(options: &Options, stop: &AtomicBool, level: &Arc<AtomicU32>, emit: &dyn Fn(Ev)) -> Result<PathBuf, String> {
    let models = models_dir();
    for id in NEEDED {
        install(catalog::find(id).ok_or("unknown model")?, &models, stop, emit)?;
    }
    if stop.load(Ordering::Relaxed) {
        return Err("Cancelled".into());
    }
    let now = chrono::Local::now();
    let dir = options.recordings.clone().unwrap_or_else(recordings_dir).join(now.format("%Y-%m-%d %H.%M.%S").to_string());
    fs::create_dir_all(&dir).map_err(|e| format!("Cannot save to {}: {e}", dir.display()))?;
    #[cfg(unix)] // what was said is nobody else's business; a private folder covers every file in it
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).map_err(|e| format!("Cannot save to {}: {e}", dir.display()))?;
    }
    let file = dir.join("transcript.md");
    let head = format!("# Transcript\n\nRecorded {} · speech model: Parakeet TDT v3, on this Mac\n\n", now.format("%Y-%m-%d %H:%M"));
    let save_err = |e: std::io::Error| format!("Cannot save the transcript: {e}");
    fs::write(&file, &head).map_err(save_err)?;

    // capture first: audio queues up while the models load, so the first words are kept
    let t0 = Instant::now();
    let (tx, rx) = mpsc::channel();
    let broken = Arc::new(AtomicBool::new(false));
    let real = options.test_wav.is_none();
    let mut in_use = if real { devices() } else { [None, None] };
    emit(Ev::Live);
    let mut test = None;
    let mut streams = Vec::new();
    match &options.test_wav {
        Some(wav) => test = Some(play(wav, tx.clone(), t0, level.clone())?),
        None => {
            streams = open_all(&tx, t0, &broken, level, emit);
            if streams.is_empty() {
                return Err(options.denied.into());
            }
        }
    }
    let mut w = Writer::new(&models)?;
    let mut mac = Track::new(&models)?;
    let mut mic = Track::new(&models)?;
    let accurate = if options.accurate { accurate(&models) } else { None };
    if options.audio || accurate.is_some() {
        // each on its own while recording; mixed into one file once stopped
        mac.wav = crate::wav::Writer::create(&dir.join("mac.part.wav"));
        mic.wav = crate::wav::Writer::create(&dir.join("microphone.part.wav"));
        if mac.wav.is_none() || mic.wav.is_none() {
            emit(Ev::Status("The audio can't be saved here; the transcript still is".into()));
        }
    }
    let mut out = fs::OpenOptions::new().append(true).open(&file).map_err(save_err)?;
    let mut save = |w: &mut Writer, src: Src, phrases: Vec<Phrase>| -> Result<(), String> {
        for p in phrases {
            if let Some(l) = w.add(src, p) {
                out.write_all(l.md().as_bytes()).map_err(save_err)?; // as it happens: a crash loses nothing
                emit(Ev::Line(l.who.clone(), l.text.clone()));
            }
        }
        Ok(())
    };
    let (mut mic_heard, mut mic_warned) = (false, !real);
    let mut checked = Instant::now();
    // a device that keeps failing is tried again ever more slowly, never in a tight loop
    let mut retry = Duration::from_secs(2);
    loop {
        let stopping = stop.load(Ordering::Relaxed);
        if stopping {
            streams.clear(); // no more audio; finish what is queued
            if let Some(quit) = &test {
                quit.store(true, Ordering::Relaxed);
            }
        }
        let t = match rx.recv_timeout(Duration::from_millis(if stopping { 0 } else { 200 })) {
            Ok(Chunk { src, rate, end, mono }) => {
                mic_heard |= src == Src::Mic && mono.iter().any(|&x| x != 0.0);
                let track = if src == Src::Mac { &mut mac } else { &mut mic };
                let phrases = track.capture(rate, end - mono.len() as f64 / rate as f64, &mono);
                save(&mut w, src, phrases)?;
                end
            }
            Err(_) if stopping => break,
            Err(_) => t0.elapsed().as_secs_f64(),
        };
        // a source that delivers nothing is silent: keep it moving so its last phrase ends
        let (a, b) = (mac.pad_to(t - 1.0), mic.pad_to(t - 1.0));
        save(&mut w, Src::Mac, a)?;
        save(&mut w, Src::Mic, b)?;
        if !mic_heard && !mic_warned && t > 8.0 {
            mic_warned = true;
            emit(Ev::Status("The microphone is silent: check System Settings → Privacy & Security → Microphone".into()));
        }
        if real && !stopping && checked.elapsed() > retry {
            checked = Instant::now();
            let now = devices();
            let failed = broken.swap(false, Ordering::Relaxed);
            if failed || now != in_use {
                // headphones plugged in or out: follow the new devices at once; a failing one, less often
                retry = if now != in_use { Duration::from_secs(2) } else { (retry * 2).min(Duration::from_secs(60)) };
                in_use = now;
                streams.clear();
                streams = open_all(&tx, t0, &broken, level, emit);
            } else {
                retry = Duration::from_secs(2);
            }
        }
    }
    let (a, b) = (mac.finish(), mic.finish());
    save(&mut w, Src::Mac, a)?;
    save(&mut w, Src::Mic, b)?;
    w.lines.sort_by(|x, y| x.t.total_cmp(&y.t));
    let body: String = if w.lines.is_empty() { "Nothing was said.\n".into() } else { w.lines.iter().map(Line::md).collect() };
    // write beside, then swap, so a full disk cannot cost the lines already saved
    let done = dir.join("transcript.tmp");
    fs::write(&done, head + &body).and_then(|_| fs::rename(&done, &file)).map_err(save_err)?;
    if let (Some(a), Some(b)) = (mac.wav.take(), mic.wav.take()) {
        let (pa, pb) = (dir.join("mac.part.wav"), dir.join("microphone.part.wav"));
        let parts = a.finish().is_ok() & b.finish().is_ok();
        if let (true, Some(acc)) = (parts && !w.lines.is_empty(), &accurate) {
            emit(Ev::Status("Making the transcript more accurate…".into()));
            let began = Instant::now();
            match recording_lines(acc, &pa, &pb, &options.language, &mut w, stop) {
                Ok(lines) if !lines.is_empty() => {
                    let head = format!("# Transcript\n\nRecorded {} · speech model: {}, on this Mac\n\n", now.format("%Y-%m-%d %H:%M"), FLUISTER_NAME);
                    let body: String = lines.iter().map(Line::md).collect();
                    fs::write(&done, head + &body).and_then(|_| fs::rename(&done, &file)).map_err(save_err)?;
                    emit(Ev::Status(format!("More accurate transcript saved ({:.0} s)", began.elapsed().as_secs_f64())));
                }
                Ok(_) => {}
                Err(e) => emit(Ev::Status(format!("{e} · kept the live transcript"))),
            }
        }
        if !options.audio {
            let _ = (fs::remove_file(&pa), fs::remove_file(&pb));
            return Ok(file);
        }
        emit(Ev::Status("Saving the audio…".into()));
        let ok = parts && mix(&pa, &pb, &dir.join("recording.wav")).is_ok();
        // if mixing failed, the two parts stay: nothing heard is lost
        if ok {
            let _ = (fs::remove_file(&pa), fs::remove_file(&pb));
        } else {
            emit(Ev::Status("The audio was kept as two files beside the transcript".into()));
        }
    }
    Ok(file)
}

// ---------- the accurate pass ----------

pub const FLUISTER: &str = "fluister-turbo/ggml-fluister-turbo-q5_0.bin";
pub const FLUISTER_VAD: &str = "fluister-turbo/ggml-silero-v5.1.2.bin";
const FLUISTER_NAME: &str = "Fluister Turbo (Afrikaans and English, Whisper on the GPU)";

/// whisper.cpp (Homebrew's, with the GPU) and the Fluister model, when both are there.
pub struct Accurate {
    cli: PathBuf,
    model: PathBuf,
    vad: Option<PathBuf>,
}

pub fn accurate(models: &Path) -> Option<Accurate> {
    let cli = ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].iter().map(PathBuf::from).find(|p| p.exists())?;
    let model = models.join(FLUISTER);
    let vad = Some(models.join(FLUISTER_VAD)).filter(|p| p.exists());
    model.exists().then_some(Accurate { cli, model, vad })
}

/// What was said in a 16 kHz wav, as (start, end, text) in seconds.
fn whisper(a: &Accurate, wav: &Path, language: &str, stop: &AtomicBool) -> Result<Vec<(f64, f64, String)>, String> {
    let prefix = wav.with_extension("whisper");
    let json = prefix.with_extension("whisper.json");
    let lang = if ["af", "en"].contains(&language) { language } else { "auto" };
    let mut c = Command::new(&a.cli);
    c.arg("-m").arg(&a.model).arg("-f").arg(wav).args(["-l", lang, "-oj", "-np", "-sns", "-t", "4", "-mc", "64"]).arg("-of").arg(&prefix);
    // only where someone speaks: faster, and no words made up from silence
    if let Some(v) = &a.vad {
        c.arg("--vad").arg("-vm").arg(v).args(["-vsd", "300", "-vmsd", "28"]);
    }
    let mut child = c.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).spawn().map_err(|e| format!("whisper.cpp couldn't start: {e}"))?;
    let status = loop {
        if stop.load(Ordering::Relaxed) {
            let _ = child.kill();
            let _ = child.wait();
            let _ = fs::remove_file(&json);
            return Err("Stopped".into());
        }
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            break s;
        }
        std::thread::sleep(Duration::from_millis(100));
    };
    let text = fs::read_to_string(&json).map_err(|_| format!("whisper.cpp gave no transcript ({status})"))?;
    let _ = fs::remove_file(&json);
    parse_whisper(&text)
}

fn parse_whisper(text: &str) -> Result<Vec<(f64, f64, String)>, String> {
    let v: serde_json::Value = serde_json::from_str(text).map_err(|e| format!("whisper.cpp's transcript is unreadable: {e}"))?;
    Ok(v["transcription"]
        .as_array()
        .map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .filter_map(|s| {
            let t = s["text"].as_str()?.trim().to_string();
            // markers such as [BLANK_AUDIO] or (music) are not words
            let marker = (t.starts_with('[') && t.ends_with(']')) || (t.starts_with('(') && t.ends_with(')'));
            (!t.is_empty() && !marker).then(|| (s["offsets"]["from"].as_f64().unwrap_or(0.0) / 1000.0, s["offsets"]["to"].as_f64().unwrap_or(0.0) / 1000.0, t))
        })
        .collect())
}

/// The other people from the Mac's sound, with their voices told apart; you from the microphone,
/// unless it was the speakers' echo.
fn recording_lines(a: &Accurate, mac: &Path, mic: &Path, language: &str, w: &mut Writer, stop: &AtomicBool) -> Result<Vec<Line>, String> {
    let others = whisper(a, mac, language, stop)?;
    let mine = whisper(a, mic, language, stop)?;
    let audio = Wave::read(&mac.to_string_lossy()).map(|w| w.samples().to_vec()).unwrap_or_default();
    let mut lines: Vec<Line> = others.iter().map(|(s, e, t)| Line { t: *s, who: w.speakers.label(slice(&audio, *s, *e)), text: t.clone() }).collect();
    for (s, e, t) in mine {
        let covered: f64 = others.iter().map(|(a, b, _)| (b.min(e) - a.max(s)).max(0.0)).sum();
        if covered <= 0.6 * (e - s) {
            lines.push(Line { t: s, who: "You".into(), text: t });
        }
    }
    lines.sort_by(|x, y| x.t.total_cmp(&y.t));
    Ok(lines)
}

fn slice(audio: &[f32], s: f64, e: f64) -> &[f32] {
    let a = ((s * RATE as f64) as usize).min(audio.len());
    let b = ((e * RATE as f64) as usize).clamp(a, audio.len());
    &audio[a..b]
}

/// A sound file someone chose: made 16 kHz mono by macOS itself, transcribed, saved like a recording.
fn transcribe_file(options: &Options, input: &Path, stop: &AtomicBool, emit: &dyn Fn(Ev)) -> Result<PathBuf, String> {
    let models = models_dir();
    for id in NEEDED {
        install(catalog::find(id).ok_or("unknown model")?, &models, stop, emit)?;
    }
    let now = chrono::Local::now();
    let name = input.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
    let safe: String = name.chars().filter(|c| !"/:\\".contains(*c)).take(60).collect();
    let dir = options.recordings.clone().unwrap_or_else(recordings_dir).join(format!("{} {}", now.format("%Y-%m-%d %H.%M.%S"), safe));
    fs::create_dir_all(&dir).map_err(|e| format!("Cannot save to {}: {e}", dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&dir, fs::Permissions::from_mode(0o700));
    }
    emit(Ev::Status("Reading the file…".into()));
    let wav = dir.join(if options.audio { "recording.wav" } else { "input.part.wav" });
    let ok = Command::new("/usr/bin/afconvert").args(["-f", "WAVE", "-d", "LEI16@16000", "-c", "1"]).arg(input).arg(&wav).stdout(Stdio::null()).stderr(Stdio::null()).status();
    if !ok.is_ok_and(|s| s.success()) {
        let _ = fs::remove_dir_all(&dir);
        return Err("That file couldn't be read. MP3, M4A, WAV, AIFF and CAF work.".into());
    }
    let Some(audio) = fs::read(&wav).ok().and_then(|b| pcm16(&b)) else {
        let _ = fs::remove_dir_all(&dir);
        return Err("That file couldn't be read: it converted, but the result had no sound in it.".into());
    };
    let secs = audio.len() as f64 / RATE as f64;
    let mut w = Writer::new(&models)?;
    let began = Instant::now();
    let acc = if options.accurate { accurate(&models) } else { None };
    let model = if acc.is_some() { FLUISTER_NAME } else { "Parakeet TDT v3" };
    let lines: Vec<Line>;
    if let Some(a) = &acc {
        emit(Ev::Status(format!("Transcribing {} on the GPU…", minutes(secs))));
        lines = whisper(a, &wav, &options.language, stop)?.into_iter().map(|(s, e, t)| Line { t: s, who: w.speakers.label(slice(&audio, s, e)), text: t }).collect();
    } else {
        emit(Ev::Status(format!("Transcribing {}…", minutes(secs))));
        let mut track = Track::new(&models)?;
        let mut phrases = Vec::new();
        for (i, c) in audio.chunks(RATE as usize * 30).enumerate() {
            if stop.load(Ordering::Relaxed) {
                return Err("Stopped".into());
            }
            phrases.extend(track.push(c));
            for p in phrases.drain(..) {
                if let Some(l) = w.add(Src::Mac, p) {
                    emit(Ev::Line(l.who.clone(), l.text.clone()));
                }
            }
            emit(Ev::Status(format!("Transcribing… {}%", ((i + 1) * RATE as usize * 30 * 100 / audio.len().max(1)).min(100))));
        }
        for p in track.finish() {
            w.add(Src::Mac, p);
        }
        lines = std::mem::take(&mut w.lines);
    }
    for l in &lines {
        emit(Ev::Line(l.who.clone(), l.text.clone()));
    }
    let head = format!("# Transcript\n\nFrom {} · {} · transcribed {} in {:.0} s · speech model: {}, on this Mac\n\n", input.file_name().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default(), minutes(secs), now.format("%Y-%m-%d %H:%M"), began.elapsed().as_secs_f64(), model);
    let body: String = if lines.is_empty() { "Nothing was said.\n".into() } else { lines.iter().map(Line::md).collect() };
    let file = dir.join("transcript.md");
    fs::write(&file, head + &body).map_err(|e| format!("Cannot save the transcript: {e}"))?;
    if !options.audio {
        let _ = fs::remove_file(&wav);
    }
    Ok(file)
}

fn minutes(secs: f64) -> String {
    let s = secs.round() as u64;
    if s >= 3600 { format!("{}h {:02}m", s / 3600, s % 3600 / 60) } else { format!("{}:{:02}", s / 60, s % 60) }
}

/// Two 16 kHz mono WAV files, added together into one, a little at a time.
fn mix(a: &Path, b: &Path, out: &Path) -> std::io::Result<()> {
    use std::io::{BufReader, Read};
    let open = |p: &Path| -> std::io::Result<BufReader<fs::File>> {
        let mut r = BufReader::new(fs::File::open(p)?);
        r.read_exact(&mut [0u8; 44])?;
        Ok(r)
    };
    let (mut ra, mut rb) = (open(a)?, open(b)?);
    let tmp = out.with_extension("part");
    let mut w = crate::wav::Writer::create(&tmp).ok_or_else(|| std::io::Error::other("cannot write the audio"))?;
    let (mut ba, mut bb) = (vec![0u8; 1 << 16], vec![0u8; 1 << 16]);
    let mut buf = Vec::with_capacity(1 << 15);
    loop {
        let (na, nb) = (fill(&mut ra, &mut ba)?, fill(&mut rb, &mut bb)?);
        if na == 0 && nb == 0 {
            break;
        }
        buf.clear();
        let sample = |b: &[u8], n: usize, i: usize| if i + 1 < n { i16::from_le_bytes([b[i], b[i + 1]]) as f32 / 32768.0 } else { 0.0 };
        for i in (0..na.max(nb)).step_by(2) {
            buf.push(sample(&ba, na, i) + sample(&bb, nb, i));
        }
        w.write(&buf);
    }
    w.finish()?;
    fs::rename(&tmp, out)
}

/// As much as there is, up to the buffer's size.
fn fill(r: &mut impl std::io::Read, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match r.read(&mut buf[n..])? {
            0 => break,
            k => n += k,
        }
    }
    Ok(n)
}

/// 16-bit PCM from any ordinary WAV: plain or "extensible" format, extra chunks (afconvert adds FLLR
/// padding) skipped. Mono expected; more channels are averaged.
fn pcm16(b: &[u8]) -> Option<Vec<f32>> {
    if b.len() < 12 || &b[0..4] != b"RIFF" || &b[8..12] != b"WAVE" { return None; }
    let u16le = |i: usize| u16::from_le_bytes([b[i], b[i + 1]]);
    let u32le = |i: usize| u32::from_le_bytes([b[i], b[i + 1], b[i + 2], b[i + 3]]);
    let (mut i, mut channels) = (12usize, 0u16);
    while i + 8 <= b.len() {
        let (id, len) = (&b[i..i + 4], u32le(i + 4) as usize);
        let body = i + 8;
        let end = body.checked_add(len)?.min(b.len());
        if id == b"fmt " && len >= 16 {
            let tag = u16le(body);
            let bits = u16le(body + 14);
            // 1 = PCM; 0xFFFE = extensible, whose sub-format must be PCM too
            let pcm = tag == 1 || (tag == 0xFFFE && len >= 26 && u16le(body + 24) == 1);
            if !pcm || bits != 16 { return None; }
            channels = u16le(body + 2).max(1);
        } else if id == b"data" {
            if channels == 0 { return None; }
            let c = channels as usize;
            let frames = b[body..end].chunks_exact(2 * c);
            let out: Vec<f32> = frames.map(|f| f.chunks_exact(2).map(|s| i16::from_le_bytes([s[0], s[1]]) as f32 / 32768.0).sum::<f32>() / c as f32).collect();
            return if out.is_empty() { None } else { Some(out) };
        }
        i = end + (len & 1); // chunks are padded to even lengths
    }
    None
}

#[cfg(test)]
mod tests {
    use super::pcm16;

    fn chunk(id: &[u8], body: &[u8]) -> Vec<u8> {
        let mut v = id.to_vec();
        v.extend((body.len() as u32).to_le_bytes());
        v.extend(body);
        if body.len() % 2 == 1 { v.push(0); }
        v
    }
    fn wav(fmt: Vec<u8>, extra: &[u8]) -> Vec<u8> {
        let mut body = b"WAVE".to_vec();
        body.extend(chunk(b"fmt ", &fmt));
        body.extend(chunk(b"FLLR", extra));
        body.extend(chunk(b"data", &[0x00, 0x40, 0x00, 0xC0])); // 0.5, -0.5
        let mut v = b"RIFF".to_vec();
        v.extend((body.len() as u32).to_le_bytes());
        v.extend(body);
        v
    }
    fn fmt(tag: u16, bits: u16, sub: Option<u16>) -> Vec<u8> {
        let mut f = Vec::new();
        f.extend(tag.to_le_bytes());
        f.extend(1u16.to_le_bytes());
        f.extend(16000u32.to_le_bytes());
        f.extend(32000u32.to_le_bytes());
        f.extend(2u16.to_le_bytes());
        f.extend(bits.to_le_bytes());
        if let Some(s) = sub {
            f.extend(22u16.to_le_bytes());
            f.extend(16u16.to_le_bytes());
            f.extend(4u32.to_le_bytes());
            f.extend(s.to_le_bytes());
            f.extend([0u8; 14]);
        }
        f
    }

    #[test]
    fn reads_plain_and_extensible_wavs_with_padding() {
        assert_eq!(pcm16(&wav(fmt(1, 16, None), &[0; 7])), Some(vec![0.5, -0.5]));
        assert_eq!(pcm16(&wav(fmt(0xFFFE, 16, Some(1)), &[0; 4020])), Some(vec![0.5, -0.5]));
        assert_eq!(pcm16(&wav(fmt(0xFFFE, 16, Some(3)), &[])), None); // float inside: not ours
        assert_eq!(pcm16(&wav(fmt(1, 24, None), &[])), None);
        assert_eq!(pcm16(b"RIFF\x04\0\0\0WAVE"), None);
        assert_eq!(pcm16(b"not a wav at all"), None);
    }

    use super::*;

    #[test]
    fn audio_is_mixed_whole() {
        let dir = std::env::temp_dir().join(format!("rp-mix-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let (a, b, out) = (dir.join("a.wav"), dir.join("b.wav"), dir.join("out.wav"));
        let mut w = crate::wav::Writer::create(&a).unwrap();
        w.write(&vec![0.25; 40_000]);
        w.finish().unwrap();
        let mut w = crate::wav::Writer::create(&b).unwrap();
        w.write(&vec![0.5; 70_001]);
        w.finish().unwrap();
        mix(&a, &b, &out).unwrap();
        let got = Wave::read(&out.to_string_lossy()).unwrap();
        let s = got.samples();
        assert_eq!((got.sample_rate(), s.len()), (16_000, 70_001));
        assert!((s[0] - 0.75).abs() < 0.001 && (s[39_999] - 0.75).abs() < 0.001 && (s[40_000] - 0.5).abs() < 0.001 && (s[70_000] - 0.5).abs() < 0.001);
        assert!(!dir.join("out.part").exists());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn whisper_transcripts_are_read() {
        let j = r#"{"transcription":[{"offsets":{"from":0,"to":2500},"text":" Goeie môre, kan ons begin?"},{"offsets":{"from":2600,"to":3000},"text":" [BLANK_AUDIO]"},{"offsets":{"from":3100,"to":4000},"text":"(musiek)"},{"offsets":{"from":4000,"to":6200},"text":" Yes, let's go."}]}"#;
        let l = parse_whisper(j).unwrap();
        assert_eq!(l, vec![(0.0, 2.5, "Goeie môre, kan ons begin?".to_string()), (4.0, 6.2, "Yes, let's go.".to_string())]);
        assert!(parse_whisper("nope").is_err());
        assert!(parse_whisper("{}").unwrap().is_empty());
        assert_eq!(slice(&[0.0; 16_000], 0.5, 9.0).len(), 8000);
        assert_eq!(slice(&[0.0; 10], 5.0, 1.0).len(), 0);
        assert_eq!(minutes(75.4), "1:15");
        assert_eq!(minutes(3725.0), "1h 02m");
    }

    #[test]
    fn gaps_are_filled_only_past_the_tolerance() {
        assert_eq!(gap(0, -1.0), 0);
        assert_eq!(gap(16_000, 1.1), 0);
        assert_eq!(gap(16_000, 2.0), 16_000);
    }

    /// Real speech through the whole path (48 kHz in, phrases, text):
    /// RP_TEST_MODELS=<models folder> cargo test -- --nocapture
    #[test]
    fn transcribes_speech() {
        let Some(models) = std::env::var_os("RP_TEST_MODELS").map(PathBuf::from) else { return };
        let wav = Wave::read(&models.join("parakeet-v3/test_wavs/en.wav").to_string_lossy()).expect("test wav");
        let up = LinearResampler::create(wav.sample_rate(), 48_000).unwrap().resample(wav.samples(), true);
        let mut w = Writer::new(&models).unwrap();
        let mut track = Track::new(&models).unwrap();
        let began = Instant::now();
        let mut phrases = Vec::new();
        for (i, c) in up.chunks(480).enumerate() {
            phrases.extend(track.capture(48_000, 5.0 + i as f64 * 0.01, c)); // starts 5 s in
        }
        phrases.extend(track.finish());
        for p in phrases {
            if let Some(l) = w.add(Src::Mac, p) {
                print!("{}", l.md());
            }
        }
        println!("{:.1} s of speech in {:.1} s", up.len() as f64 / 48_000.0, began.elapsed().as_secs_f64());
        assert!(!w.lines.is_empty() && w.lines.iter().all(|l| l.t >= 4.5 && l.who == "Speaker 1"));
        // the same sound in the microphone is the speakers' echo, not you
        let (t, end) = w.heard[0];
        assert!(w.add(Src::Mic, (t, vec![0.1; ((end - t) * RATE as f64) as usize])).is_none());
    }
}
