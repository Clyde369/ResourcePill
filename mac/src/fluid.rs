//! Motion and the notch's outline.

use eframe::egui::{Color32, Mesh, Pos2, pos2};
use std::f32::consts::{FRAC_PI_2, TAU};

/// A damped spring. It keeps its speed when the target changes, so an interrupted motion flows on
/// instead of restarting.
#[derive(Clone, Copy, Default)]
pub struct Spring {
    pub x: f32,
    v: f32,
}

impl Spring {
    /// `response`: roughly seconds to get there; `damping`: 1 = no bounce. Returns true while moving.
    pub fn step(&mut self, target: f32, dt: f32, response: f32, damping: f32) -> bool {
        let w = TAU / response;
        let n = (dt * 480.0).ceil().max(1.0);
        let h = dt / n;
        for _ in 0..n as u32 {
            self.v += (w * w * (target - self.x) - 2.0 * damping * w * self.v) * h;
            self.x += self.v * h;
        }
        // opacities run 0..1 and sizes in points: this is below what either can show
        if (target - self.x).abs() < 0.002 && self.v.abs() < 0.02 {
            *self = Spring { x: target, v: 0.0 };
            return false;
        }
        true
    }

    pub fn jump(&mut self, x: f32) {
        *self = Spring { x, v: 0.0 };
    }
}

/// Right half of the outline as (distance from the centre, y), top to bottom: a small outward
/// flare into the screen's edge, straight sides, round bottom corners.
fn outline(half: f32, h: f32, r: f32, flare: f32) -> Vec<(f32, f32)> {
    const N: usize = 24;
    let flare = flare.clamp(0.0, h * 0.5);
    let r = r.clamp(0.0, (h - flare).min(half));
    let arc = |i: usize| (i as f32 / N as f32 * FRAC_PI_2).sin_cos();
    let mut out = Vec::with_capacity(2 * N + 2);
    for i in (0..=N).rev() {
        let (s, c) = arc(i);
        out.push((half + flare - flare * c, flare - flare * s));
    }
    for i in 0..=N {
        let (s, c) = arc(i);
        out.push((half - r + r * c, h - r + r * s));
    }
    out
}

/// The filled notch, hanging from the top edge at `cx`, with soft (antialiased) edges.
pub fn notch(cx: f32, half: f32, h: f32, r: f32, flare: f32, feather: f32, fill: Color32) -> Mesh {
    let mut m = Mesh::default();
    let line = outline(half, h, r, flare);
    let mut row = |xs: [f32; 4], y: f32, inner: Color32| {
        for (i, x) in xs.into_iter().enumerate() {
            m.colored_vertex(pos2(x, y), if i == 1 || i == 2 { inner } else { Color32::TRANSPARENT });
        }
    };
    for &(d, y) in &line {
        row([cx - d - feather, cx - d, cx + d, cx + d + feather], y, fill);
    }
    let d = line.last().map_or(0.0, |p| p.0);
    row([cx - d - feather, cx - d, cx + d, cx + d + feather], h + feather, Color32::TRANSPARENT);
    for i in 0..line.len() as u32 {
        for c in 0..3 {
            let (a, b) = (i * 4 + c, i * 4 + c + 4);
            m.add_triangle(a, a + 1, b);
            m.add_triangle(a + 1, b + 1, b);
        }
    }
    m
}

/// Is `p` on the notch (with a little slack)?
pub fn inside(p: Pos2, cx: f32, half: f32, h: f32, slack: f32) -> bool {
    (p.x - cx).abs() <= half + slack && p.y <= h + slack && p.y >= -2.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spring_settles_without_blowing_up() {
        for dt in [1.0 / 120.0, 1.0 / 60.0, 1.0 / 20.0] {
            let (mut s, mut top, mut frames) = (Spring::default(), 0.0f32, 0);
            while s.step(100.0, dt, 0.42, 0.74) {
                top = top.max(s.x);
                frames += 1;
                assert!(frames as f32 * dt < 2.0, "never settles at dt {dt}");
            }
            assert_eq!(s.x, 100.0);
            assert!(top > 100.0 && top < 106.0, "bounce {top}"); // a touch of bounce, not a wobble
        }
        let mut s = Spring::default();
        while s.step(1.0, 1.0 / 60.0, 0.3, 1.0) {
            assert!(s.x <= 1.001); // critically damped: no bounce
        }
    }

    #[test]
    fn outline_is_smooth_and_closed() {
        let o = outline(100.0, 60.0, 20.0, 8.0);
        assert!((o[0].0 - 108.0).abs() < 0.01 && o[0].1.abs() < 0.01); // flares into the top edge
        let last = o.last().unwrap();
        assert!((last.0 - 80.0).abs() < 0.01 && (last.1 - 60.0).abs() < 0.01);
        assert!(o.windows(2).all(|w| w[1].1 >= w[0].1 - 1e-3 && w[1].0 <= w[0].0 + 1e-3));
        assert!(outline(5.0, 4.0, 90.0, 90.0).iter().all(|p| p.0.is_finite() && p.0 >= 0.0 && p.1 >= -1e-3)); // squashed
    }
}
