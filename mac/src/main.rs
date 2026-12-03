//! ResourcePill for macOS: lives in the notch. Closed it is just the notch with two small readouts;
//! point at it and it flows open to show CPU, RAM, GPU, disk, network and meeting recording with
//! live transcription. Right-click (or use the menu bar) for the menu.
// Also builds on Windows, only so the drawing and the recogniser can be tested there.

#[path = "../../src/catalog.rs"]
#[allow(dead_code)] // shared with Windows, which uses more of it
mod catalog;
mod fluid;
#[cfg(target_os = "macos")]
mod mac;
mod scribe;
#[path = "../../scribe/src/wav.rs"]
mod wav;
mod stats;

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use eframe::egui::{self, Align2, Color32, FontFamily, FontId, Painter, Pos2, Rect, Sense, Stroke, Vec2, pos2, vec2};
use fluid::Spring;
use scribe::{Ev, Recorder};
use stats::{Stats, rate};
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{TrayIcon, TrayIconBuilder};

// macOS system colours (dark)
const FG: Color32 = Color32::WHITE;
const RED: Color32 = Color32::from_rgb(0xFF, 0x45, 0x3A);
const ACCENT: [Color32; 4] = [
    Color32::from_rgb(0x64, 0xD2, 0xFF),
    Color32::from_rgb(0xBF, 0x5A, 0xF2),
    Color32::from_rgb(0x30, 0xD1, 0x58),
    Color32::from_rgb(0xFF, 0x9F, 0x0A),
];
const YOU: Color32 = Color32::from_rgb(0x64, 0xD2, 0xFF);
const OTHERS: Color32 = Color32::from_rgb(0xFF, 0xD6, 0x0A);

/// The window never changes size (only the shape drawn in it does), so motion stays smooth.
const WIN: Vec2 = vec2(740.0, 360.0);
const OPEN_W: f32 = 600.0;
const OPEN_H: f32 = 104.0; // below the notch
const TEXT_H: f32 = 118.0; // the transcript, below that
const CAPTION_W: f32 = 460.0;
const CAPTION_H: f32 = 46.0;
const EAR: f32 = 46.0; // each side of the closed notch
const EAR_REC: f32 = 70.0;
const LABELS: [&str; 4] = ["CPU", "RAM", "GPU", "DISK"];
const TICK: Duration = Duration::from_secs(1);
const CAPTION_FOR: Duration = Duration::from_secs(5);
const OPEN_AFTER: Duration = Duration::from_millis(90); // passing over it does not open it
const CLOSE_AFTER: Duration = Duration::from_millis(260);

fn dim(a: f32) -> Color32 {
    FG.gamma_multiply(a.clamp(0.0, 1.0))
}

#[derive(Clone, Copy, PartialEq)]
enum Rec {
    Off,
    Preparing, // downloading models
    Live(Instant),
    Finishing,
}

enum Act {
    Record,
    Captions,
    Transcript,
    Folder,
    Quit,
}

#[derive(Clone, Copy, PartialEq)]
enum Shape {
    Closed,
    Caption, // one line of text under the notch
    Open,
}

/// Everything that moves.
#[derive(Default)]
struct Motion {
    half: Spring,
    height: Spring,
    radius: Spring,
    flare: Spring,
    open: Spring,    // 0..1, the open contents
    caption: Spring, // 0..1, the caption
    ears: Spring,    // 0..1, the closed readouts
    rings: [Spring; 4],
}

struct App {
    stats: Stats,
    rec: Rec,
    recorder: Option<Recorder>,
    lines: VecDeque<(String, String)>,
    status: String,
    news: Option<Instant>, // when the caption last got something to say
    transcript: Option<PathBuf>,
    captions: bool,
    notch: Vec2,
    shape: Shape,
    motion: Motion,
    started: bool,
    over_since: Option<Instant>,
    away_since: Option<Instant>,
    bars: VecDeque<f32>,
    bars_at: Instant,
    acts: mpsc::Receiver<Act>,
    menu: Menu,
    m_record: MenuItem,
    m_captions: CheckMenuItem,
    m_transcript: MenuItem,
    tray: Option<TrayIcon>,
    tray_title: String,
    #[cfg(target_os = "macos")]
    mac: Option<mac::Notch>,
    #[cfg(target_os = "macos")]
    awake: Option<mac::Awake>,
}

impl App {
    fn new(cc: &eframe::CreationContext) -> Result<Self, Box<dyn std::error::Error + Send + Sync>> {
        fonts(&cc.egui_ctx);
        let m_record = MenuItem::with_id("record", "Start Recording", true, None);
        let m_captions = CheckMenuItem::with_id("captions", "Live Captions Under the Notch", true, true, None);
        let m_transcript = MenuItem::with_id("transcript", "Open Last Transcript", false, None);
        let folder = MenuItem::with_id("folder", "Show Recordings in Finder", true, None);
        let quit = MenuItem::with_id("quit", "Quit ResourcePill", true, None);
        let (sep1, sep2) = (PredefinedMenuItem::separator(), PredefinedMenuItem::separator());
        let menu = Menu::with_items(&[&m_record, &m_captions, &sep1, &m_transcript, &folder, &sep2, &quit])?;
        let (tx, acts) = mpsc::channel();
        let ctx = cc.egui_ctx.clone();
        MenuEvent::set_event_handler(Some(Arc::new(move |e: MenuEvent| {
            let act = match e.id.0.as_str() {
                "record" => Act::Record,
                "captions" => Act::Captions,
                "transcript" => Act::Transcript,
                "folder" => Act::Folder,
                _ => Act::Quit,
            };
            let _ = tx.send(act);
            ctx.request_repaint();
        })));
        let tray = if cfg!(target_os = "macos") { TrayIconBuilder::new().with_menu(Box::new(menu.clone())).with_title("◉").build().ok() } else { None };
        Ok(App {
            stats: Stats::new()?,
            rec: Rec::Off,
            recorder: None,
            lines: VecDeque::new(),
            status: String::new(),
            news: None,
            transcript: None,
            captions: true,
            notch: vec2(185.0, 32.0),
            shape: Shape::Closed,
            motion: Motion::default(),
            started: false,
            over_since: None,
            away_since: None,
            bars: vec![0.0; 7].into(),
            bars_at: Instant::now(),
            acts,
            menu,
            m_record,
            m_captions,
            m_transcript,
            tray,
            tray_title: String::new(),
            #[cfg(target_os = "macos")]
            mac: mac::Notch::new(cc, &cc.egui_ctx, WIN),
            #[cfg(target_os = "macos")]
            awake: None,
        })
    }

    // ---------- recording ----------

    fn set_rec(&mut self, r: Rec) {
        self.rec = r;
        self.m_record.set_text(match r {
            Rec::Off => "Start Recording",
            Rec::Preparing => "Cancel",
            Rec::Live(_) => "Stop Recording",
            Rec::Finishing => "Saving…",
        });
        self.m_record.set_enabled(r != Rec::Finishing);
        #[cfg(target_os = "macos")]
        {
            self.awake = (r != Rec::Off).then(|| self.awake.take().unwrap_or_else(mac::Awake::new));
        }
    }

    fn say(&mut self, s: impl Into<String>) {
        self.status = s.into();
        self.news = Some(Instant::now());
    }

    fn toggle_record(&mut self, ctx: &egui::Context) {
        match self.rec {
            Rec::Off => {
                self.lines.clear();
                self.say("Getting ready…");
                let c = ctx.clone();
                self.recorder = Some(Recorder::start(move || c.request_repaint()));
                self.set_rec(Rec::Preparing);
            }
            Rec::Preparing | Rec::Live(_) => {
                if let Some(r) = &self.recorder {
                    r.stop();
                }
                self.say("Saving…");
                self.set_rec(Rec::Finishing);
            }
            Rec::Finishing => {}
        }
    }

    fn recorder_events(&mut self) {
        while let Some(e) = self.recorder.as_ref().and_then(|r| r.events.try_recv().ok()) {
            match e {
                Ev::Status(s) => self.say(s),
                Ev::Download(name, mb, total) => self.say(scribe::downloading(&name, mb, total)),
                Ev::Live => {
                    if self.rec == Rec::Preparing {
                        self.set_rec(Rec::Live(Instant::now()));
                        self.say("");
                        self.news = None;
                    }
                }
                Ev::Line(who, text) => {
                    self.lines.push_back((who, text));
                    if self.lines.len() > 12 {
                        self.lines.pop_front();
                    }
                    if matches!(self.rec, Rec::Live(_)) {
                        self.status.clear(); // a warning has been up long enough
                    }
                    self.news = Some(Instant::now());
                }
                Ev::Saved(p) => {
                    self.say("Saved. Click here to open the transcript.");
                    self.transcript = Some(p);
                    self.m_transcript.set_enabled(true);
                    self.finished();
                }
                Ev::Failed(e) => {
                    self.say(e);
                    self.finished();
                }
            }
        }
    }

    fn finished(&mut self) {
        self.recorder = None;
        self.set_rec(Rec::Off);
    }

    fn act(&mut self, ctx: &egui::Context, a: Act) {
        match a {
            Act::Record => self.toggle_record(ctx),
            Act::Captions => self.captions = self.m_captions.is_checked(),
            Act::Transcript => {
                if let Some(p) = &self.transcript {
                    open(p);
                }
            }
            Act::Folder => {
                let d = scribe::recordings_dir();
                let _ = std::fs::create_dir_all(&d);
                open(&d);
            }
            Act::Quit => ctx.send_viewport_cmd(egui::ViewportCommand::Close),
        }
    }

    fn elapsed(&self) -> Option<String> {
        match self.rec {
            Rec::Live(t) => Some(format!("{:02}:{:02}", t.elapsed().as_secs() / 60, t.elapsed().as_secs() % 60)),
            _ => None,
        }
    }

    // ---------- shape and motion ----------

    fn has_text(&self) -> bool {
        self.rec != Rec::Off || !self.lines.is_empty() || !self.status.is_empty()
    }

    fn ear(&self) -> f32 {
        if self.rec == Rec::Off { EAR } else { EAR_REC }
    }

    fn closed_size(&self) -> Vec2 {
        vec2(self.notch.x + 2.0 * self.ear(), self.notch.y)
    }

    /// Open under the mouse, after a moment; a caption when there is news; otherwise just the notch.
    fn decide(&mut self, mouse: Option<Pos2>) {
        let m = &self.motion;
        let (half, h) = match self.shape {
            Shape::Open => (m.half.x, m.height.x),
            // the caption itself lets clicks through: only the notch part opens it
            _ => (self.closed_size().x / 2.0, self.notch.y),
        };
        let over = mouse.is_some_and(|p| fluid::inside(p, WIN.x / 2.0, half, h, if self.shape == Shape::Open { 6.0 } else { 0.0 }));
        let now = Instant::now();
        if over {
            self.away_since = None;
            let since = *self.over_since.get_or_insert(now);
            if self.shape != Shape::Open && since.elapsed() >= OPEN_AFTER {
                self.shape = Shape::Open;
                #[cfg(target_os = "macos")]
                mac::tap();
            }
        } else {
            self.over_since = None;
            let since = *self.away_since.get_or_insert(now);
            if self.shape != Shape::Open || since.elapsed() >= CLOSE_AFTER {
                let busy = matches!(self.rec, Rec::Preparing | Rec::Finishing);
                let fresh = self.news.is_some_and(|t| t.elapsed() < CAPTION_FOR);
                let something = !self.status.is_empty() || !self.lines.is_empty();
                // progress and results always show; what people say only with captions on
                let wanted = self.captions || !self.status.is_empty();
                self.shape = if something && wanted && (busy || fresh) { Shape::Caption } else { Shape::Closed };
            }
        }
    }

    /// Returns true while anything is moving.
    fn animate(&mut self, dt: f32, still: bool) -> bool {
        let n = self.notch;
        let (size, radius, flare) = match self.shape {
            Shape::Closed => (self.closed_size(), 10.0, 5.0),
            Shape::Caption => (vec2(CAPTION_W.max(n.x + 2.0 * EAR_REC), n.y + CAPTION_H), 22.0, 8.0),
            Shape::Open => (vec2(OPEN_W, n.y + OPEN_H + if self.has_text() { TEXT_H } else { 0.0 }), 32.0, 12.0),
        };
        let on = |s: Shape| if self.shape == s { 1.0 } else { 0.0 };
        let (open, caption, ears) = (on(Shape::Open), on(Shape::Caption), 1.0 - on(Shape::Open));
        // opening has a touch of bounce; closing settles without one
        let (resp, damp) = if self.shape == Shape::Closed { (0.34, 1.0) } else { (0.42, 0.76) };
        // contents fade out ahead of the shape and in just behind it
        let fade = |t: f32| if t > 0.5 { 0.36 } else { 0.16 };
        let fracs = self.stats.frac;
        let m = &mut self.motion;
        if still || !self.started {
            self.started = true;
            for (s, t) in [(&mut m.half, size.x / 2.0), (&mut m.height, size.y), (&mut m.radius, radius), (&mut m.flare, flare), (&mut m.open, open), (&mut m.caption, caption), (&mut m.ears, ears)] {
                s.jump(t);
            }
            for (s, f) in m.rings.iter_mut().zip(fracs) {
                s.jump(f.unwrap_or(0.0));
            }
            return false;
        }
        let mut moving = m.half.step(size.x / 2.0, dt, resp, damp);
        moving |= m.height.step(size.y, dt, resp, damp);
        moving |= m.radius.step(radius, dt, resp, 1.0);
        moving |= m.flare.step(flare, dt, resp, 1.0);
        moving |= m.open.step(open, dt, fade(open), 1.0);
        moving |= m.caption.step(caption, dt, fade(caption), 1.0);
        moving |= m.ears.step(ears, dt, fade(ears), 1.0);
        for (s, f) in m.rings.iter_mut().zip(fracs) {
            let f = f.unwrap_or(0.0);
            if self.shape == Shape::Open {
                moving |= s.step(f, dt, 0.5, 1.0);
            } else {
                s.jump(f); // closed: no reason to redraw for half a second every second
            }
        }
        moving
    }

    // ---------- drawing ----------

    fn draw(&self, p: &Painter, rec_hover: bool, menu_hover: bool) {
        let m = &self.motion;
        let cx = WIN.x / 2.0;
        let (half, h) = (m.half.x.max(1.0), m.height.x.max(1.0));
        let shape = Rect::from_min_max(pos2(cx - half, 0.0), pos2(cx + half, h));
        let lift = ((h - self.notch.y) / 60.0).clamp(0.0, 1.0);
        if lift > 0.01 {
            let s = egui::Shadow { offset: [0, 6], blur: 26, spread: 0, color: Color32::from_black_alpha((110.0 * lift) as u8) };
            p.add(s.as_shape(shape, m.radius.x));
        }
        p.add(fluid::notch(cx, half, h, m.radius.x, m.flare.x, 1.0 / p.pixels_per_point(), Color32::BLACK));
        let p = p.with_clip_rect(shape);
        self.draw_ears(&p, shape, m.ears.x);
        if m.caption.x > 0.01 {
            self.draw_caption(&p, m.caption.x);
        }
        if m.open.x > 0.01 {
            self.draw_open(&p, m.open.x, rec_hover, menu_hover);
        }
    }

    /// Either side of the closed notch: CPU and RAM, or the timer and moving bars while recording.
    fn draw_ears(&self, p: &Painter, shape: Rect, a: f32) {
        if a < 0.01 {
            return;
        }
        let mid = self.notch.y / 2.0;
        if self.rec == Rec::Off {
            for (i, x) in [(0, shape.left() + 25.0), (1, shape.right() - 25.0)] {
                let v = self.stats.frac[i].unwrap_or(0.0);
                ring(p, pos2(x, mid), 7.0, 2.5, v, if v >= 0.9 { RED } else { ACCENT[i] }, a);
            }
            return;
        }
        let pulse = match self.rec {
            Rec::Live(t) => 0.65 + 0.35 * (t.elapsed().as_secs_f32() * 3.0).cos(),
            _ => 0.5,
        };
        p.circle_filled(pos2(shape.left() + 18.0, mid), 4.0, RED.gamma_multiply(pulse * a));
        p.text(pos2(shape.left() + 28.0, mid), Align2::LEFT_CENTER, self.elapsed().unwrap_or("…".into()), bold(12.0), dim(0.95 * a));
        self.draw_bars(p, pos2(shape.right() - 34.0, mid), 16.0, a);
    }

    fn draw_bars(&self, p: &Painter, c: Pos2, tall: f32, a: f32) {
        let n = self.bars.len() as f32;
        for (i, &v) in self.bars.iter().enumerate() {
            let x = c.x + (i as f32 - (n - 1.0) / 2.0) * 5.0;
            p.rect_filled(Rect::from_center_size(pos2(x, c.y), vec2(2.5, 2.5 + (tall - 2.5) * v)), 1.25, RED.gamma_multiply(a));
        }
    }

    fn draw_caption(&self, p: &Painter, a: f32) {
        let y = self.notch.y + CAPTION_H / 2.0 - 3.0 - 6.0 * (1.0 - a); // slides down into place
        let w = CAPTION_W - 48.0;
        let (who, line) = match self.lines.back() {
            _ if !self.status.is_empty() => ("", self.status.as_str()),
            Some((w, l)) => (w.as_str(), l.as_str()),
            None => return,
        };
        let mut job = speech(who, line, 13.0, a);
        job.wrap.max_width = w;
        // a long sentence shows its end, the part just said
        let g = p.layout_job(job);
        let band = Rect::from_min_max(pos2(0.0, self.notch.y), pos2(WIN.x, self.notch.y + CAPTION_H - 6.0));
        let top = (y - g.size().y / 2.0).min(band.bottom() - g.size().y);
        p.with_clip_rect(p.clip_rect().intersect(band)).galley(pos2(WIN.x / 2.0 - g.size().x / 2.0, top), g, FG);
    }

    fn draw_open(&self, p: &Painter, a: f32, rec_hover: bool, menu_hover: bool) {
        let slide = -10.0 * (1.0 - a);
        let left = (WIN.x - OPEN_W) / 2.0;
        let mid = self.notch.y / 2.0;
        // beside the notch
        let now = chrono::Local::now();
        let r = p.text(pos2(left + 28.0, mid), Align2::LEFT_CENTER, now.format("%H:%M").to_string(), bold(13.0), dim(a));
        p.text(pos2(r.right() + 8.0, mid), Align2::LEFT_CENTER, now.format("%a %-d %b").to_string(), text(11.5), dim(0.55 * a));
        let dots = menu_button(self.notch).center();
        for dx in [-5.0, 0.0, 5.0] {
            p.circle_filled(dots + vec2(dx, 0.0), 1.6, dim(if menu_hover { 1.0 } else { 0.6 } * a));
        }
        // the four rings
        let y = self.notch.y + OPEN_H / 2.0 - 4.0 + slide;
        for (i, name) in LABELS.iter().enumerate() {
            let x = left + 52.0 + i as f32 * 82.0;
            let v = self.stats.frac[i];
            let hot = v.is_some_and(|v| v >= 0.9);
            let c = pos2(x, y - 6.0);
            ring(p, c, 23.0, 4.5, self.motion.rings[i].x, if hot { RED } else { ACCENT[i] }, a);
            p.text(c, Align2::CENTER_CENTER, v.map_or("–".into(), |v| format!("{:.0}%", v * 100.0)), bold(12.5), if hot { RED.gamma_multiply(a) } else { dim(a) });
            p.text(pos2(x, y + 30.0), Align2::CENTER_CENTER, name, text(10.0), dim(0.55 * a));
        }
        // network
        let x = left + 366.0;
        for (dy, up, v) in [(-17.0, false, self.stats.down), (5.0, true, self.stats.up)] {
            arrow(p, pos2(x, y + dy), up, if up { ACCENT[1] } else { ACCENT[0] }.gamma_multiply(a));
            p.text(pos2(x + 11.0, y + dy), Align2::LEFT_CENTER, rate(v), text(12.0), dim(0.95 * a));
        }
        p.text(pos2(x + 30.0, y + 30.0), Align2::CENTER_CENTER, "NETWORK", text(10.0), dim(0.55 * a));
        // record button
        let b = record_button(self.notch).translate(vec2(0.0, slide));
        let live = matches!(self.rec, Rec::Live(_));
        let fill = if live { RED.gamma_multiply(if rec_hover { 1.0 } else { 0.88 } * a) } else { dim(if rec_hover { 0.24 } else { 0.14 } * a) };
        p.rect_filled(b, b.height() / 2.0, fill);
        let c = pos2(b.left() + 21.0, b.center().y);
        if live {
            p.rect_filled(Rect::from_center_size(c, Vec2::splat(10.0)), 3.0, dim(a));
        } else {
            p.circle_filled(c, 5.5, RED.gamma_multiply(if self.rec == Rec::Off { 1.0 } else { 0.5 } * a));
        }
        let word = match self.rec {
            Rec::Off => "Record".into(),
            Rec::Preparing => "Cancel".into(),
            Rec::Finishing => "Saving".into(),
            Rec::Live(_) => self.elapsed().unwrap_or_default(),
        };
        p.text(c + vec2(14.0, 0.0), Align2::LEFT_CENTER, word, bold(13.0), dim(a));
        if self.has_text() {
            self.draw_transcript(p, a, slide);
        }
    }

    fn draw_transcript(&self, p: &Painter, a: f32, slide: f32) {
        let r = transcript_area(self.notch).translate(vec2(0.0, slide));
        p.rect_filled(r, 16.0, dim(0.09 * a));
        let body = r.shrink2(vec2(16.0, 11.0));
        let clip = p.with_clip_rect(p.clip_rect().intersect(body));
        // newest at the bottom, older lines cut off at the top
        let mut y = body.bottom();
        if !self.status.is_empty() {
            let g = p.layout(self.status.clone(), text(12.5), dim(0.75 * a), body.width());
            y -= g.size().y;
            clip.galley(pos2(body.left(), y), g, FG);
            y -= 4.0;
        } else if self.lines.is_empty() {
            clip.text(body.center(), Align2::CENTER_CENTER, "Listening…", text(13.0), dim(0.5 * a));
        }
        for (who, line) in self.lines.iter().rev() {
            if y <= body.top() {
                break;
            }
            let mut job = speech(who, line, 12.5, a);
            job.wrap.max_width = body.width();
            let g = p.layout_job(job);
            y -= g.size().y;
            clip.galley(pos2(body.left(), y), g, FG);
            y -= 4.0;
        }
    }
}

fn record_button(notch: Vec2) -> Rect {
    Rect::from_min_size(pos2((WIN.x + OPEN_W) / 2.0 - 132.0, notch.y + OPEN_H / 2.0 - 25.0), vec2(106.0, 38.0))
}

fn menu_button(notch: Vec2) -> Rect {
    Rect::from_center_size(pos2((WIN.x + OPEN_W) / 2.0 - 38.0, notch.y / 2.0), vec2(34.0, 24.0))
}

fn transcript_area(notch: Vec2) -> Rect {
    Rect::from_min_size(pos2((WIN.x - OPEN_W) / 2.0 + 18.0, notch.y + OPEN_H), vec2(OPEN_W - 36.0, TEXT_H - 18.0))
}

fn speech(who: &str, line: &str, size: f32, a: f32) -> egui::text::LayoutJob {
    let mut job = egui::text::LayoutJob::default();
    if !who.is_empty() {
        let col = if who == "You" { YOU } else { OTHERS };
        job.append(&format!("{who}  "), 0.0, egui::TextFormat::simple(bold(size), col.gamma_multiply(a)));
    }
    job.append(line, 0.0, egui::TextFormat::simple(text(size), dim(0.95 * a)));
    job
}

fn open(p: &Path) {
    let _ = std::process::Command::new("/usr/bin/open").arg(p).spawn();
}

fn text(size: f32) -> FontId {
    FontId::proportional(size)
}

fn bold(size: f32) -> FontId {
    FontId::new(size, FontFamily::Name("bold".into()))
}

/// The Mac's own San Francisco font, in medium and semibold; egui's font if it is not there.
fn fonts(ctx: &egui::Context) {
    let mut f = egui::FontDefinitions::default();
    let fallback = f.families[&FontFamily::Proportional].clone();
    let sf = std::fs::read("/System/Library/Fonts/SFNS.ttf").ok();
    for (name, weight, family) in [("sf", 450.0, FontFamily::Proportional), ("sf-bold", 650.0, FontFamily::Name("bold".into()))] {
        let mut list = fallback.clone();
        if let Some(bytes) = &sf {
            let mut d = egui::FontData::from_owned(bytes.clone());
            d.tweak.coords = egui::epaint::text::VariationCoords::new([(b"wght", weight)]);
            f.font_data.insert(name.into(), Arc::new(d));
            list.insert(0, name.into());
        }
        f.families.insert(family, list);
    }
    ctx.set_fonts(f);
}

fn ring(p: &Painter, c: Pos2, r: f32, w: f32, v: f32, col: Color32, a: f32) {
    p.circle_stroke(c, r, Stroke::new(w, dim(0.16 * a)));
    let v = v.clamp(0.0, 1.0);
    let n = (v * 72.0).ceil() as usize;
    if n == 0 {
        return;
    }
    // solid, darkened towards the black notch: see-through ends would show where they overlap
    let k = a.clamp(0.0, 1.0);
    let [r8, g8, b8, _] = col.to_array().map(|c| (c as f32 * k) as u8);
    let col = Color32::from_rgb(r8, g8, b8);
    let at = |i: usize| c + r * Vec2::angled(v * std::f32::consts::TAU * i as f32 / n as f32 - std::f32::consts::FRAC_PI_2);
    p.add(egui::Shape::line((0..=n).map(at).collect(), Stroke::new(w, col)));
    p.circle_filled(at(0), w / 2.0, col); // round ends
    p.circle_filled(at(n), w / 2.0, col);
}

fn arrow(p: &Painter, c: Pos2, up: bool, col: Color32) {
    let d = if up { -1.0 } else { 1.0 };
    let s = Stroke::new(1.6, col);
    let tip = c + vec2(0.0, 4.0 * d);
    p.line_segment([c - vec2(0.0, 4.0 * d), tip], s);
    p.line_segment([tip, tip + vec2(-3.0, -3.0 * d)], s);
    p.line_segment([tip, tip + vec2(3.0, -3.0 * d)], s);
}

impl eframe::App for App {
    fn clear_color(&self, _: &egui::Visuals) -> [f32; 4] {
        [0.0; 4]
    }

    fn ui(&mut self, ui: &mut egui::Ui, _: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        #[cfg(target_os = "macos")]
        if (!self.started || self.stats.last.elapsed() >= TICK)
            && let Some(n) = self.mac.as_ref().and_then(|m| m.place())
        {
            self.notch = n; // the screen may have changed
        }
        if self.stats.last.elapsed() >= TICK {
            self.stats.sample();
        }
        self.recorder_events();
        while let Ok(a) = self.acts.try_recv() {
            self.act(&ctx, a);
        }
        let title = self.elapsed().map_or("◉".into(), |c| format!("● {c}"));
        if title != self.tray_title {
            if let Some(t) = &self.tray {
                t.set_title(Some(&title));
            }
            self.tray_title = title;
        }

        #[cfg(target_os = "macos")]
        let (mouse, still) = (self.mac.as_ref().map(|m| m.mouse()), mac::reduce_motion());
        #[cfg(not(target_os = "macos"))]
        let (mouse, still) = (ctx.input(|i| i.pointer.hover_pos()), false);
        self.decide(mouse);
        let dt = ctx.input(|i| i.stable_dt).min(1.0 / 30.0);
        let moving = self.animate(dt, still);
        let is_open = self.shape == Shape::Open;
        #[cfg(target_os = "macos")]
        {
            let closed = self.closed_size();
            if let Some(m) = &mut self.mac {
                m.click_through(!is_open);
                m.set_hot(closed);
            }
        }

        let (mut rec_hover, mut menu_hover, mut menu) = (false, false, false);
        if is_open {
            let h = self.motion.height.x.max(1.0);
            let full = ui.interact(Rect::from_min_size(pos2(WIN.x / 2.0 - self.motion.half.x, 0.0), vec2(self.motion.half.x * 2.0, h)), egui::Id::unique("notch"), Sense::click());
            menu |= full.secondary_clicked();
            if self.has_text() {
                let t = ui.interact(transcript_area(self.notch), egui::Id::unique("transcript"), Sense::click());
                menu |= t.secondary_clicked();
                if t.clicked() && self.rec == Rec::Off {
                    self.act(&ctx, Act::Transcript);
                }
            }
            let rec = ui.interact(record_button(self.notch), egui::Id::unique("rec"), Sense::click());
            rec.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, if self.rec == Rec::Off { "Start recording" } else { "Stop recording" }));
            let dots = ui.interact(menu_button(self.notch), egui::Id::unique("menu"), Sense::click());
            dots.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Menu"));
            (rec_hover, menu_hover) = (rec.hovered(), dots.hovered());
            menu |= rec.secondary_clicked() || dots.clicked() || dots.secondary_clicked();
            if rec.clicked() {
                self.toggle_record(&ctx);
            }
        }

        if let (Rec::Live(_), Some(r)) = (self.rec, &self.recorder)
            && self.bars_at.elapsed() >= Duration::from_millis(50)
        {
            self.bars_at = Instant::now();
            self.bars.pop_front();
            self.bars.push_back(r.level());
        }
        self.draw(&ui.painter().with_clip_rect(Rect::from_min_size(Pos2::ZERO, WIN)), rec_hover, menu_hover);

        // full speed only while something moves
        let waiting = self.over_since.is_some() || is_open || matches!(self.shape, Shape::Caption);
        if moving {
            ctx.request_repaint();
        } else if waiting || matches!(self.rec, Rec::Live(_)) {
            ctx.request_repaint_after(Duration::from_millis(50));
        } else {
            ctx.request_repaint_after(TICK);
        }

        if menu {
            #[cfg(target_os = "macos")]
            if let Some(m) = &self.mac {
                m.menu(&self.menu);
            }
            #[cfg(not(target_os = "macos"))]
            let _ = &self.menu;
        }
    }
}

fn main() -> eframe::Result {
    let opts = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("ResourcePill")
            .with_inner_size(WIN)
            .with_resizable(false)
            .with_decorations(false)
            .with_transparent(true)
            .with_has_shadow(false)
            .with_active(false)
            .with_window_level(egui::WindowLevel::AlwaysOnTop),
        ..Default::default()
    };
    eframe::run_native("ResourcePill", opts, Box::new(|cc| Ok(Box::new(App::new(cc)?))))
}
