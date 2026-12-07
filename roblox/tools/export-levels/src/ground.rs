//! The original's ground colours worked out on the CPU, for the Roblox port's ground
//! textures. (Being written: see `preview`.)

use std::path::Path;

/// Writes preview PNGs of every ground bake into `dir`.
pub fn preview(dir: &Path) {
    std::fs::create_dir_all(dir).unwrap();
}
