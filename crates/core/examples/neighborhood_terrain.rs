//! Writes the Neighborhood's ground as rows of heights (design m, comma-separated) and
//! prints its range: `cargo run --example neighborhood_terrain -- out.csv`.

use std::io::Write;

use sloppy_core::sim::senda_terrain::terrain;

fn main() -> std::io::Result<()> {
    let start = std::time::Instant::now();
    let ground = terrain();
    println!("solved in {:.1} ms", start.elapsed().as_secs_f64() * 1e3);
    let (heights, nodes) = ground.grid();
    let low = heights.iter().copied().fold(f64::INFINITY, f64::min);
    let high = heights.iter().copied().fold(f64::NEG_INFINITY, f64::max);
    println!("{nodes} nodes a side, {low:.2} to {high:.2} design m");
    if let Some(path) = std::env::args().nth(1) {
        let mut out = std::fs::File::create(path)?;
        for row in heights.chunks(nodes) {
            let row: Vec<String> = row.iter().map(|h| format!("{h:.4}")).collect();
            writeln!(out, "{}", row.join(","))?;
        }
    }
    Ok(())
}
