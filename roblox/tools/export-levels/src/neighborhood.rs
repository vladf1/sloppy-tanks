//! Prints the Neighborhood's scenery from crates/core as a Luau module
//! (`NeighborhoodData.luau`): the streets' centre lines and their strips, the turning
//! circles, the median's runs, each house's front (garage, door, driveway) and roof in its
//! cover box's own frame, the lots' lawns and patios, the greenbelt's lane, the paseos, the
//! bend park and the house styles' paints. Everything is in world metres (the design's
//! times `SENDA_SCALE`), as `LevelData` gives the level's cover.

use std::fmt::Write;

use glam::{DVec2, DVec3};
use sloppy_core::sim::house_layout::{HouseDesign, RoofCover, SENDA_STYLES, wall_frames};
use sloppy_core::sim::senda_layout::{
    CUL_DE_SAC_ISLAND, CUL_DE_SAC_RADIUS, DRIVEWAY_PAST_DOOR, MEDIAN_HALF, PARKWAY, PASEO_WIDTH,
    SENDA_SCALE, SIDEWALK, SPLITTER_ISLAND, SendaHouse, Street, WAY_PARKWAY, WAY_PATH, bend_park,
    in_median_opening, paseos, senda_houses, splitter_island,
};
use sloppy_core::sim::senda_yards::{greenbelt_lane, house_back, senda_lots};

/// How wide (design m) the walk from a front door to the sidewalk is paved
/// (`senda_scenery.rs` `FRONT_WALK`).
const FRONT_WALK: f64 = 0.9;
/// How finely (design m) the median is sampled to find where it opens across Neblina.
const MEDIAN_STEP: f64 = 1.0;
/// The least cosine between a sampled line's spans for the joint between them to be
/// left out (about three degrees).
const STRAIGHT: f64 = 0.9985;

fn number(value: f64) -> String {
    // Millimetres are plenty for scenery, and keep the module short.
    let text = format!("{:.3}", value);
    let text = text.trim_end_matches('0').trim_end_matches('.');
    if text == "-0" {
        "0".to_string()
    } else {
        text.to_string()
    }
}

fn world(value: f64) -> String {
    number(value * SENDA_SCALE)
}

fn point(p: DVec2) -> String {
    format!("{{ {}, {} }}", world(p.x), world(p.y))
}

fn points(list: &[DVec2]) -> String {
    let inner: Vec<String> = list.iter().map(|&p| point(p)).collect();
    format!("{{ {} }}", inner.join(", "))
}

/// A build-frame offset in the house cover box's own frame: the box turns by the plan's
/// angle only, the build frame by the plan's quarter turns as well.
fn box_local(design: &HouseDesign, local: DVec3) -> DVec2 {
    let world = design.to_world(local);
    let (sin, cos) = design.angle.sin_cos();
    DVec2::new(world.x * cos - world.z * sin, world.x * sin + world.z * cos)
}

/// A sampled line with only the joints where it turns, so the module (and the parts the
/// port paints along it) stay few: a joint in line with its neighbours adds nothing.
fn simplify(line: &[DVec2]) -> Vec<DVec2> {
    if line.len() < 3 {
        return line.to_vec();
    }
    let mut kept = vec![line[0]];
    for k in 1..line.len() - 1 {
        let before = (line[k] - kept[kept.len() - 1]).normalize();
        let after = (line[k + 1] - line[k]).normalize();
        if before.dot(after) < STRAIGHT {
            kept.push(line[k]);
        }
    }
    kept.push(line[line.len() - 1]);
    kept
}

/// The turn (radians about +y) of a box whose own +z runs along `out` (world).
fn turn_toward(out: DVec2) -> f64 {
    out.x.atan2(out.y)
}

fn street_name(street: Street) -> &'static str {
    match street {
        Street::SendaParkway => "SendaParkway",
        Street::NeblinaGaviota => "NeblinaGaviota",
        Street::Rumbo => "Rumbo",
    }
}

fn streets(out: &mut String) {
    out.push_str("\tstreets = {\n");
    for street in Street::ALL {
        // Senda Parkway's south (right) side has its groundcover strip and wide path in
        // place of a parkway and sidewalk.
        let (right_strip, right_walk) = if street == Street::SendaParkway {
            (WAY_PARKWAY, WAY_PATH)
        } else {
            (PARKWAY, SIDEWALK)
        };
        writeln!(
            out,
            "\t\t{{ name = \"{}\", half = {}, left = {{ parkway = {}, walk = {} }}, right = {{ parkway = {}, walk = {} }}, points = {} }},",
            street_name(street),
            world(street.half()),
            world(PARKWAY),
            world(SIDEWALK),
            world(right_strip),
            world(right_walk),
            points(&street.line().0),
        )
        .unwrap();
    }
    out.push_str("\t},\n");
    out.push_str("\tculDeSacs = {\n");
    for middle in Street::ALL.into_iter().filter_map(Street::cul_de_sac) {
        writeln!(
            out,
            "\t\t{{ x = {}, z = {}, radius = {}, island = {}, walk = {} }},",
            world(middle.x),
            world(middle.y),
            world(CUL_DE_SAC_RADIUS),
            world(CUL_DE_SAC_ISLAND),
            world(PARKWAY + SIDEWALK),
        )
        .unwrap();
    }
    out.push_str("\t},\n");
}

/// Senda Parkway's planted median in runs, broken where it opens across Neblina's mouth,
/// and the splitter island in that mouth.
fn median(out: &mut String) {
    let way = Street::SendaParkway.line();
    let mut runs: Vec<Vec<DVec2>> = Vec::new();
    let mut run: Vec<DVec2> = Vec::new();
    let mut s = 0.0;
    while s <= way.length() {
        let (at, _) = way.at(s);
        if in_median_opening(at, 0.0) {
            if run.len() > 1 {
                runs.push(std::mem::take(&mut run));
            }
            run.clear();
        } else {
            run.push(at);
        }
        s += MEDIAN_STEP;
    }
    if run.len() > 1 {
        runs.push(run);
    }
    let runs: Vec<Vec<DVec2>> = runs.iter().map(|run| simplify(run)).collect();
    let joined: Vec<String> = runs.iter().map(|run| points(run)).collect();
    writeln!(
        out,
        "\tmedian = {{ half = {}, runs = {{ {} }} }},",
        world(MEDIAN_HALF),
        joined.join(", ")
    )
    .unwrap();
    let neblina = Street::NeblinaGaviota.line();
    let (from, to) = splitter_island();
    writeln!(
        out,
        "\tsplitter = {{ from = {}, to = {}, width = {} }},",
        point(neblina.at(from).0),
        point(neblina.at(to).0),
        world(SPLITTER_ISLAND.2),
    )
    .unwrap();
}

/// One house: where it stands (to find it from its cover), which way its front faces in
/// its box's own frame, where its garage door and front door stand across that front, its
/// roof's heights and ridge, and its driveway and front walk in the world.
///
/// The house is drawn to its cover box, which is what tanks and shells meet. A house
/// fronting a street an odd number of quarter turns away has a box whose sides are its
/// design's swapped (its design is as deep as the box is wide), so the front is measured
/// from the box, not the design, and the driveway and walk run from the box's front.
fn house(out: &mut String, house: &SendaHouse) {
    let design = house.design();
    let (centre, outward, along, _) = wall_frames(design.w, design.d)[design.door_wall];
    let plan = design.wall_plan(design.door_wall);
    let garage = plan.garage().unwrap_or(0.0);
    let door = plan.door().unwrap_or(0.0);
    let garage_width = plan.garage_width();
    let front = box_local(&design, outward);
    let front = DVec2::new(front.x.round(), front.y.round());
    // Across the front, seen from the street: the box frame's front turned a quarter left.
    let across = DVec2::new(-front.y, front.x);
    let across_of = |u: f64| box_local(&design, centre + along * u).dot(across);
    let box_front = if front.x != 0.0 { house.w } else { house.d } / 2.0;
    let roof = design.roof();
    let tile = matches!(design.style.cover, RoofCover::Tile);
    write!(
        out,
        "\t\t{{ x = {}, z = {}, front = {{ {}, {} }}, garage = {}, garageWidth = {}, door = {}, wall = {}, eave = {}, ridge = {}, overhang = {}, ridgeHalf = {}, ridgeAlongFront = {}, tile = {}",
        world(house.x),
        world(house.z),
        number(front.x),
        number(front.y),
        world(across_of(garage)),
        world(garage_width),
        world(across_of(door)),
        world(roof.wall),
        world(roof.eave_y),
        world(roof.ridge),
        world(roof.overhang),
        world(roof.ridge_half),
        design.door_wall == 0,
        tile,
    )
    .unwrap();
    let place = DVec2::new(house.x, house.z);
    let out_world = design.to_world(outward);
    let out_world = DVec2::new(out_world.x, out_world.z);
    // The design's front stands this much further out than the box's.
    let design_front = {
        let face = design.to_world(centre);
        DVec2::new(face.x, face.z).dot(out_world)
    };
    let extra = design_front - box_front;
    let face = |u: f64| {
        let at = design.to_world(centre + along * u);
        place + DVec2::new(at.x, at.z) - out_world * extra
    };
    let drive_length = extra + house.setback + SIDEWALK + PARKWAY;
    let walk_length = extra + house.setback;
    let drive = face(garage) + out_world * drive_length / 2.0;
    let walk = face(door) + out_world * walk_length / 2.0;
    writeln!(
        out,
        ", driveway = {{ x = {}, z = {}, w = {}, d = {}, turn = {} }}, walk = {{ x = {}, z = {}, w = {}, d = {}, turn = {} }} }},",
        world(drive.x),
        world(drive.y),
        world(garage_width + 2.0 * DRIVEWAY_PAST_DOOR),
        world(drive_length),
        number(turn_toward(out_world)),
        world(walk.x),
        world(walk.y),
        world(FRONT_WALK),
        world(walk_length),
        number(turn_toward(out_world)),
    )
    .unwrap();
}

/// Each lot's ground as two quads: the whole lot from its back wall to the sidewalk (its
/// lawn, under the house) and its back yard from the house's back wall to the lot's.
fn lots(out: &mut String, houses: &[SendaHouse]) {
    out.push_str("\tlots = {\n");
    for lot in senda_lots(houses) {
        let (u0, u1) = (lot.line_u(0), lot.line_u(1));
        let gate = |k: usize| lot.local(lot.sides[k].gate).0;
        let front = lot.half_depth + lot.house.setback;
        let back = house_back(&lot);
        let lawn = [
            lot.sides[0].rear,
            lot.sides[1].rear,
            lot.at(gate(1), front),
            lot.at(gate(0), front),
        ];
        let patio = [
            lot.sides[0].rear,
            lot.sides[1].rear,
            lot.at(u1, back),
            lot.at(u0, back),
        ];
        writeln!(
            out,
            "\t\t{{ lawn = {}, patio = {} }},",
            points(&lawn),
            points(&patio)
        )
        .unwrap();
    }
    out.push_str("\t},\n");
}

fn open_ground(out: &mut String, houses: &[SendaHouse]) {
    writeln!(
        out,
        "\tgreenbelt = {},",
        points(&simplify(&greenbelt_lane()))
    )
    .unwrap();
    out.push_str("\tpaseos = {\n");
    for paseo in paseos(houses) {
        writeln!(
            out,
            "\t\t{{ from = {}, to = {}, width = {} }},",
            point(paseo.field),
            point(paseo.sidewalk),
            world(PASEO_WIDTH),
        )
        .unwrap();
    }
    out.push_str("\t},\n");
    let park = bend_park();
    writeln!(out, "\tpark = {},", point(park)).unwrap();
}

/// The house styles' paints and roof cover, indexed as plans carry them (from 0).
fn styles(out: &mut String) {
    out.push_str("\tstyles = {\n");
    for (index, style) in SENDA_STYLES.iter().enumerate() {
        writeln!(
            out,
            "\t\t[{index}] = {{ siding = 0x{:06x}, trim = 0x{:06x}, accent = 0x{:06x}, roof = 0x{:06x}, tile = {} }},",
            style.siding,
            style.trim,
            style.accent,
            style.roof,
            matches!(style.cover, RoofCover::Tile),
        )
        .unwrap();
    }
    out.push_str("\t},\n");
}

pub fn module() -> String {
    let mut out = String::new();
    out.push_str(
        "--!strict\n\
         -- GENERATED by roblox/tools/export-levels (--neighborhood) from crates/core: do not\n\
         -- edit by hand. The Neighborhood's scenery in world metres (senda_layout.rs,\n\
         -- senda_yards.rs, house_layout.rs): streets as centre lines with their strips'\n\
         -- widths, turning circles, the median, each house's front and roof in its cover\n\
         -- box's frame (+x and +z the box's own axes before its turn), driveways and walks\n\
         -- as boxes turned about +y, lots as quads, and the styles' paints.\n\n\
         return {\n",
    );
    streets(&mut out);
    median(&mut out);
    let houses = senda_houses();
    out.push_str("\thouses = {\n");
    for entry in &houses {
        house(&mut out, entry);
    }
    out.push_str("\t},\n");
    lots(&mut out, &houses);
    open_ground(&mut out, &houses);
    styles(&mut out);
    out.push_str("}\n");
    out
}
