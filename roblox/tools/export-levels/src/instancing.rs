//! Probe (temporary).

#[cfg(test)]
mod tests {
    use glam::DMat4;
    use sloppy_core::models::build_scenery;
    use sloppy_core::scene::Node;

    fn walk(node: &Node, parent: DMat4, depth: usize, out: &mut Vec<String>) {
        let world = node.world_matrix(parent);
        if let Some(d) = &node.drawable {
            if let Some(instances) = &d.instances {
                let tris = d.mesh.indices.as_ref().map_or(d.mesh.positions.len(), |i| i.len()) / 3;
                out.push(format!(
                    "instanced {:?} x{} tris {} colored {} effect {:?}",
                    node.name,
                    instances.len(),
                    tris,
                    instances.first().is_some_and(|i| i.color.is_some()),
                    d.material.effect
                ));
            }
        }
        if node.name == "trunk-and-crown" {
            out.push(format!("tree at {:?}", world.w_axis));
            return;
        }
        for child in &node.children {
            walk(child, world, depth + 1, out);
        }
    }

    #[test]
    #[ignore]
    fn probe_instances() {
        for (id, map) in [
            ("Village", &sloppy_core::sim::maps::MAPS[0]),
            ("Harbor", &sloppy_core::sim::maps::MAPS[1]),
            ("Quarry", &sloppy_core::sim::maps::MAPS[2]),
            ("Neighborhood", &sloppy_core::sim::senda_layout::SENDA_MAP),
        ] {
            let root = build_scenery(map.theme.unwrap()).root().clone();
            let mut out = Vec::new();
            walk(&root, DMat4::IDENTITY, 0, &mut out);
            let trees = out.iter().filter(|l| l.starts_with("tree")).count();
            println!("{id}: {trees} tree nodes");
            for line in out.iter().filter(|l| !l.starts_with("tree")) {
                println!("  {line}");
            }
        }
    }
}
