//! ResourcePill for macOS: an always-on-top glass pill with the time, CPU, RAM, GPU, disk and
//! network, plus meeting recording with live transcription.
//! Drag it anywhere; right-click (or use the menu bar) for the menu.
// Also builds on Windows, only so the drawing and the recogniser can be tested there.

#[path = "../../src/catalog.rs"]
#[allow(dead_code)] // shared with Windows, which uses more of it
mod catalog;
#[cfg(target_os = "macos")]
mod mac;
mod scribe;

use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use eframe::egui::{self, Align2, Color32, FontFamily, FontId, Pos2, Rect, Sense, Stroke, Vec2, pos2, vec2};
use scribe::{Ev, Recorder};
use sysinfo::{Disks, Gpus, Networks, System};
use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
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

const H: f32 = 48.0;
const RADIUS: f32 = 24.0;
const CLOCK_W: f32 = 88.0;
const CELL_W: f32 = 78.0;
const NET_W: f32 = 92.0;
const REC_W: f32 = 50.0;
const W: f32 = CLOCK_W + 4.0 * CELL_W + NET_W + REC_W;
const GAP: f32 = 8.0;
const STRIP_H: f32 = 128.0;
const LABELS: [&str; 4] = ["CPU", "RAM", "GPU", "DISK"];
const TICK: Duration = Duration::from_secs(1);

fn dim(a: f32) -> Color32 {
    FG.gamma_multiply(a)
}

struct Stats {
    sys: System,
    nets: Networks,
    disks: Disks,
    gpus: Option<Gpus>,
    last: Instant,
    frac: [Option<f32>; 4], // CPU, RAM, GPU, DISK (space used)
    down: f64,              // bytes/s
    up: f64,
}

impl Stats {
    fn new() -> Result<Self, sysinfo::Error> {
        let mut s = Stats {
            sys: System::new()?,
            nets: Networks::new_with_refreshed_list()?,
            disks: Disks::new_with_refreshed_list()?,
            gpus: Gpus::new_with_refreshed_list().ok(),
            last: Instant::now(),
            frac: [None; 4],
            down: 0.0,
            up: 0.0,
        };
        s.sample();
        Ok(s)
    }

    fn sample(&mut self) {
        let secs = self.last.elapsed().as_secs_f64().max(0.001);
        self.last = Instant::now();
        self.sys.refresh_cpu_usage();
        self.sys.refresh_memory();
        self.nets.refresh(true);
        self.disks.refresh(true);
        self.frac[0] = Some(self.sys.global_cpu_usage() / 100.0);
        self.frac[1] = Some(ratio(self.sys.used_memory(), self.sys.total_memory()));
        self.frac[2] = self.gpus.as_mut().and_then(|g| {
            g.refresh(true);
            g.iter().find_map(|g| g.usage()).map(|u| u / 100.0)
        });
        // The startup volume; on APFS it shares free space with the data volume.
        self.frac[3] = self.disks.iter().find(|d| d.mount_point() == Path::new("/")).map(|d| ratio(d.total_space().saturating_sub(d.available_space()), d.total_space()));
        // Real interfaces only: loopback and VPN tunnels would count the same traffic twice.
        let virt = |n: &str| ["lo", "utun", "awdl", "llw", "bridge"].iter().any(|p| n.starts_with(p));
        let (rx, tx) = self.nets.iter().filter(|(n, _)| !virt(&n.to_string_lossy())).fold((0, 0), |(r, t), (_, d)| (r + d.received(), t + d.transmitted()));
        self.down = rx as f64 / secs;
        self.up = tx as f64 / secs;
    }
}

fn ratio(a: u64, b: u64) -> f32 {
    if b == 0 { 0.0 } else { (a as f64 / b as f64) as f32 }
}

fn rate(b: f64) -> String {
    match b {
        b if b >= 1e9 => format!("{:.1} GB/s", b / 1e9),
        b if b >= 1e6 => format!("{:.1} MB/s", b / 1e6),
        b => format!("{:.0} KB/s", b / 1e3),
    }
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
    Transcript,
    Folder,
    Hide,
    Quit,
}

struct App {
    stats: Stats,
    rec: Rec,
    recorder: Option<Recorder>,
    lines: VecDeque<(String, String)>,
    status: String,
    transcript: Option<PathBuf>,
    strip: bool,
    placed: bool,
    acts: mpsc::Receiver<Act>,
    menu: Menu,
    m_record: MenuItem,
    m_transcript: MenuItem,
    m_strip: MenuItem,
    tray: Option<TrayIcon>,
    tray_title: String,
    #[cfg(target_os = "macos")]
    glass: Option<mac::Glass>,
    #[cfg(target_os = "macos")]
    awake: Option<mac::Awake>,
}

impl App {
    fn new(cc: &eframe::CreationContext) -> Result<Self, Box<dyn std::error::Error + Send + Sync>> {
        fonts(&cc.egui_ctx);
        let m_record = MenuItem::with_id("record", "Start Recording", true, None);
        let m_transcript = MenuItem::with_id("transcript", "Open Last Transcript", false, None);
        let m_strip = MenuItem::with_id("strip", "Hide Transcript Panel", false, None);
        let folder = MenuItem::with_id("folder", "Show Recordings in Finder", true, None);
        let quit = MenuItem::with_id("quit", "Quit ResourcePill", true, None);
        let (sep1, sep2) = (PredefinedMenuItem::separator(), PredefinedMenuItem::separator());
        let menu = Menu::with_items(&[&m_record, &m_strip, &sep1, &m_transcript, &folder, &sep2, &quit])?;
        let (tx, acts) = mpsc::channel();
        let ctx = cc.egui_ctx.clone();
        MenuEvent::set_event_handler(Some(Arc::new(move |e: MenuEvent| {
            let act = match e.id.0.as_str() {
                "record" => Act::Record,
                "transcript" => Act::Transcript,
                "folder" => Act::Folder,
                "strip" => Act::Hide,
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
            transcript: None,
            strip: false,
            placed: false,
            acts,
            menu,
            m_record,
            m_transcript,
            m_strip,
            tray,
            tray_title: String::new(),
            #[cfg(target_os = "macos")]
            glass: mac::Glass::new(cc, vec2(W, H), vec2(W, STRIP_H), RADIUS),
            #[cfg(target_os = "macos")]
            awake: None,
        })
    }

    fn set_strip(&mut self, ctx: &egui::Context, on: bool) {
        if self.strip == on {
            return;
        }
        self.strip = on;
        self.m_strip.set_enabled(on);
        ctx.send_viewport_cmd(egui::ViewportCommand::InnerSize(vec2(W, if on { H + GAP + STRIP_H } else { H })));
        #[cfg(target_os = "macos")]
        if let Some(g) = &self.glass {
            g.show_strip(on);
        }
    }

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

    fn toggle_record(&mut self, ctx: &egui::Context) {
        match self.rec {
            Rec::Off => {
                self.lines.clear();
                self.status = "Getting ready…".into();
                let c = ctx.clone();
                self.recorder = Some(Recorder::start(move || c.request_repaint()));
                self.set_rec(Rec::Preparing);
                self.set_strip(ctx, true);
            }
            Rec::Preparing | Rec::Live(_) => {
                if let Some(r) = &self.recorder {
                    r.stop();
                }
                self.status = "Saving…".into();
                self.set_rec(Rec::Finishing);
            }
            Rec::Finishing => {}
        }
    }

    fn recorder_events(&mut self) {
        while let Some(e) = self.recorder.as_ref().and_then(|r| r.events.try_recv().ok()) {
            match e {
                Ev::Status(s) => self.status = s,
                Ev::Live => {
                    if self.rec == Rec::Preparing {
                        self.set_rec(Rec::Live(Instant::now()));
                        self.status.clear();
                    }
                }
                Ev::Line(who, text) => {
                    self.lines.push_back((who, text));
                    if self.lines.len() > 12 {
                        self.lines.pop_front();
                    }
                }
                Ev::Saved(p) => {
                    self.status = "Saved. Click here to open the transcript.".into();
                    self.transcript = Some(p);
                    self.m_transcript.set_enabled(true);
                    self.finished();
                }
                Ev::Failed(e) => {
                    self.status = e;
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
            Act::Hide => self.set_strip(ctx, false),
            Act::Quit => ctx.send_viewport_cmd(egui::ViewportCommand::Close),
        }
    }

    fn elapsed(&self) -> Option<String> {
        match self.rec {
            Rec::Live(t) => Some(format!("{:02}:{:02}", t.elapsed().as_secs() / 60, t.elapsed().as_secs() % 60)),
            _ => None,
        }
    }

    fn draw_pill(&self, p: &egui::Painter, hover: bool) {
        let mid = H / 2.0;
        surface(p, Rect::from_min_size(Pos2::ZERO, vec2(W, H)));
        let now = chrono::Local::now();
        p.text(pos2(20.0, mid - 7.0), Align2::LEFT_CENTER, now.format("%H:%M").to_string(), bold(16.0), FG);
        p.text(pos2(20.0, mid + 9.5), Align2::LEFT_CENTER, now.format("%a %-d %b").to_string(), text(10.5), dim(0.6));
        let mut x = CLOCK_W;
        p.vline(x - 4.0, 13.0..=H - 13.0, Stroke::new(1.0, dim(0.14)));
        for (i, name) in LABELS.iter().enumerate() {
            let v = self.stats.frac[i];
            let hot = v.is_some_and(|v| v >= 0.9);
            ring(p, pos2(x + 18.0, mid), 10.0, v.unwrap_or(0.0), if hot { RED } else { ACCENT[i] });
            p.text(pos2(x + 35.0, mid - 8.0), Align2::LEFT_CENTER, name, text(10.0), dim(0.6));
            let val = v.map_or("–".into(), |v| format!("{:.0}%", v * 100.0));
            p.text(pos2(x + 35.0, mid + 7.0), Align2::LEFT_CENTER, val, bold(14.0), if hot { RED } else { FG });
            x += CELL_W;
        }
        for (dy, up, v) in [(-8.0, false, self.stats.down), (8.0, true, self.stats.up)] {
            arrow(p, pos2(x + 12.0, mid + dy), up, if up { ACCENT[1] } else { ACCENT[0] });
            p.text(pos2(x + 21.0, mid + dy), Align2::LEFT_CENTER, rate(v), text(11.5), dim(0.95));
        }
        // record button: a red dot, a square while recording
        let c = record_button().center();
        p.circle_filled(c, 15.0, dim(if hover { 0.20 } else { 0.11 }));
        match self.rec {
            Rec::Off => p.circle_filled(c, 6.5, RED),
            Rec::Live(_) => p.rect_filled(Rect::from_center_size(c, Vec2::splat(11.0)), 3.0, RED),
            _ => p.circle_stroke(c, 6.0, Stroke::new(2.0, RED.gamma_multiply(0.7))),
        };
    }

    fn draw_strip(&self, p: &egui::Painter) {
        let r = Rect::from_min_size(pos2(0.0, H + GAP), vec2(W, STRIP_H));
        surface(p, r);
        let inner = r.shrink2(vec2(20.0, 12.0));
        let head = match self.rec {
            Rec::Live(_) => format!("Recording  {}", self.elapsed().unwrap_or_default()),
            Rec::Preparing => "Getting ready".into(),
            Rec::Finishing => "Saving".into(),
            Rec::Off => "Transcript".into(),
        };
        p.text(inner.left_top(), Align2::LEFT_TOP, head, bold(11.0), if matches!(self.rec, Rec::Live(_)) { RED } else { dim(0.6) });
        cross(p, close_button().center());
        // newest at the bottom, older lines cut off at the top
        let body = Rect::from_min_max(pos2(inner.left(), inner.top() + 18.0), inner.max);
        let clip = p.with_clip_rect(body);
        let mut y = body.bottom();
        if !self.status.is_empty() {
            let g = p.layout(self.status.clone(), text(12.0), dim(0.7), body.width());
            y -= g.size().y;
            clip.galley(pos2(body.left(), y), g, FG);
            y -= 4.0;
        } else if self.lines.is_empty() {
            clip.text(body.center(), Align2::CENTER_CENTER, "Listening…", text(13.0), dim(0.5));
        }
        for (who, line) in self.lines.iter().rev() {
            if y <= body.top() {
                break;
            }
            let mut job = egui::text::LayoutJob::default();
            job.wrap.max_width = body.width();
            job.append(&format!("{who}  "), 0.0, egui::TextFormat::simple(bold(12.5), if who == "You" { YOU } else { OTHERS }));
            job.append(line, 0.0, egui::TextFormat::simple(text(12.5), dim(0.95)));
            let g = p.layout_job(job);
            y -= g.size().y;
            clip.galley(pos2(body.left(), y), g, FG);
            y -= 4.0;
        }
    }
}

fn record_button() -> Rect {
    Rect::from_center_size(pos2(W - 27.0, H / 2.0), Vec2::splat(34.0))
}

fn close_button() -> Rect {
    Rect::from_center_size(pos2(W - 24.0, H + GAP + 20.0), Vec2::splat(26.0))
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

/// A dark tint over the glass, with a hairline edge like macOS panels.
fn surface(p: &egui::Painter, r: Rect) {
    let fill = Color32::from_black_alpha(if cfg!(target_os = "macos") { 90 } else { 225 });
    p.rect(r, RADIUS, fill, Stroke::new(1.0, dim(0.18)), egui::StrokeKind::Inside);
}

fn ring(p: &egui::Painter, c: Pos2, r: f32, v: f32, col: Color32) {
    p.circle_stroke(c, r, Stroke::new(3.0, dim(0.14)));
    let v = v.clamp(0.0, 1.0);
    let n = (v * 64.0).ceil() as usize;
    if n == 0 {
        return;
    }
    let at = |i: usize| c + r * Vec2::angled(v * std::f32::consts::TAU * i as f32 / n as f32 - std::f32::consts::FRAC_PI_2);
    p.add(egui::Shape::line((0..=n).map(at).collect(), Stroke::new(3.0, col)));
    p.circle_filled(at(0), 1.5, col); // round ends
    p.circle_filled(at(n), 1.5, col);
}

fn arrow(p: &egui::Painter, c: Pos2, up: bool, col: Color32) {
    let d = if up { -1.0 } else { 1.0 };
    let s = Stroke::new(1.6, col);
    let tip = c + vec2(0.0, 4.0 * d);
    p.line_segment([c - vec2(0.0, 4.0 * d), tip], s);
    p.line_segment([tip, tip + vec2(-3.0, -3.0 * d)], s);
    p.line_segment([tip, tip + vec2(3.0, -3.0 * d)], s);
}

fn cross(p: &egui::Painter, c: Pos2) {
    let s = Stroke::new(1.5, dim(0.6));
    p.line_segment([c - vec2(4.0, 4.0), c + vec2(4.0, 4.0)], s);
    p.line_segment([c + vec2(-4.0, 4.0), c + vec2(4.0, -4.0)], s);
}

impl eframe::App for App {
    fn clear_color(&self, _: &egui::Visuals) -> [f32; 4] {
        [0.0; 4]
    }

    fn ui(&mut self, ui: &mut egui::Ui, _: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        if !self.placed && let Some(m) = ctx.input(|i| i.viewport().monitor_size) {
            self.placed = true; // top centre, under the menu bar
            ctx.send_viewport_cmd(egui::ViewportCommand::OuterPosition(pos2((m.x - W) / 2.0, 46.0)));
        }
        if self.stats.last.elapsed() >= TICK {
            self.stats.sample();
        }
        ctx.request_repaint_after(TICK);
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

        let full = ui.interact(Rect::from_min_size(Pos2::ZERO, vec2(W, H)), egui::Id::unique("pill"), Sense::click_and_drag());
        let rec = ui.interact(record_button(), egui::Id::unique("rec"), Sense::click());
        rec.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, if self.rec == Rec::Off { "Start recording" } else { "Stop recording" }));
        if rec.clicked() {
            self.toggle_record(&ctx);
        }
        if full.drag_started() {
            ctx.send_viewport_cmd(egui::ViewportCommand::StartDrag);
        }
        let mut menu = full.secondary_clicked() || rec.secondary_clicked();
        if self.strip {
            let body = ui.interact(Rect::from_min_size(pos2(0.0, H + GAP), vec2(W, STRIP_H)), egui::Id::unique("strip"), Sense::click());
            let close = ui.interact(close_button(), egui::Id::unique("close"), Sense::click());
            close.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, "Hide transcript panel"));
            menu |= body.secondary_clicked();
            if close.clicked() {
                self.set_strip(&ctx, false);
            } else if body.clicked() && self.rec == Rec::Off && self.transcript.is_some() {
                self.act(&ctx, Act::Transcript);
            }
        }
        let p = ui.painter().with_clip_rect(ctx.content_rect());
        self.draw_pill(&p, rec.hovered());
        if self.strip {
            self.draw_strip(&p);
        }
        if menu {
            #[cfg(target_os = "macos")]
            if let Some(g) = &self.glass {
                g.menu(&self.menu);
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
            .with_inner_size([W, H])
            .with_resizable(false)
            .with_decorations(false)
            .with_transparent(true)
            .with_has_shadow(true)
            .with_window_level(egui::WindowLevel::AlwaysOnTop),
        ..Default::default()
    };
    eframe::run_native("ResourcePill", opts, Box::new(|cc| Ok(Box::new(App::new(cc)?))))
}

#[cfg(test)]
mod tests {
    #[test]
    fn rate_units() {
        assert_eq!(super::rate(512.0), "1 KB/s");
        assert_eq!(super::rate(3_400_000.0), "3.4 MB/s");
        assert_eq!(super::ratio(1, 0), 0.0);
    }
}
