//! Writes the original's meshes as Luau modules for the Roblox port (see `encode`).

use std::path::{Path, PathBuf};

use sloppy_core::models::{part, tank_model};
use sloppy_core::sim::kinds::{Team, VehicleKind};

use crate::bake::{Baker, pieces};
use crate::encode;

pub fn baker() -> Baker {
    Baker::new(PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../public")))
}

/// Every tank for both teams, split at the joints the port moves or chooses between.
pub fn tanks(dir: &Path) {
    let mut baker = baker();
    let joints = |name: &str| {
        name == part::HULL
            || name == part::TURRET
            || name == part::BARREL
            || name == part::MUZZLE
            || part::LIVERIES.contains(&name)
    };
    let mut group = encode::Group::new("The tanks by kind, then team (1 blue, 2 red).");
    let mut out = String::from("{\n");
    for kind in [VehicleKind::Scout, VehicleKind::Balanced, VehicleKind::Heavy] {
        out.push_str(&format!("\t\t{kind:?} = {{\n"));
        for team in [Team::Blue, Team::Red] {
            let model = tank_model(kind, team);
            out.push_str("\t\t\t");
            encode::model(&mut group, &mut out, &pieces(&mut baker, &model, &joints), "\t\t\t");
            out.push_str(",\n");
        }
        out.push_str("\t\t},\n");
    }
    out.push_str("\t}");
    group.models = out;
    group.write(&dir.join("Tanks"));
}
