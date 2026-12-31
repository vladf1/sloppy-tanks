//! Prints every level's cover, pickups and scale from crates/core as a Luau module.
//! Positions and sizes stay in the original's metres; the Roblox port converts them.

use std::fmt::Write;

mod bake;
mod encode;
mod footings;
mod game_data;
mod gltf;
mod grade;
mod grains;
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
mod palette;
mod previews;
mod prints;
mod puffs;
mod relief;
mod ruins;
mod sandstone;
mod simplify;
mod water_tiles;

use sloppy_core::models::stand_height;
use sloppy_core::sim::arena::{CoverDef, PICKUP_LAYOUT, PickupPlacement, box_turn};
use sloppy_core::sim::kinds::CoverKind;
use sloppy_core::sim::maps::{ArenaMap, MAPS};
use sloppy_core::sim::ramming::ThinShape;
use sloppy_core::sim::senda_layout::SENDA_MAP;
use sloppy_core::sim::timber_layout::{TimberWall, timber_parts};

/// Maps supported by the Roblox port, in rotation order.
fn roblox_maps() -> [(&'static str, &'static ArenaMap); 4] {
    [
        ("Village", &MAPS[0]),
        ("Harbor", &MAPS[1]),
        ("Quarry", &MAPS[2]),
        ("Neighborhood", &SENDA_MAP),
    ]
}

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

/// Writes `cover`, standing at height `y` (m); `home` is the index of the house an entry
/// stands before.
fn cover(
    out: &mut String,
    cover: &CoverDef,
    y: f64,
    home: Option<usize>,
    timber: &mut Vec<String>,
) {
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
    // Use the engine's actual tree proportions and post eligibility.
    let shape = ThinShape {
        kind: cover.kind,
        structure: matches!(
            cover.kind,
            CoverKind::Tree
                | CoverKind::House
                | CoverKind::Tower
                | CoverKind::Timber
                | CoverKind::Cargo
        ),
        destructible: cover.hp.is_finite(),
        movable: cover.kind.movable(),
        x: cover.x,
        z: cover.z,
        w: cover.w,
        d: cover.d,
        h: cover.h,
    };
    if let Some(radius) = shape.radius() {
        write!(out, ", ramRadius = {}", number(radius)).unwrap();
    }
    // The height its place on the Neighborhood's ground lies at.
    if y != 0.0 {
        write!(out, ", y = {}", number(y)).unwrap();
    }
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
    if cover.kind == CoverKind::Timber {
        timber_members(out, cover, timber);
    }
    if let Some(plan) = cover.house_plan {
        write!(
            out,
            ", plan = {{ style = {}, street = {}, angle = {}, garage = \"{:?}\" }}",
            plan.style, plan.street, plan.angle, plan.garage
        )
        .unwrap();
    }
    if let Some(home) = home {
        write!(out, ", home = {}", home + 1).unwrap();
    }
    out.push_str(" },\n");
}

/// A timber wall's members as its structure numbers them (`timber_parts`: beams bottom
/// up, then posts, then their stumps), each `{ kind, x, y, z, w, h, d, yaw }`: its box,
/// its middle relative to the wall's ground centre and its turn about +Y (metres,
/// radians). Walls of one size
/// and joins share their members, written once in `timber` (the module's size counts:
/// Studio refuses a script of 200,000 characters).
fn timber_members(out: &mut String, cover: &CoverDef, timber: &mut Vec<String>) {
    let members = timber_parts(&TimberWall {
        x: cover.x,
        z: cover.z,
        w: cover.w,
        h: cover.h,
        d: cover.d,
        color: cover.color,
        join: cover.timber_join,
    });
    let mut list = String::from("{");
    for (index, member) in members.into_iter().enumerate() {
        // A post or stump also names the torn model it falls or stands on as.
        let torn = meshes::torn_member(cover, index)
            .map(|(key, _)| format!(", {key:?}"))
            .unwrap_or_default();
        write!(
            list,
            " {{ \"{:?}\", {}, {}, {}, {}, {}, {}, {}{torn} }},",
            member.kind,
            number(member.x),
            number(member.y),
            number(member.z),
            number(member.w),
            number(member.h),
            number(member.d),
            number(member.yaw),
        )
        .unwrap();
    }
    list.push_str(" }");
    let index = match timber.iter().position(|known| *known == list) {
        Some(index) => index,
        None => {
            timber.push(list);
            timber.len() - 1
        }
    };
    write!(out, ", members = timber[{}]", index + 1).unwrap();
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

fn map(out: &mut String, id: &str, map: &ArenaMap, timber: &mut Vec<String>) {
    writeln!(out, "\t{id} = {{").unwrap();
    writeln!(out, "\t\tscale = {},", number(map.scale.unwrap_or(1.0))).unwrap();
    out.push_str("\t\tcover = {\n");
    let covers = (map.layout)();
    for entry in &covers {
        let y = if meshes::on_relief(map) {
            stand_height(&meshes::shape(entry))
        } else {
            0.0
        };
        let home = ruins::is_entry(entry).then(|| ruins::home_of(&covers, entry));
        cover(out, entry, y, home, timber);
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
    // Append --house-hybrid to also write experimental HouseHybrid shards.
    if let Some(at) = args.iter().position(|arg| arg == "--meshes") {
        let output = encode::Output {
            modules: std::path::PathBuf::from(&args[at + 1]),
            bytes: std::path::PathBuf::from(&args[at + 2]),
        };
        meshes::tanks(&output);
        meshes::projectiles(&output);
        let options = &args[at + 3..];
        let hybrid = options.iter().any(|arg| arg == "--house-hybrid");
        meshes::covers(&output, hybrid);
        meshes::scenery(&output);
        meshes::pickups(&output);
        meshes::timber(&output);
        let uploads = options
            .iter()
            .find(|arg| *arg != "--house-hybrid")
            .map(std::path::Path::new);
        let mut images = bake::images();
        images.push(prints::track_print());
        images.push(puffs::puff());
        images.extend(previews::tank_previews());
        images.push(water_tiles::lace());
        encode::images(&output, &images, uploads);
        return;
    }
    // `--game-data` prints the rules and tuning (GameData.luau) instead.
    if std::env::args().any(|arg| arg == "--game-data") {
        print!("{}", game_data::module());
        return;
    }
    // `--relief` prints the Neighborhood's ground heights (ReliefData.luau) instead.
    if std::env::args().any(|arg| arg == "--relief") {
        print!("{}", relief::module());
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
    let mut timber = Vec::new();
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
    let header_end = out.len() - "return {\n".len();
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
    for (id, entry) in roblox_maps() {
        map(&mut out, id, entry, &mut timber);
    }
    out.push_str("}\n");
    // The timber walls' member layouts, which the covers above name.
    let mut layouts = String::from("local timber = {\n");
    for list in &timber {
        writeln!(layouts, "\t{list},").unwrap();
    }
    layouts.push_str("}\n\n");
    out.insert_str(header_end, &layouts);
    print!("{out}");
}
