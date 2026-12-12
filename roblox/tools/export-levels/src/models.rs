//! Measures the original's model trees (tanks, cover, each theme's scenery): how many
//! triangles, materials, effects and textures they hold, to size the Roblox meshes.

use std::collections::BTreeMap;

use glam::DMat4;
use sloppy_core::models::{
    CoverShape, MapTheme, TreeDetail, build_scenery, cover_model, tank_model,
};
use sloppy_core::scene::{Effect, Node};
use sloppy_core::sim::kinds::{Team, VehicleKind};
use sloppy_core::sim::maps::MAPS;

#[derive(Default)]
pub struct Stats {
    pub nodes: usize,
    pub drawables: usize,
    pub triangles: usize,
    pub instanced_triangles: usize,
    pub effects: BTreeMap<String, usize>,
    pub textures: BTreeMap<String, usize>,
}

fn walk(node: &Node, parent: DMat4, stats: &mut Stats) {
    stats.nodes += 1;
    let world = node.world_matrix(parent);
    if let Some(drawable) = &node.drawable {
        stats.drawables += 1;
        let mesh = &drawable.mesh;
        let triangles = mesh.triangle_count();
        match &drawable.instances {
            Some(instances) => stats.instanced_triangles += triangles * instances.len(),
            None => stats.triangles += triangles,
        }
        let material = &drawable.material;
        let effect = match &material.effect {
            Effect::None => "none".to_string(),
            Effect::Custom { name, .. } => name.to_string(),
        };
        *stats.effects.entry(effect).or_default() += triangles;
        for texture in material.map.iter() {
            *stats
                .textures
                .entry(format!("{:?}", texture.source))
                .or_default() += 1;
        }
    }
    for child in &node.children {
        walk(child, world, stats);
    }
}

pub fn measure(node: &Node) -> Stats {
    let mut stats = Stats::default();
    walk(node, DMat4::IDENTITY, &mut stats);
    stats
}

fn print(label: &str, stats: &Stats) {
    println!(
        "{label}: nodes {} drawables {} triangles {} instanced {}",
        stats.nodes, stats.drawables, stats.triangles, stats.instanced_triangles
    );
    println!("    effects {:?}", stats.effects);
    println!("    textures {:?}", stats.textures);
}

pub fn report() {
    for kind in [
        VehicleKind::Scout,
        VehicleKind::Balanced,
        VehicleKind::Heavy,
        VehicleKind::Humvee,
    ] {
        print(
            &format!("tank {kind:?}"),
            &measure(&tank_model(kind, Team::Red)),
        );
    }
    for theme in [
        MapTheme::Village,
        MapTheme::Harbor,
        MapTheme::Quarry,
        MapTheme::Neighborhood,
    ] {
        let scenery = build_scenery(theme);
        print(&format!("scenery {theme:?}"), &measure(scenery.root()));
    }
    for map in MAPS.iter() {
        let mut total = Stats::default();
        for def in (map.layout)() {
            let shape = CoverShape {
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
            };
            let stats = measure(&cover_model(&shape, TreeDetail::Full));
            total.nodes += stats.nodes;
            total.drawables += stats.drawables;
            total.triangles += stats.triangles;
            total.instanced_triangles += stats.instanced_triangles;
            for (k, v) in stats.effects {
                *total.effects.entry(k).or_default() += v;
            }
        }
        print(&format!("cover {:?}", map.id), &total);
    }
}
