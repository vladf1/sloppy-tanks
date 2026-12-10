//! Prints every level's cover, pickups and scale from crates/core as a Luau module.
//! Positions and sizes stay in the original's metres; the Roblox port converts them.

use std::fmt::Write;

mod bake;
mod encode;
mod game_data;
mod gltf;
mod grade;
mod ground;
mod harbor_surfaces;
mod harbor_water;
mod haze;
mod instancing;
mod labels;
mod meshes;
mod models;
mod native;
mod neighborhood;
mod paint;
mod previews;
mod prints;
mod puffs;
mod ruins;
mod sandstone;
mod water;

use sloppy_core::sim::arena::{CoverDef, PICKUP_LAYOUT, PickupPlacement, box_turn};
use sloppy_core::sim::maps::{ArenaMap, MAPS};
use sloppy_core::sim::senda_layout::SENDA_MAP;
use sloppy_core::sim::stress_test_level::STRESS_TEST_MAP;
use sloppy_core::sim::superstress_level::SUPERSTRESS_MAP;

/// Significant digits the generated modules keep. Values the layouts compute with
/// trigonometry differ in their last digits between macOS's and Linux's maths libraries,
/// so writing every digit made the checked-in modules depend on where they were
/// generated. Roblox keeps positions as 32-bit floats (about 7 digits) anyway.
const SIGNIFICANT_DIGITS: usize = 7;

/// A number as the generated Luau writes it: rounded to `SIGNIFICANT_DIGITS`, in the
/// shortest text that reads back to that, with both zeros as 0.
pub(crate) fn number(value: f64) -> String {
    if value.is_infinite() {
        return if value > 0.0 {
            "math.huge"
        } else {
            "-math.huge"
        }
        .to_string();
    }
    let rounded: f64 = format!("{value:.prec$e}", prec = SIGNIFICANT_DIGITS - 1)
        .parse()
        .expect("a formatted double parses");
    if rounded == 0.0 {
        return "0".to_string();
    }
    let text = format!("{rounded:?}");
    text.strip_suffix(".0").map(str::to_string).unwrap_or(text)
}

fn cover(out: &mut String, cover: &CoverDef) {
    let turn = box_turn(cover.kind, cover.house_plan);
    write!(
        out,
        "\t\t\t{{ kind = \"{:?}\", x = {}, z = {}, w = {}, d = {}, h = {}, hp = {}, color = 0x{:06x}",
        cover.kind,
        number(cover.x),
        number(cover.z),
        number(cover.w),
        number(cover.d),
        number(cover.h),
        number(cover.hp),
        cover.color,
    )
    .unwrap();
    if turn != 0.0 {
        write!(out, ", turn = {}", number(turn)).unwrap();
    }
    if let Some(bays) = cover.timber_bays {
        write!(out, ", bays = {bays}").unwrap();
    }
    if let Some(join) = cover.timber_join {
        write!(
            out,
            ", join = {{ openMin = {}, openMax = {}, post = {} }}",
            join.open_min, join.open_max, join.post
        )
        .unwrap();
    }
    if let Some(plan) = cover.house_plan {
        write!(
            out,
            ", plan = {{ style = {}, street = {}, angle = {}, garage = \"{:?}\" }}",
            plan.style, plan.street, plan.angle, plan.garage
        )
        .unwrap();
    }
    out.push_str(" },\n");
}

fn pickups(out: &mut String, placements: &[PickupPlacement]) {
    out.push_str("\t\tpickups = {\n");
    for placement in placements {
        writeln!(
            out,
            "\t\t\t{{ kind = \"{:?}\", x = {}, z = {} }},",
            placement.kind,
            number(placement.x),
            number(placement.z)
        )
        .unwrap();
    }
    out.push_str("\t\t},\n");
}

fn map(out: &mut String, id: &str, map: &ArenaMap) {
    writeln!(out, "\t{id} = {{").unwrap();
    writeln!(out, "\t\tscale = {},", number(map.scale.unwrap_or(1.0))).unwrap();
    out.push_str("\t\tcover = {\n");
    for entry in (map.layout)() {
        cover(out, &entry);
    }
    out.push_str("\t\t},\n");
    let shared = std::ptr::eq(map.pickups, &PICKUP_LAYOUT[..]);
    if !shared {
        pickups(out, map.pickups);
    }
    out.push_str("\t},\n");
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    // `--ground-preview <dir>` writes the ground bakes as PNGs to look at.
    if let Some(at) = args.iter().position(|arg| arg == "--ground-preview") {
        ground::preview(std::path::Path::new(&args[at + 1]));
        return;
    }
    // `--gltf-tank <out.glb>` writes the Balanced blue tank as a glTF scene, to try
    // uploading a model to Roblox as one asset.
    if let Some(at) = args.iter().position(|arg| arg == "--gltf-tank") {
        meshes::tank_gltf(std::path::Path::new(&args[at + 1]));
        return;
    }
    // `--meshes <dir> <bytes dir> [image uploads]` writes the original's meshes: their
    // index modules under `dir`, and their bytes as binary models under `bytes dir`,
    // leaving out the images `image uploads` (roblox/assets/images.json) has uploaded.
    if let Some(at) = args.iter().position(|arg| arg == "--meshes") {
        let output = encode::Output {
            modules: std::path::PathBuf::from(&args[at + 1]),
            bytes: std::path::PathBuf::from(&args[at + 2]),
        };
        meshes::tanks(&output);
        meshes::covers(&output);
        meshes::scenery(&output);
        meshes::pickups(&output);
        let uploads = args.get(at + 3).map(std::path::Path::new);
        let mut images = bake::images();
        images.push(prints::track_print());
        images.push(puffs::puff());
        images.extend(previews::tank_previews());
        encode::images(&output, &images, uploads);
        return;
    }
    // `--game-data` prints the rules and tuning (GameData.luau) instead.
    if std::env::args().any(|arg| arg == "--game-data") {
        print!("{}", game_data::module());
        return;
    }
    // `--water` prints the water regions (WaterData.luau) instead.
    if std::env::args().any(|arg| arg == "--water") {
        print!("{}", water::module());
        return;
    }
    if std::env::args().any(|arg| arg == "--model-stats") {
        models::report();
        return;
    }
    // `--neighborhood` prints the Neighborhood's scenery (NeighborhoodData.luau) instead.
    if std::env::args().any(|arg| arg == "--neighborhood") {
        print!("{}", neighborhood::module());
        return;
    }
    let mut out = String::new();
    out.push_str(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels from crates/core: do not edit by hand.\n\
         -- Run `bun roblox/tools/export-levels.ts` after a layout changes in the Rust game.\n\
         -- Every level's cover (metres, colours as hex, `turn` in radians about +Y), its\n\
         -- own pickups where it lays them out, and its scale (pickups and spawns multiply\n\
         -- by it; cover is already placed in metres).\n\n\
         return {\n",
    );
    out.push_str("\tsharedPickups = {\n");
    for placement in PICKUP_LAYOUT.iter() {
        writeln!(
            out,
            "\t\t{{ kind = \"{:?}\", x = {}, z = {} }},",
            placement.kind,
            number(placement.x),
            number(placement.z)
        )
        .unwrap();
    }
    out.push_str("\t},\n");
    for (id, entry) in [
        ("Village", &MAPS[0]),
        ("Harbor", &MAPS[1]),
        ("Quarry", &MAPS[2]),
    ] {
        map(&mut out, id, entry);
    }
    map(&mut out, "Neighborhood", &SENDA_MAP);
    map(&mut out, "StressTest", &STRESS_TEST_MAP);
    map(&mut out, "Superstress", &SUPERSTRESS_MAP);
    out.push_str("}\n");
    print!("{out}");
}
