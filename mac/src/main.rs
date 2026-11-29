// ResourcePill for macOS: the always-on-top pill with CPU, RAM, disk, network and a clock.
// Drag it anywhere; right-click for Quit.
use eframe::egui::{self, Align2, Color32, FontId, Pos2, Rect, Sense, Stroke, Vec2, pos2, vec2};
use std::time::{Duration, Instant};
use sysinfo::{Disks, Networks, System};

// Graphite theme, same colours and sizes as the Windows pill.
const BG: Color32 = Color32::from_rgba_premultiplied(0x15, 0x15, 0x1A, 240);
const FG: Color32 = Color32::WHITE;
const HOT: Color32 = Color32::from_rgb(0xFF, 0x45, 0x3A);
const ACCENT: [Color32; 4] = [
    Color32::from_rgb(0x5A, 0xC8, 0xFA), // CPU
    Color32::from_rgb(0xBF, 0x5A, 0xF2), // RAM
    Color32::from_rgb(0xFF, 0x9F, 0x0A), // DISK
    Color32::from_rgb(0x64, 0xD2, 0xFF), // NET
];
const H: f32 = 42.0;
const PAD: f32 = 6.0;
const CELLS: [(&str, f32); 3] = [("CPU", 84.0), ("RAM", 80.0), ("DISK", 90.0)];
const NET_W: f32 = 98.0;
const CLOCK_W: f32 = 70.0;
const W: f32 = PAD * 2.0 + 84.0 + 80.0 + 90.0 + NET_W + CLOCK_W;
const TICK: Duration = Duration::from_secs(1);

struct Pill {
    sys: System,
    nets: Networks,
    disks: Disks,
    last: Instant,
    frac: [f32; 3], // CPU, RAM, DISK (space used)
    down: f64,      // bytes/s
    up: f64,
}

impl Pill {
    fn new() -> Result<Self, sysinfo::Error> {
        let mut p = Pill { sys: System::new()?, nets: Networks::new_with_refreshed_list()?, disks: Disks::new_with_refreshed_list()?, last: Instant::now(), frac: [0.0; 3], down: 0.0, up: 0.0 };
        p.sample();
        Ok(p)
    }

    fn sample(&mut self) {
        let secs = self.last.elapsed().as_secs_f64().max(0.001);
        self.last = Instant::now();
        self.sys.refresh_cpu_usage();
        self.sys.refresh_memory();
        self.nets.refresh(true);
        self.disks.refresh(true);
        self.frac[0] = self.sys.global_cpu_usage() / 100.0;
        self.frac[1] = ratio(self.sys.used_memory(), self.sys.total_memory());
        // The startup volume ("/"); on APFS it shares free space with the data volume.
        if let Some(d) = self.disks.iter().find(|d| d.mount_point() == std::path::Path::new("/")) {
            self.frac[2] = ratio(d.total_space() - d.available_space(), d.total_space());
        }
        // Skip loopback so local traffic doesn't count as network.
        let (rx, tx) = self.nets.iter().filter(|(n, _)| !n.to_string_lossy().starts_with("lo")).fold((0, 0), |(r, t), (_, d)| (r + d.received(), t + d.transmitted()));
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
        b if b >= 1e3 => format!("{:.0} KB/s", b / 1e3),
        b => format!("{b:.0} B/s"),
    }
}

fn ring(p: &egui::Painter, c: Pos2, r: f32, v: f32, col: Color32) {
    p.circle_stroke(c, r, Stroke::new(2.5, FG.gamma_multiply(0.12)));
    let n = (v.clamp(0.0, 1.0) * 48.0).ceil() as usize;
    if n == 0 {
        return;
    }
    let a0 = -std::f32::consts::FRAC_PI_2;
    let pts = (0..=n).map(|i| {
        let a = a0 + v.clamp(0.0, 1.0) * std::f32::consts::TAU * i as f32 / n as f32;
        c + r * Vec2::angled(a)
    });
    p.add(egui::Shape::line(pts.collect(), Stroke::new(2.5, col)));
}

impl eframe::App for Pill {
    fn clear_color(&self, _: &egui::Visuals) -> [f32; 4] {
        [0.0; 4] // transparent window: only the pill shows
    }

    fn ui(&mut self, ui: &mut egui::Ui, _: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        if self.last.elapsed() >= TICK {
            self.sample();
        }
        ctx.request_repaint_after(TICK);
        egui::CentralPanel::default().frame(egui::Frame::NONE).show(ui, |ui| {
            let full = Rect::from_min_size(Pos2::ZERO, vec2(W, H));
            let resp = ui.interact(full, egui::Id::unique("pill"), Sense::click_and_drag());
            if resp.drag_started() {
                ctx.send_viewport_cmd(egui::ViewportCommand::StartDrag);
            }
            resp.context_menu(|ui| {
                if ui.button("Quit ResourcePill").clicked() {
                    ctx.send_viewport_cmd(egui::ViewportCommand::Close);
                }
            });
            let p = ui.painter();
            p.rect(full, H / 2.0, BG, Stroke::new(1.0, FG.gamma_multiply(0.10)), egui::StrokeKind::Inside);
            let label = FontId::proportional(10.0);
            let value = FontId::proportional(14.0);
            let mut x = PAD;
            for (i, (name, w)) in CELLS.iter().enumerate() {
                ring(p, pos2(x + 19.0, H / 2.0), 9.0, self.frac[i], ACCENT[i]);
                p.text(pos2(x + 34.0, 7.0), Align2::LEFT_TOP, name, label.clone(), ACCENT[i]);
                let col = if self.frac[i] >= 0.9 { HOT } else { FG };
                p.text(pos2(x + 34.0, 18.0), Align2::LEFT_TOP, format!("{:.0}%", self.frac[i] * 100.0), value.clone(), col);
                x += w;
            }
            let net = FontId::proportional(11.0);
            p.text(pos2(x + 12.0, 6.0), Align2::LEFT_TOP, "↓", net.clone(), ACCENT[3]);
            p.text(pos2(x + 12.0, 21.0), Align2::LEFT_TOP, "↑", net.clone(), ACCENT[1]);
            p.text(pos2(x + 25.0, 6.0), Align2::LEFT_TOP, rate(self.down), net.clone(), FG);
            p.text(pos2(x + 25.0, 21.0), Align2::LEFT_TOP, rate(self.up), net, FG);
            x += NET_W;
            let now = chrono::Local::now().format("%H:%M").to_string();
            p.text(pos2(x + CLOCK_W / 2.0, H / 2.0), Align2::CENTER_CENTER, now, FontId::proportional(15.0), FG);
        });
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
            .with_has_shadow(false)
            .with_window_level(egui::WindowLevel::AlwaysOnTop),
        ..Default::default()
    };
    eframe::run_native("ResourcePill", opts, Box::new(|_| Ok(Box::new(Pill::new()?))))
}

#[cfg(test)]
mod tests {
    #[test]
    fn rate_units() {
        assert_eq!(super::rate(512.0), "512 B/s");
        assert_eq!(super::rate(2_500.0), "2 KB/s"); // {:.0} rounds half to even
        assert_eq!(super::rate(3_400_000.0), "3.4 MB/s");
        assert_eq!(super::ratio(1, 0), 0.0);
    }
}
