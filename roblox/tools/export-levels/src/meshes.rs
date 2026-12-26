//! Writes the original's meshes for the Roblox port: Luau index modules and binary
//! models of their bytes (see `encode`).

use std::path::PathBuf;

use glam::{DMat4, DVec3};
use sloppy_core::models::{
    CoverShape, LOAD_SCALE, PALLET_HEIGHT, SUPPLY_SCALE, TreeDetail, build_scenery, cover_model,
    create_arena_floor, create_spawn_pads, part, pickup_cube, pickup_pallet, pickup_tile_offset,
    stand_cover, stand_height, tank_model, timber_part_model,
};
use sloppy_core::sim::arena::CoverDef;
use sloppy_core::sim::kinds::{CoverKind, PickupKind, Team, VehicleKind};
use sloppy_core::sim::maps::{ArenaMap, MapTheme};
use sloppy_core::sim::senda_terrain::senda_height;
use sloppy_core::sim::senda_yards::{
    YARD_GATE_COLOR, YARD_PERIMETER_COLOR, YARD_VIEW_COLOR, YARD_WALL_COLOR,
};
use sloppy_core::sim::timber_layout::{
    TimberPart, TimberPartKind, TimberWall, timber_parts, whole_post,
};
use sloppy_core::sim::tree_proportions::tree_proportions;

use crate::bake::{Baked, Baker, Piece, pieces};
use crate::encode;
use sloppy_core::models::tree_part;

pub(crate) fn shape(def: &CoverDef) -> CoverShape {
    CoverShape {
        kind: def.kind,
        x: def.x,
        z: def.z,
        w: def.w,
        d: def.d,
        h: def.h,
        color: def.color,
        timber_join: def.timber_join,
        house_plan: def.house_plan,
        broken: Default::default(),
        cracked: Default::default(),
    }
}

/// Whether `map`'s covers stand on rolling ground (`senda_terrain`).
pub(crate) fn on_relief(map: &ArenaMap) -> bool {
    map.theme == Some(MapTheme::Neighborhood)
}

/// Cover `def`'s model, on the ground at its place.
fn standing_model(map: &ArenaMap, def: &CoverDef) -> sloppy_core::scene::Node {
    let shape = shape(def);
    let mut model = cover_model(&shape, TreeDetail::Full);
    if on_relief(map) {
        stand_cover(&mut model, &shape);
    }
    model
}

/// `node` baked as one piece in its own frame (its scale kept in the mesh, which a
/// Roblox frame cannot carry), the frame placing it: covers that share a model then
/// share their mesh chunks.
fn placed_piece(baker: &mut Baker, node: &sloppy_core::scene::Node) -> Vec<Piece> {
    let (_, rotation, translation) = node.local_matrix().to_scale_rotation_translation();
    let at_origin = sloppy_core::scene::Node {
        position: DVec3::ZERO,
        rotation: glam::DQuat::IDENTITY,
        ..node.clone()
    };
    let mut mesh = Baked::default();
    baker.bake_into(&at_origin, DMat4::IDENTITY, &mut mesh, &|_| false);
    vec![Piece {
        name: "root".into(),
        parent: None,
        local: DMat4::from_rotation_translation(rotation, translation),
        mesh,
        hidden: false,
        stretch: DVec3::ONE,
    }]
}

/// A lot wall's length snaps to this step (m) so Senda's yard walls share their meshes,
/// each stretched back to its own length: at most half a step, under 4% of the
/// shortest wall. Roblox stores every distinct uploaded mesh as an asset of its own.
const WALL_LENGTH_STEP: f64 = 0.25;

/// Whether a cover never falls: the level's boundary, drawn with its scenery
/// (`fixed_covers`) rather than as a model of its own.
fn is_fixed(def: &CoverDef) -> bool {
    def.kind == CoverKind::Boundary
}

/// Whether `cover_model` draws `def` as a lot's wall or gate (`yard_wall`), whose mesh
/// depends on its size, colour and turn alone.
fn is_yard_wall(def: &CoverDef) -> bool {
    def.kind == CoverKind::Concrete
        && [
            YARD_WALL_COLOR,
            YARD_VIEW_COLOR,
            YARD_GATE_COLOR,
            YARD_PERIMETER_COLOR,
        ]
        .contains(&def.color)
}

/// How far (m) the ground under a lot wall may leave the straight line between its ends
/// for the wall to draw as a shared mesh sheared to that line; past it the wall has a
/// mesh of its own that follows the ground (`stand_cover`).
const WALL_CHORD: f64 = 0.12;
/// The shared meshes are sheared to climbs this far apart, each wall leaning by what is
/// left (at most about a degree), so walls on like slopes share theirs.
const WALL_CLIMB_STEP: f64 = 0.04;
/// How far (m) a shared wall's foot sinks in the ground it is laid along.
const WALL_FOOTING: f64 = 0.04;

/// How a lot wall lies along the ground: the height (m) its middle stands at and its
/// climb along its own run, none where it needs a mesh of its own.
fn wall_lie(def: &CoverDef) -> Option<(f64, f64)> {
    const SAMPLES: usize = 16;
    let half = def.w.max(def.d) / 2.0;
    // Its run's own +x, as `yard_wall_piece` turns it.
    let quarter = if def.w < def.d {
        std::f64::consts::FRAC_PI_2
    } else {
        0.0
    };
    let turn = sloppy_core::sim::arena::box_turn(def.kind, def.house_plan) + quarter;
    let along = glam::DVec2::new(turn.cos(), -turn.sin());
    let height = |share: f64| {
        let at = glam::DVec2::new(def.x, def.z) + along * half * share;
        senda_height(at.x, at.y)
    };
    let (from, to) = (height(-1.0), height(1.0));
    let climb = (to - from) / (2.0 * half);
    let over = |k: usize| {
        let share = k as f64 / SAMPLES as f64;
        from + (to - from) * share - height(share * 2.0 - 1.0)
    };
    // It sinks until no stretch of its foot hangs over a dip.
    let hang = (0..=SAMPLES).map(over).fold(0.0, f64::max);
    let straight = (0..=SAMPLES).all(|k| over(k).abs() < WALL_CHORD);
    straight.then_some(((from + to) / 2.0 - hang - WALL_FOOTING, climb))
}

/// A lot wall built along x at its length snapped to [`WALL_LENGTH_STEP`], turned into
/// its place, laid along ground that climbs by `climb` from `y` (m) under its middle and
/// stretched back to its length.
fn yard_wall_piece(baker: &mut Baker, def: &CoverDef, (y, climb): (f64, f64)) -> Vec<Piece> {
    let mut wall = shape(def);
    let along_z = wall.w < wall.d;
    let (length, thick) = if along_z {
        (wall.d, wall.w)
    } else {
        (wall.w, wall.d)
    };
    let snapped = ((length / WALL_LENGTH_STEP).round() * WALL_LENGTH_STEP).max(WALL_LENGTH_STEP);
    (wall.w, wall.d) = (snapped, thick);
    let mut node = cover_model(&wall, TreeDetail::Full);
    // `yard_wall` turns a run along z a quarter about +y inside its model.
    if along_z {
        node.rotation *= glam::DQuat::from_rotation_y(std::f64::consts::FRAC_PI_2);
    }
    node.position.y += y;
    let shared = (climb / WALL_CLIMB_STEP).round() * WALL_CLIMB_STEP;
    node.rotation *=
        glam::DQuat::from_rotation_z(climb.atan() - (shared * snapped / length).atan());
    let mut pieces = placed_piece(baker, &node);
    let mesh = &mut pieces[0].mesh;
    for (position, normal) in mesh.positions.iter_mut().zip(&mut mesh.normals) {
        position.y += position.x * shared;
        normal.x -= normal.y * shared;
        *normal = normal.normalize_or_zero();
    }
    pieces[0].stretch = DVec3::new(length / snapped, 1.0, 1.0);
    pieces
}

/// A cover tree drawn as the first tree of its colour and family the map grows (its
/// mesh shared) at height `y` (m), turned to the tree's own twist and stretched to its size: a tree's
/// proportions scale with its footprint and height (`tree_proportions`).
fn tree_piece(
    baker: &mut Baker,
    def: &CoverDef,
    y: f64,
    grown: &mut std::collections::HashMap<(u32, u32), CoverDef>,
) -> Vec<Piece> {
    let own = tree_proportions(def.x, def.z, def.w, def.d, def.h);
    let first = grown
        .entry((def.color, own.family))
        .or_insert_with(|| def.clone())
        .clone();
    let model = tree_proportions(first.x, first.z, first.w, first.d, first.h);
    let node = cover_model(&shape(&first), TreeDetail::Full);
    let at_origin = sloppy_core::scene::Node {
        position: DVec3::ZERO,
        rotation: glam::DQuat::IDENTITY,
        ..node.clone()
    };
    // Split where the port moves or shows a part of it on its own: the stump that stays,
    // its splintered top shown once felled, the trunk and crown that fall, and the
    // boughs that drop as it is hurt. Each is baked in the tree's own frame: a Roblox
    // frame carries no scale, and the tree's stretch along its own axes would not hold
    // in a turned joint's.
    let names = [
        tree_part::STUMP,
        tree_part::CUT_SURFACE,
        tree_part::CROWN,
        tree_part::BRANCH_STAGE_1,
        tree_part::BRANCH_STAGE_2,
    ];
    let stop = |node: &sloppy_core::scene::Node| names.contains(&node.name.as_str());
    let stretch = DVec3::new(def.w / first.w, own.height / model.height, def.d / first.d);
    let mut root = Baked::default();
    baker.bake_into(&at_origin, DMat4::IDENTITY, &mut root, &stop);
    let mut pieces = vec![Piece {
        name: "root".into(),
        parent: None,
        local: DMat4::from_rotation_translation(
            glam::DQuat::from_rotation_y(own.twist - model.twist),
            DVec3::new(def.x, y, def.z),
        ),
        mesh: root,
        hidden: false,
        stretch,
    }];
    for name in names {
        let Some((node, parent)) = at_origin.find_with_parent_world(name, DMat4::IDENTITY) else {
            continue;
        };
        let shown = sloppy_core::scene::Node {
            visible: true,
            ..node.clone()
        };
        let mut mesh = Baked::default();
        baker.bake_into(
            &shown,
            parent,
            &mut mesh,
            &|child: &sloppy_core::scene::Node| child.name != name && stop(child),
        );
        pieces.push(Piece {
            name: name.into(),
            parent: Some(0),
            local: DMat4::IDENTITY,
            mesh,
            hidden: !node.visible,
            stretch,
        });
    }
    pieces
}

/// A timber wall's members as `timber_parts` lays them out for cover `def`, in the
/// wall's own frame.
fn timber_wall_parts(def: &CoverDef, x: f64, z: f64) -> Vec<TimberPart> {
    timber_parts(&TimberWall {
        x,
        z,
        w: def.w,
        h: def.h,
        d: def.d,
        color: def.color,
        join: def.timber_join,
    })
}

/// A post or stump as it looks once the post has snapped off its stump
/// (`timber_part_model`), drawn with the grain the same wall would have at the arena's
/// middle, and the name it goes by in the `Timber` group (LevelData's member rows carry
/// it). Every wall of one size shares these, so the port loads a handful of them for all
/// its maps rather than two for every wall. None for a beam, which never tears.
pub fn torn_member(def: &CoverDef, index: usize) -> Option<(String, TimberPart)> {
    let member = timber_wall_parts(def, 0.0, 0.0)[index];
    if member.kind == TimberPartKind::Beam {
        return None;
    }
    let key = format!(
        "{:?} {} {} {} {} {:06x}",
        member.kind,
        crate::number(member.w),
        crate::number(member.h),
        crate::number(member.d),
        crate::number(member.y),
        member.color
    );
    Some((key, member))
}

/// A timber wall in pieces, one per member, as the port knocks them out one at a time
/// (`TimberWall.luau`, after timber_structure.rs): each beam and each whole post as the
/// original's model draws the standing wall, named by its member's index in the wall's
/// structure (`m<index>`, a whole post `w<index>`) and baked in its member's own frame.
/// A post or stump torn apart comes from the shared `Timber` group (`timber`).
fn timber_pieces(baker: &mut Baker, def: &CoverDef) -> Vec<Piece> {
    let members = timber_wall_parts(def, def.x, def.z);
    let whole = cover_model(&shape(def), TreeDetail::Full);
    let mut pieces = vec![Piece {
        name: "root".into(),
        parent: None,
        local: whole.local_matrix(),
        mesh: Baked::default(),
        hidden: false,
        stretch: DVec3::ONE,
    }];
    for (index, member) in members.iter().enumerate() {
        if member.kind == TimberPartKind::Stump {
            // Drawn with its post (`whole_post`) while that stands.
            continue;
        }
        // The standing wall's own node for it, placed at its middle.
        let drawn = if member.kind == TimberPartKind::Post {
            whole_post(member)
        } else {
            *member
        };
        let at = DVec3::new(drawn.x, drawn.y, drawn.z);
        let mut mesh = Baked::default();
        for child in whole
            .children
            .iter()
            .filter(|child| child.position.distance(at) < 1e-9)
        {
            let in_frame = sloppy_core::scene::Node {
                position: DVec3::ZERO,
                rotation: glam::DQuat::IDENTITY,
                ..child.clone()
            };
            baker.bake_into(&in_frame, DMat4::IDENTITY, &mut mesh, &|_| false);
        }
        let name = match member.kind {
            TimberPartKind::Post => format!("w{index}"),
            _ => format!("m{index}"),
        };
        assert!(
            mesh.triangle_count() > 0,
            "timber wall at ({}, {}) draws no {name}",
            def.x,
            def.z
        );
        pieces.push(Piece {
            name,
            parent: Some(0),
            local: DMat4::from_rotation_translation(glam::DQuat::from_rotation_y(drawn.yaw), at),
            mesh,
            hidden: false,
            stretch: DVec3::ONE,
        });
    }
    pieces
}

/// Every map's torn timber posts and stumps (`torn_member`), each one piece in its
/// member's frame, keyed by its name. The port loads them after the map is ready: a wall
/// tears only once the battle is on.
pub fn timber(output: &encode::Output) {
    let mut baker = baker();
    let mut group = encode::Group::new(
        "Timber posts and stumps torn apart, shared by every wall of their size on every map.",
    );
    let mut torn = std::collections::BTreeMap::new();
    for (_, map) in crate::roblox_maps() {
        for def in (map.layout)()
            .iter()
            .filter(|def| def.kind == CoverKind::Timber)
        {
            for index in 0..timber_wall_parts(def, 0.0, 0.0).len() {
                if let Some((key, member)) = torn_member(def, index) {
                    torn.entry(key).or_insert(member);
                }
            }
        }
    }
    let mut out = String::from("{\n");
    for (key, member) in &torn {
        let mut mesh = Baked::default();
        baker.bake_into(
            &timber_part_model(member),
            DMat4::IDENTITY,
            &mut mesh,
            &|_| false,
        );
        let pieces = [Piece {
            name: "torn".into(),
            parent: None,
            local: DMat4::IDENTITY,
            mesh,
            hidden: false,
            stretch: DVec3::ONE,
        }];
        out.push_str(&format!("\t\t[{key:?}] = "));
        encode::model(&mut group, &mut out, &pieces, "\t\t");
        out.push_str(",\n");
    }
    out.push_str("\t}");
    group.models = out;
    group.write(output, "Timber");
}

/// The map's fixed covers baked in world space, for its scenery to draw.
pub fn fixed_covers(map: &ArenaMap) -> Baked {
    let mut baker = baker();
    let mut mesh = Baked::default();
    for def in (map.layout)().iter().filter(|def| is_fixed(def)) {
        let node = standing_model(map, def);
        baker.bake_into(&node, DMat4::IDENTITY, &mut mesh, &|_| false);
    }
    mesh
}

/// Each map's cover, one world-space model per cover in layout order (the order
/// LevelData lists them); a fixed cover's model is empty, its scenery drawing it.
pub fn covers(output: &encode::Output, hybrid: bool) {
    let mut baker = baker();
    for (id, map) in crate::roblox_maps() {
        let mut group = encode::Group::new(&format!(
            "{id}'s cover in layout order, each one piece placed in the world (none for \
             the boundary, which the scenery draws)."
        ));
        let mut out = String::from("{\n");
        let mut houses = Vec::new();
        let mut trees = Vec::new();
        let mut walls = Vec::new();
        let mut bodies = encode::Group::new(&format!(
            "{id}'s houses' bodies as they come apart (Ruins_{id}), each in its cover's frame."
        ));
        let mut grown = std::collections::HashMap::new();
        let house_count = (map.layout)()
            .iter()
            .filter(|def| crate::ruins::is_house(def))
            .count();
        for (index, def) in (map.layout)().iter().enumerate() {
            let lie = if !is_yard_wall(def) {
                None
            } else if on_relief(map) {
                wall_lie(def)
            } else {
                Some((0.0, 0.0))
            };
            let pieces = if is_fixed(def) {
                Vec::new()
            } else if let Some(lie) = lie {
                yard_wall_piece(&mut baker, def, lie)
            } else if def.kind == CoverKind::Timber {
                timber_pieces(&mut baker, def)
            } else if def.kind == CoverKind::Tree {
                trees.push((index, crate::ruins::tree_entry(def)));
                let y = if on_relief(map) {
                    stand_height(&shape(def))
                } else {
                    0.0
                };
                tree_piece(&mut baker, def, y, &mut grown)
            } else {
                placed_piece(&mut baker, &standing_model(map, def))
            };
            // The bodies a house, its entry or a watchtower comes apart as (`ruins`).
            if crate::ruins::is_house(def) {
                houses.push((
                    index,
                    crate::ruins::split_house(
                        &mut baker,
                        def,
                        on_relief(map),
                        &mut bodies,
                        house_count,
                    ),
                ));
            } else if crate::ruins::is_entry(def) {
                houses.push((
                    index,
                    crate::ruins::split_entry(&mut baker, def, on_relief(map), &mut bodies),
                ));
            } else if crate::ruins::is_tower(def) {
                houses.push((
                    index,
                    crate::ruins::split_tower(&mut baker, def, &mut bodies),
                ));
            }
            out.push_str("\t\t");
            let chunks = encode::model_with(
                &mut group,
                &mut out,
                &pieces,
                "\t\t",
                crate::simplify::visual,
            );
            if def.kind == CoverKind::Timber {
                // Its planks; the posts' iron bands are the same on every wall already.
                let planks = crate::native::id("WoodPlanks");
                walls.push(
                    chunks
                        .into_iter()
                        .filter(|&chunk| group.body(chunk).0 == planks)
                        .collect::<Vec<_>>(),
                );
            }
            out.push_str(",\n");
        }
        out.push_str("\t}");
        group.models = out;
        group.grains = crate::grains::share(&walls, |id| group.body(id).1);
        group.write(output, &format!("Cover_{id}"));
        if !houses.is_empty() {
            crate::footings::write(output, id, &houses, &bodies, hybrid);
            bodies.models = "{}".into();
            bodies.write(output, &format!("Bodies_{id}"));
        }
        crate::ruins::write(&output.modules, id, &houses, &trees);
    }
}

/// The most triangles and vertices a merged scenery piece holds: Roblox caps an
/// EditableMesh at 20,000 triangles and 60,000 vertices and a mesh at 20,000
/// triangles (create.roblox.com: `EditableMesh` "Limitations", and "Mesh
/// requirements": "Individual meshes can not exceed 20,000 triangles"), so pieces stay
/// a fifth under both.
pub const PIECE_TRIANGLES: usize = 16_000;
pub const PIECE_VERTICES: usize = 48_000;
/// The widest a scenery piece may be across the ground, metres, once it holds more
/// than `PIECE_SPLIT` triangles: Roblox skips drawing a part whose bounds are off
/// screen, so the arena's surroundings stay in pieces a view can skip, while the far
/// backdrop's sparse triangles merge into a few wide pieces.
const PIECE_EXTENT: f64 = 96.0;
const PIECE_SPLIT: usize = 2_000;
/// The same for see-through triangles (the water's foam) and the steelwork: surfaces of
/// their own, few triangles spread over the whole harbor, so one wide piece draws cheaper
/// than several skipped ones.
const WIDE_PIECE_EXTENT: f64 = 450.0;

/// Splits a world-space mesh into pieces of one image or material each (their
/// surfaces, transparency and shadows differ), each within the caps above: halved
/// across its wider side at the median triangle until it fits.
fn scenery_pieces(mesh: &Baked) -> Vec<Baked> {
    let mut textures: Vec<u16> = Vec::new();
    for &texture in &mesh.textures {
        if !textures.contains(&texture) {
            textures.push(texture);
        }
    }
    textures.sort();
    let mut out = Vec::new();
    for texture in textures {
        split_piece(mesh.select(|t, _| mesh.textures[t] == texture), &mut out);
    }
    out
}

fn split_piece(mesh: Baked, out: &mut Vec<Baked>) {
    let count = mesh.triangle_count();
    let centroids: Vec<DVec3> = (0..count).map(|t| mesh.centroid(t)).collect();
    let (low, high) = centroids.iter().fold(
        (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
        |(l, h), &c| (l.min(c), h.max(c)),
    );
    let extent = high - low;
    let spread = [crate::native::SEE_THROUGH, crate::native::id("Metal")]
        .iter()
        .any(|kind| mesh.textures.first() == Some(kind));
    let widest = if spread {
        WIDE_PIECE_EXTENT
    } else {
        PIECE_EXTENT
    };
    let wide = extent.x.max(extent.z) > widest && count > PIECE_SPLIT;
    if count <= 1 || (count <= PIECE_TRIANGLES && mesh.positions.len() <= PIECE_VERTICES && !wide) {
        out.push(mesh);
        return;
    }
    let along = |c: DVec3| if extent.x >= extent.z { c.x } else { c.z };
    let mut order: Vec<usize> = (0..count).collect();
    order.sort_by(|&a, &b| along(centroids[a]).total_cmp(&along(centroids[b])));
    let mut first = vec![false; count];
    for &t in &order[..count / 2] {
        first[t] = true;
    }
    split_piece(mesh.select(|t, _| first[t]), out);
    split_piece(mesh.select(|t, _| !first[t]), out);
}

/// Splits a world-space mesh into square cells by triangle centroid.
/// Each map's scenery (ground, roads, valley, backdrops, spawn pads) as one
/// world-space model, split into pieces, with its trees and instanced meshes as
/// clones of shared variants (`instancing`).
pub fn scenery(output: &encode::Output) {
    let mut baker = baker();
    baker.plain_materials = true;
    for (id, map) in crate::roblox_maps() {
        let mut root = match map.theme {
            Some(theme) => build_scenery(theme).root().clone(),
            None => {
                // Extra levels: their floors and spawn pads (presentation's
                // `customFloor` and `customSpawnPad`).
                let scale = map.scale.unwrap_or(1.0);
                let mut node = sloppy_core::scene::Node::default();
                if let Some(kind) = map.floor {
                    node.children.push(create_arena_floor(
                        kind,
                        sloppy_core::sim::data::ARENA * scale,
                        0.0,
                    ));
                }
                if let (Some(kind), Some(extent)) = (map.outer_floor, map.outer_floor_extent) {
                    node.children.push(create_arena_floor(kind, extent, -0.02));
                }
                node.children.push(create_spawn_pads(scale));
                node
            }
        };
        root.visible = true;
        crate::grade::set_map(Some(id));
        baker.set_ground(id, crate::ground::grounds(id, &root));
        let extracted = crate::instancing::extract(&mut root);
        let labels = crate::labels::take(&mut root);
        let mut mesh = Baked::default();
        baker.bake_into(&root, DMat4::IDENTITY, &mut mesh, &|_| false);
        crate::haze::apply(crate::haze::for_map(id), &mut mesh, |image, at| {
            baker.image_mean(image, at)
        });
        crate::grade::set_map(None);
        mesh.append(&fixed_covers(map));
        let mut group = encode::Group::new(&format!(
            "{id}'s scenery in world space, in pieces of one surface at most {PIECE_EXTENT} m wide."
        ));
        let mut out = String::from("{\n\t\t");
        // Each piece is its own so its chunk stays within its bounds.
        let mut pieces = Vec::new();
        for cell in scenery_pieces(&mesh) {
            pieces.push(Piece {
                name: "cell".into(),
                parent: None,
                local: DMat4::IDENTITY,
                mesh: cell,
                hidden: false,
                stretch: DVec3::ONE,
            });
        }
        encode::model_with(
            &mut group,
            &mut out,
            &pieces,
            "\t\t",
            crate::simplify::visual,
        );
        out.push_str(",\n\t}");
        group.models = out;
        group.instances = Some(crate::instancing::write(
            &mut group, &mut baker, id, extracted,
        ));
        if !labels.is_empty() {
            group.labels = Some(crate::labels::luau(&labels));
        }
        group.write(output, &format!("Scenery_{id}"));
    }
}

pub fn baker() -> Baker {
    Baker::new(PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../public"
    )))
}

/// Bake both painted layers once per team. Each flight then needs just one
/// anchored client part. The animated exhaust stays separate in Effects.luau.
fn projectile_mesh(baker: &mut Baker, kind: sloppy_core::sim::Weapon, color: u32) -> Baked {
    use sloppy_core::scene::Material;
    let model = sloppy_render::effects::projectiles::projectile_model(kind);
    let paint = Material {
        vertex_colors: true,
        ..Material::default()
    };
    // The renderer authors forward along +Z. Roblox's lookAt faces -Z.
    let forward = DMat4::from_scale(DVec3::new(-1.0, 1.0, -1.0));
    let mut mesh = Baked::default();
    baker.bake_mesh(&model.body, &paint, forward, None, &mut mesh);
    baker.bake_mesh(
        &model.team,
        &Material::basic(color),
        forward,
        None,
        &mut mesh,
    );
    mesh
}

pub fn projectiles(output: &encode::Output) {
    let mut baker = baker();
    let mut group = encode::Group::new("In-flight models by kind and team, facing -Z.");
    let mut out = String::from("{\n");
    for kind in sloppy_core::sim::ammunition::PROJECTILE_ORDER {
        for (index, color) in sloppy_core::sim::data::TEAM_COLORS.into_iter().enumerate() {
            let body = Piece {
                name: "body".into(),
                parent: None,
                local: DMat4::IDENTITY,
                mesh: projectile_mesh(&mut baker, kind, color),
                hidden: false,
                stretch: DVec3::ONE,
            };
            out.push_str(&format!("\t\t{kind:?}{} = ", index + 1));
            encode::model(&mut group, &mut out, &[body], "\t\t");
            out.push_str(",\n");
        }
    }
    out.push_str("\t}");
    group.models = out;
    group.write(output, "Projectiles");
}

/// The Hunter ships in its own group so the server can build it from the place's mesh bytes.
pub fn tanks(output: &encode::Output) {
    vehicles(
        output,
        "Tanks",
        "The tanks by kind, then team (1 blue, 2 red).",
        &[
            VehicleKind::Scout,
            VehicleKind::Balanced,
            VehicleKind::Heavy,
        ],
    );
    vehicles(
        output,
        "Hunters",
        "The Hunter by team (1 blue, 2 red).",
        &[VehicleKind::Humvee],
    );
}

fn vehicle_joint(name: &str) -> bool {
    name == part::HULL
        || name == part::TURRET
        || name == part::BARREL
        || name == part::MUZZLE
        || part::LIVERIES.contains(&name)
}

fn vehicles(output: &encode::Output, name: &str, description: &str, kinds: &[VehicleKind]) {
    let mut baker = baker();
    let mut group = encode::Group::new(description);
    let mut out = String::from("{\n");
    for &kind in kinds {
        out.push_str(&format!("\t\t{kind:?} = {{\n"));
        for team in [Team::Blue, Team::Red] {
            let model = tank_model(kind, team);
            out.push_str("\t\t\t");
            encode::model_with(
                &mut group,
                &mut out,
                &pieces(&mut baker, &model, &vehicle_joint),
                "\t\t\t",
                crate::simplify::visual,
            );
            out.push_str(",\n");
        }
        out.push_str("\t\t},\n");
    }
    out.push_str("\t}");
    group.models = out;
    group.write(output, name);
}

/// The Balanced blue tank, split as `tanks` splits it, as one glTF scene with its
/// other liveries left out.
pub fn tank_gltf(path: &std::path::Path) {
    let mut baker = baker();
    let model = tank_model(VehicleKind::Balanced, Team::Blue);
    let all = pieces(&mut baker, &model, &vehicle_joint);
    // Drop the hidden liveries, renumbering the parents that remain.
    let mut index = vec![None; all.len()];
    let mut kept = Vec::new();
    for (i, piece) in all.into_iter().enumerate() {
        if piece.hidden || piece.parent.is_some_and(|p| index[p].is_none()) {
            continue;
        }
        index[i] = Some(kept.len());
        kept.push(Piece {
            parent: piece.parent.and_then(|p| index[p]),
            ..piece
        });
    }
    crate::gltf::write(path, &kept);
}

/// Every pickup kind's drop as the original stands it (`View::add_pickup`): the
/// pallet at `SUPPLY_SCALE` and the load `LOAD_SCALE` larger again on its deck, each
/// painted from the kind's atlas tile. Pieces: the pallet, then the load on it.
pub fn pickups(output: &encode::Output) {
    let mut baker = baker();
    let mut group = encode::Group::new("Each pickup kind's drop: its pallet and the load on it.");
    let mut out = String::from("{\n");
    for kind in PickupKind::ALL {
        baker.pickup_tile = pickup_tile_offset(kind);
        let mut pallet = Baked::default();
        baker.bake_into(
            &pickup_pallet(),
            DMat4::from_scale(DVec3::splat(SUPPLY_SCALE)),
            &mut pallet,
            &|_| false,
        );
        let mut load = Baked::default();
        baker.bake_into(
            &pickup_cube(kind),
            DMat4::from_scale(DVec3::splat(SUPPLY_SCALE * LOAD_SCALE)),
            &mut load,
            &|_| false,
        );
        let deck = DMat4::from_translation(DVec3::Y * PALLET_HEIGHT * SUPPLY_SCALE);
        let pieces = vec![
            Piece {
                name: "pallet".into(),
                parent: None,
                local: DMat4::IDENTITY,
                mesh: pallet,
                hidden: false,
                stretch: DVec3::ONE,
            },
            Piece {
                name: "load".into(),
                parent: Some(0),
                local: deck,
                mesh: load,
                hidden: false,
                stretch: DVec3::ONE,
            },
        ];
        out.push_str(&format!("\t\t{kind:?} = "));
        encode::model(&mut group, &mut out, &pieces, "\t\t");
        out.push_str(",\n");
    }
    out.push_str("\t}");
    group.models = out;
    group.write(output, "Pickups");
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::maps::MAPS;

    /// Most of the Neighborhood's lot walls still share meshes on its slopes: each
    /// distinct one is an upload of its own.
    #[test]
    fn most_lot_walls_share_meshes_on_the_slopes() {
        let covers = (sloppy_core::sim::senda_layout::SENDA_MAP.layout)();
        let walls: Vec<_> = covers.iter().filter(|def| is_yard_wall(def)).collect();
        let shared = walls.iter().filter(|def| wall_lie(def).is_some()).count();
        assert!(shared * 4 > walls.len() * 3, "{shared} of {}", walls.len());
        // Laid along the ground, from end to end.
        let mut baker = baker();
        for def in walls.iter().step_by(7) {
            let Some(lie) = wall_lie(def) else { continue };
            let piece = &yard_wall_piece(&mut baker, def, lie)[0];
            let (mut low, mut high) = (f64::INFINITY, f64::NEG_INFINITY);
            for &p in &piece.mesh.positions {
                let at = piece.local.transform_point3(p * piece.stretch);
                let over = at.y - senda_height(at.x, at.z);
                (low, high) = (low.min(over), high.max(over));
            }
            assert!((-0.35..0.02).contains(&low), "foot at {low}");
            assert!((high - def.h).abs() < 0.45, "top at {high} of {}", def.h);
        }
    }

    #[test]
    fn flights_keep_the_original_paint_scale_and_forward_axis() {
        use sloppy_core::sim::{ammunition::PROJECTILE_ORDER, data::TEAM_COLORS};
        let mut baker = baker();
        for kind in PROJECTILE_ORDER {
            let source = sloppy_render::effects::projectiles::projectile_model(kind);
            let [blue, red] = TEAM_COLORS.map(|color| projectile_mesh(&mut baker, kind, color));
            assert_eq!(blue.positions, red.positions);
            assert_eq!(blue.chunks(encode::MAX_TRIANGLES).len(), 1);
            let body = source.body.positions.len();
            assert_eq!(blue.colors[..body], red.colors[..body]);
            assert_ne!(blue.colors[body..], red.colors[body..]);
            let original = source.body.positions.iter().chain(&source.team.positions);
            assert_eq!(blue.positions.len(), body + source.team.positions.len());
            for (p, &[x, y, z]) in blue.positions.iter().zip(original) {
                assert_eq!(*p, DVec3::new(-f64::from(x), f64::from(y), -f64::from(z)));
            }
        }
    }

    /// The harbor apron's concrete and lanes draw from the ground images, whose slab
    /// joints, sealant and gutters a material under vertex colours flattened: no apron
    /// triangle draws with a Roblox material, and its corners keep the images' colour
    /// (no black corner, as a cell read from the wrong image once gave), each triangle
    /// within the image it samples.
    #[test]
    fn harbor_apron_draws_from_its_ground_images() {
        let mut baker = baker();
        let map = &MAPS[1];
        let mut root = build_scenery(map.theme.unwrap()).root().clone();
        root.visible = true;
        baker.set_ground("Harbor", crate::ground::grounds("Harbor", &root));
        let images: Vec<u16> = baker.ground.iter().map(|t| t.image).collect();
        assert!(images.len() == 4 && images.iter().all(|&id| id != 0));
        let mut mesh = Baked::default();
        baker.bake_into(&root, DMat4::IDENTITY, &mut mesh, &|_| false);
        for name in ["Concrete", "Asphalt"] {
            let material = crate::native::id(name);
            assert!(!mesh.textures.contains(&material), "{name} on the apron");
        }
        let (mut n, mut darkest) = (0, f64::INFINITY);
        for (t, tri) in mesh.indices.as_chunks::<3>().0.iter().enumerate() {
            if !images.contains(&mesh.textures[t]) {
                continue;
            }
            n += 1;
            let tile = baker
                .ground
                .iter()
                .find(|g| g.image == mesh.textures[t])
                .unwrap();
            for &i in tri {
                darkest = darkest.min(mesh.colors[i as usize].element_sum());
                // Within its own image: a corner past it clamps to the edge texels and
                // smears them over the triangle.
                let p = mesh.positions[i as usize];
                let slack = 1e-3;
                assert!(
                    p.x >= tile.min_x - slack
                        && p.x <= tile.min_x + tile.size + slack
                        && p.z >= tile.min_z - slack
                        && p.z <= tile.min_z + tile.size + slack,
                    "corner ({}, {}) outside image {}",
                    p.x,
                    p.z,
                    tile.image
                );
            }
        }
        assert!(
            n > 0 && darkest > 0.03,
            "{n} triangles, darkest corner {darkest}"
        );
    }

    /// Harbor's spawn pads are baked round their own centres: every top within a
    /// pad's radius is that pad's steel or paint, nothing on the lanes between and
    /// round them is the pads' dark paint, and no pad leaves a bare underside.
    #[test]
    fn harbor_pads_sit_on_their_own_spawns() {
        let mut baker = baker();
        let map = &MAPS[1];
        let mut root = build_scenery(map.theme.unwrap()).root().clone();
        root.visible = true;
        baker.set_ground("Harbor", crate::ground::grounds("Harbor", &root));
        let mut mesh = Baked::default();
        baker.bake_into(&root, DMat4::IDENTITY, &mut mesh, &|_| false);
        // Untextured triangles round the surface whose corners lie within `reach` of
        // (x, z), with their colours.
        let near = |x: f64, z: f64, reach: f64| {
            mesh.indices
                .as_chunks::<3>()
                .0
                .iter()
                .enumerate()
                .filter(|(t, _)| mesh.textures[*t] == 0)
                .map(|(_, tri)| tri.iter().map(|&i| i as usize).collect::<Vec<_>>())
                .filter(|tri| {
                    tri.iter().all(|&i| {
                        let p = mesh.positions[i];
                        p.y.abs() < 0.5 && (p.x - x).hypot(p.z - z) < reach
                    })
                })
                .map(|tri| (mesh.positions[tri[0]].y, mesh.colors[tri[0]]))
                .collect::<Vec<_>>()
        };
        for team in [Team::Blue, Team::Red] {
            for at in sloppy_core::sim::arena::spawn_positions(team, 1.0) {
                let pad = near(at.x, at.z, 0.6);
                assert!(!pad.is_empty(), "a pad deck at ({}, {})", at.x, at.z);
                for (_, color) in pad {
                    // The hatch: grey steel, never the team paint's navy or red.
                    assert!(color.max_element() < color.min_element() * 4.0, "{color}");
                }
            }
        }
        // The cross lane by the blue spawn, where the port drew the pads' undersides.
        // Every untextured triangle over (-53, 46) near the surface.
        let at = glam::DVec2::new(-53.0, 46.0);
        let lane: Vec<(f64, DVec3)> = mesh
            .indices
            .as_chunks::<3>()
            .0
            .iter()
            .enumerate()
            .filter(|(t, _)| mesh.textures[*t] == 0)
            .map(|(_, tri)| {
                tri.iter()
                    .map(|&i| mesh.positions[i as usize])
                    .collect::<Vec<_>>()
            })
            .zip(
                mesh.indices
                    .as_chunks::<3>()
                    .0
                    .iter()
                    .enumerate()
                    .filter(|(t, _)| mesh.textures[*t] == 0),
            )
            .filter(|(corners, _)| {
                let flat = |p: DVec3| glam::DVec2::new(p.x, p.z);
                let (a, b, c) = (flat(corners[0]), flat(corners[1]), flat(corners[2]));
                let side = |p: glam::DVec2, q: glam::DVec2| (q - p).perp_dot(at - p);
                let (d0, d1, d2) = (side(a, b), side(b, c), side(c, a));
                corners.iter().all(|p| p.y.abs() < 0.5)
                    && ((d0 >= 0.0 && d1 >= 0.0 && d2 >= 0.0)
                        || (d0 <= 0.0 && d1 <= 0.0 && d2 <= 0.0))
            })
            .map(|(corners, (_, tri))| (corners[0].y, mesh.colors[tri[0] as usize]))
            .collect();
        for (y, color) in &lane {
            println!("lane at y {y:.2}: {color}");
        }
        assert!(
            lane.iter().all(|(_, c)| c.min_element() > 0.03),
            "no dark paint on the lane: {lane:?}"
        );
    }

    #[test]
    fn simplified_vehicles_keep_chunk_bounds_and_corner_attributes() {
        use std::collections::HashSet;

        let bounds = |chunk: &crate::gltf::Chunk<'_>| {
            [0, 1, 2].map(|axis| {
                chunk
                    .positions
                    .iter()
                    .fold((f32::INFINITY, f32::NEG_INFINITY), |(lo, hi), p| {
                        (lo.min(p[axis]), hi.max(p[axis]))
                    })
            })
        };
        let corners = |chunk: &crate::gltf::Chunk<'_>| {
            (0..chunk.positions.len())
                .map(|i| {
                    (
                        chunk.positions[i].map(f32::to_bits),
                        chunk.normals[i].map(f32::to_bits),
                        chunk.colors[i].map(f32::to_bits),
                        chunk.uvs.as_ref().map(|uv| uv[i].map(f32::to_bits)),
                    )
                })
                .collect::<HashSet<_>>()
        };
        let mut baker = baker();
        for kind in VehicleKind::ALL {
            for team in [Team::Blue, Team::Red] {
                let model = tank_model(kind, team);
                let mut saved = 0;
                for piece in pieces(&mut baker, &model, &vehicle_joint) {
                    for mesh in piece.mesh.chunks(encode::MAX_TRIANGLES) {
                        let before = encode::decode(&encode::encode(&mesh), 0);
                        let after = encode::decode(&crate::simplify::visual(&mesh), 0);
                        assert_eq!(bounds(&before), bounds(&after));
                        assert!(corners(&after).is_subset(&corners(&before)));
                        assert!(!after.indices.is_empty());
                        assert!(after.indices.len() <= before.indices.len());
                        saved += before.indices.len() - after.indices.len();
                    }
                }
                assert!(saved > 0, "{kind:?} {team:?} did not simplify");
            }
        }
    }

    /// The tank pieces come out at the vehicle's size: the hull as wide as the
    /// original's drawn hull (measured in sloppy-core at `vehicle_scale`), and the
    /// muzzle's frame where the scaled model puts it.
    #[test]
    fn tanks_carry_their_vehicle_scale() {
        let mut baker = baker();
        let joints = |name: &str| {
            name == part::HULL
                || name == part::TURRET
                || name == part::BARREL
                || name == part::MUZZLE
        };
        for (kind, width) in [
            (VehicleKind::Scout, 1.9127),
            (VehicleKind::Balanced, 1.95),
            (VehicleKind::Heavy, 2.1445),
        ] {
            let model = tank_model(kind, Team::Blue);
            let pieces = pieces(&mut baker, &model, &joints);
            let hull = pieces.iter().find(|p| p.name == part::HULL).unwrap();
            let (min, max) = hull
                .mesh
                .positions
                .iter()
                .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), p| {
                    (lo.min(p.x), hi.max(p.x))
                });
            assert!(
                (max - min - width).abs() < 0.01,
                "{kind:?} hull {} m wide, the original's {width}",
                max - min
            );
            // The muzzle's rest point, composed down the piece chain, against the
            // original's scaled model.
            let mut at = pieces.iter().position(|p| p.name == part::MUZZLE);
            let mut frame = DMat4::IDENTITY;
            while let Some(index) = at {
                frame = pieces[index].local * frame;
                at = pieces[index].parent;
            }
            let (muzzle, parent) = model
                .find_with_parent_world(part::MUZZLE, DMat4::IDENTITY)
                .unwrap();
            let expected = muzzle.world_matrix(parent).transform_point3(DVec3::ZERO);
            let got = frame.transform_point3(DVec3::ZERO);
            assert!(
                (got - expected).length() < 1e-9,
                "{kind:?} muzzle {got} vs {expected}"
            );
        }
    }
}
