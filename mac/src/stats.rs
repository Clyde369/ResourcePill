//! CPU, RAM, GPU, disk and network, sampled once a second.

use std::path::Path;
use std::time::Instant;

use sysinfo::{Disks, Gpus, Networks, System};

pub struct Stats {
    sys: System,
    nets: Networks,
    disks: Disks,
    gpus: Option<Gpus>,
    pub last: Instant,
    pub frac: [Option<f32>; 4], // CPU, RAM, GPU, DISK (space used)
    pub down: f64,              // bytes/s
    pub up: f64,
}

impl Stats {
    pub fn new() -> Result<Self, sysinfo::Error> {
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

    pub fn sample(&mut self) {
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

pub fn ratio(a: u64, b: u64) -> f32 {
    if b == 0 { 0.0 } else { (a as f64 / b as f64) as f32 }
}

pub fn rate(b: f64) -> String {
    match b {
        b if b >= 1e9 => format!("{:.1} GB/s", b / 1e9),
        b if b >= 1e6 => format!("{:.1} MB/s", b / 1e6),
        b => format!("{:.0} KB/s", b / 1e3),
    }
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
