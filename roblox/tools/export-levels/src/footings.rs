//! Upload-only draw meshes. Pack original body chunks in their standing frame,
//! preserving the separate collision and hit geometry in Bodies_<map>. The older
//! Footings_Village packs only pieces that never fall and remains a fallback.
use crate::{
    bake, encode, gltf, native,
    ruins::{HouseChunk, HouseDraw, HouseSplit},
};
use std::fmt::Write;

// Leave room below the 20 MB upload limit. Each house lives in a single file:
// no mixed fallback or waiting on a second download to finish a roof.
const SHARD_BYTES: usize = 16_000_000;

#[derive(Clone, Copy, PartialEq)]
enum Pack {
    Footings,
    House,
    Hybrid,
}

#[derive(Default)]
struct Batch {
    image: u16,
    mesh: gltf::Chunk<'static>,
    skin: gltf::Skin,
    bodies: Vec<usize>,
    sources: Vec<usize>,
}

impl Batch {
    fn fits(&self, chunk: &gltf::Chunk) -> bool {
        self.mesh.positions.len() + chunk.positions.len() <= bake::MAX_VERTICES
            && self.mesh.indices.len() + chunk.indices.len() <= encode::MAX_TRIANGLES * 3
            && self.skin.joints.len() < u8::MAX as usize
    }

    fn add(&mut self, pack: Pack, body: usize, chunk: gltf::Chunk<'static>) {
        assert!(!chunk.see_through && chunk.image.is_none() && self.fits(&chunk));
        // Roblox requires an unweighted root even when the flat base never moves.
        let pivot = if body == 0 {
            [0.; 3]
        } else {
            chunk.bounds().0.as_vec3().to_array()
        };
        let slot = self.skin.joints.len() + 1;
        let suffix = match pack {
            Pack::Footings => {
                assert!(!self.bodies.contains(&body));
                body
            }
            // A body can have multiple sources with the same material.
            // Name each occurrence within this mesh.
            Pack::House | Pack::Hybrid => slot,
        };
        self.skin.joints.push((suffix, pivot));
        self.bodies.push(body);
        self.sources.push(chunk.id);
        let mesh = &mut self.mesh;
        let base = mesh.positions.len() as u32;
        mesh.positions.extend(chunk.positions);
        self.skin
            .vertices
            .resize(mesh.positions.len(), u8::try_from(slot).unwrap());
        mesh.normals.extend(chunk.normals);
        mesh.colors.extend(chunk.colors);
        if let Some(uv) = chunk.uvs {
            mesh.uvs.get_or_insert_default().extend(uv);
        }
        mesh.indices
            .extend(chunk.indices.iter().map(|&index| base + index));
    }

    // gltf::scene uses 48 bytes per skinned vertex (+8 with UVs) and u16
    // indices. Reserve space for node JSON, accessors and inverse binds too.
    // Check the actual encoded file independently before writing it.
    fn budget(&self) -> usize {
        const MESH_METADATA: usize = 4096;
        const JOINT_METADATA: usize = 256;
        MESH_METADATA
            + JOINT_METADATA * self.skin.joints.len()
            + self.mesh.positions.len() * if self.mesh.uvs.is_some() { 56 } else { 48 }
            + self.mesh.indices.len() * 2
    }
}

fn batches(pack: Pack, pieces: &[HouseChunk], source: &encode::Group) -> Vec<Batch> {
    let mut batches: Vec<Batch> = Vec::new();
    // HouseFootings keys its replacement set by source within a single house.
    // Separate houses may still share a source such as a floor.
    let mut seen = std::collections::BTreeSet::new();
    for piece in pieces {
        assert!(
            seen.insert(piece.source),
            "duplicate house source {}",
            piece.source
        );
        if (pack == Pack::Footings && piece.draw != HouseDraw::Fixed)
            || (pack == Pack::Hybrid && piece.draw == HouseDraw::Individual)
        {
            continue;
        }
        let (image, chunk) = source.body(piece.source);
        if pack == Pack::Footings && piece.body == 0 && image != 0 {
            // The original upload left the shared cobblestone assets alone.
            continue;
        }
        let index = batches.iter().position(|b| {
            b.image == image && b.mesh.uvs.is_some() == chunk.uvs.is_some() && b.fits(&chunk)
        });
        let batch = match index {
            Some(i) => &mut batches[i],
            None => {
                batches.push(Batch {
                    image,
                    ..Default::default()
                });
                batches.last_mut().unwrap()
            }
        };
        batch.add(pack, piece.body, chunk);
    }
    batches
}

fn list(values: &[usize]) -> String {
    values
        .iter()
        .map(usize::to_string)
        .collect::<Vec<_>>()
        .join(", ")
}

#[derive(Default)]
struct Shard {
    meshes: Vec<gltf::Chunk<'static>>,
    skins: Vec<gltf::Skin>,
    chunks: String,
    models: String,
    bytes: usize,
}

impl Shard {
    fn add_house(&mut self, cover: usize, batches: Vec<Batch>) {
        writeln!(self.models, "\t\t[{}] = {{", cover + 1).unwrap();
        for mut batch in batches {
            self.bytes += batch.budget();
            let id = self.meshes.len() + 1;
            batch.mesh.id = id;
            let (center, size) = batch.mesh.bounds();
            // As for Bodies, the runtime supplies the original image. No image
            // is re-encoded into the GLB or uploaded a second time.
            let material = match native::name(batch.image) {
                Some(name) => format!("material = \"{name}\", "),
                None if batch.image != 0 => format!("image = {}, ", batch.image),
                None => String::new(),
            };
            writeln!(
                self.chunks,
                "\t\t{{ 0, 0, {material}box = {{ {}, {}, {}, {}, {}, {} }} }},",
                center.x, center.y, center.z, size.x, size.y, size.z
            )
            .unwrap();
            writeln!(
                self.models,
                "\t\t\t{{ chunk = {id}, bodies = {{ {} }}, sources = {{ {} }} }},",
                list(&batch.bodies),
                list(&batch.sources)
            )
            .unwrap();
            self.meshes.push(batch.mesh);
            self.skins.push(batch.skin);
        }
        self.models.push_str("\t\t},\n");
    }

    fn write(self, out: &encode::Output, name: &str, source_hash: &str, pack: Pack) {
        let glb = gltf::scene(&self.meshes, &self.skins);
        assert!(glb.len() <= SHARD_BYTES, "{name} exceeds its upload budget");
        let joint = match pack {
            Pack::Footings => "b<chunk>_<body> drives one piece.",
            Pack::House | Pack::Hybrid => "b<chunk>_<i> drives sources[i] (1-based).",
        };
        let module = format!(
            "--!strict\n\
             -- GENERATED by roblox/tools/export-levels. No MeshBytes for this optional upload.\n\
             -- models[cover] lists the rigged meshes. bodies[i] (Ruins) uses sources[i] (Bodies).\n\
             -- r<chunk> is unweighted. {joint} Body 0 is fixed.\n\n\
             return {{\n\tscript = script,\n\thash = \"{}\",\n\tsourceHash = \"{source_hash}\",\n\tpageBytes = {},\n\tchunks = {{\n{}\t}},\n\tmodels = {{\n{}\t}},\n}}\n",
            encode::hash(&glb),
            encode::PAGE_BYTES,
            self.chunks,
            self.models
        );
        std::fs::write(out.modules.join(format!("{name}.luau")), module).unwrap();
        std::fs::write(
            out.bytes
                .with_file_name("models")
                .join(format!("{name}.glb")),
            glb,
        )
        .unwrap();
    }
}

pub fn write(
    out: &encode::Output,
    map: &str,
    houses: &[(usize, HouseSplit)],
    source: &encode::Group,
    hybrid: bool,
) {
    let source_hash = source.bodies_hash();
    if map == "Village" {
        let mut fallback = Shard::default();
        for (cover, house) in houses {
            let parts = batches(Pack::Footings, &house.chunks, source);
            if !parts.is_empty() {
                fallback.add_house(*cover, parts);
            }
        }
        fallback.write(out, "Footings_Village", &source_hash, Pack::Footings);
    }
    let write_shards = |pack, prefix: &str| {
        let save = |shard: Shard, index: usize| {
            shard.write(
                out,
                &format!("{prefix}_{map}_{index:02}"),
                &source_hash,
                pack,
            );
        };
        let mut shard = Shard::default();
        let mut index = 1;
        for (cover, house) in houses {
            let parts = batches(pack, &house.chunks, source);
            if parts.is_empty() {
                continue; // Watchtowers have a different fall.
            }
            let bytes = parts.iter().map(Batch::budget).sum::<usize>();
            if shard.bytes != 0 && shard.bytes + bytes > SHARD_BYTES {
                save(shard, index);
                shard = Shard::default();
                index += 1;
            }
            shard.add_house(*cover, parts);
        }
        if !shard.meshes.is_empty() {
            save(shard, index);
        }
    };
    write_shards(Pack::House, "HouseSkins");
    if hybrid {
        write_shards(Pack::Hybrid, "HouseHybrid");
    }
}

#[test]
fn flat_base_and_shattering_body_have_separate_children_of_an_unweighted_root() {
    let mut batch = Batch::default();
    for (body, id) in [(12, 8), (0, 19)] {
        batch.add(
            Pack::Footings,
            body,
            gltf::Chunk {
                id,
                positions: vec![[1., 3., 0.], [5., 3., 0.], [3., 5., 0.]],
                indices: vec![0, 1, 2],
                ..Default::default()
            },
        );
    }
    assert_eq!(batch.skin.joints, [(12, [3., 4., 0.]), (0, [0.; 3])]);
    assert_eq!(batch.skin.vertices, [1, 1, 1, 2, 2, 2]);
    assert_eq!(batch.mesh.indices, [0, 1, 2, 3, 4, 5]);
    assert_eq!(batch.bodies, [12, 0]);
    assert_eq!(batch.sources, [8, 19]);
}

#[test]
fn every_source_occurrence_keeps_its_decoded_attributes_and_one_joint() {
    use glam::{DVec2, DVec3};

    let mut group = encode::Group::new("test bodies");
    let triangle = |x, image| {
        let origin = DVec3::new(x, 0., 0.);
        encode::encode(&bake::Baked {
            positions: vec![origin, origin + DVec3::X, origin + DVec3::Y],
            normals: vec![DVec3::Z; 3],
            colors: vec![DVec3::X, DVec3::Y, DVec3::Z],
            uvs: vec![DVec2::ZERO, DVec2::X, DVec2::Y],
            indices: vec![0, 1, 2],
            textures: vec![image],
            ..Default::default()
        })
    };
    let wood = native::id("WoodPlanks");
    let panel = group.store(triangle(1., wood), wood);
    let trim = group.store(triangle(4., wood), wood);
    let wall = group.store(triangle(6., wood), wood);
    let solar = group.store(triangle(8., 8), 8);
    let floor = group.store(triangle(12., 0), 0);
    let pieces =
        [(7, panel), (7, solar), (7, trim), (9, wall), (0, floor)].map(|(body, source)| {
            HouseChunk {
                body,
                source,
                draw: match body {
                    0 => HouseDraw::Fixed,
                    7 => HouseDraw::BreakUp,
                    _ => HouseDraw::Individual,
                },
            }
        });
    let packed = batches(Pack::House, &pieces, &group);
    assert_eq!(packed.len(), 3);
    assert_eq!(packed[0].bodies, [7, 7, 9]);
    assert_eq!(packed[0].sources, [panel, trim, wall]);
    assert_eq!(packed[1].sources, [solar]);
    assert_eq!(packed[2].sources, [floor]);
    let hybrid = batches(Pack::Hybrid, &pieces, &group);
    assert_eq!(hybrid.len(), 3);
    assert_eq!(hybrid[0].sources, [panel, trim]);
    assert_eq!(hybrid[1].sources, [solar]);
    assert_eq!(hybrid[2].sources, [floor]);

    for batch in &packed {
        let (mut base, mut start) = (0, 0);
        for (i, &id) in batch.sources.iter().enumerate() {
            let (image, source) = group.body(id);
            let end = base + source.positions.len();
            let mesh = &batch.mesh;
            assert_eq!(batch.image, image);
            assert_eq!(mesh.positions[base..end], source.positions);
            assert_eq!(mesh.normals[base..end], source.normals);
            assert_eq!(mesh.colors[base..end], source.colors);
            assert_eq!(
                mesh.uvs.as_ref().map(|uv| &uv[base..end]),
                source.uvs.as_deref()
            );
            for &index in &source.indices {
                assert_eq!(mesh.indices[start], base as u32 + index);
                start += 1;
            }
            let pivot = if batch.bodies[i] == 0 {
                [0.; 3]
            } else {
                source.bounds().0.as_vec3().to_array()
            };
            assert_eq!(batch.skin.joints[i], (i + 1, pivot));
            assert!(
                batch.skin.vertices[base..end]
                    .iter()
                    .all(|&j| j as usize == i + 1)
            );
            base = end;
        }
        assert_eq!(base, batch.mesh.positions.len());
        assert_eq!(start, batch.mesh.indices.len());
    }
    let mut shard = Shard::default();
    shard.add_house(4, packed);
    assert!(shard.models.contains("[5] = {"));
    assert!(shard.chunks.contains("material = \"WoodPlanks\""));
    assert!(shard.chunks.contains("image = 8,"));
    let glb = gltf::scene(&shard.meshes, &shard.skins);
    assert!(glb.len() < shard.bytes);
    let header = u32::from_le_bytes(glb[12..16].try_into().unwrap()) as usize;
    let scene: serde_json::Value = serde_json::from_slice(&glb[20..20 + header]).unwrap();
    for (i, skin) in scene["skins"].as_array().unwrap().iter().enumerate() {
        for (slot, node) in skin["joints"].as_array().unwrap().iter().enumerate() {
            let name = if slot == 0 {
                format!("r{}", i + 1)
            } else {
                format!("b{}_{slot}", i + 1)
            };
            assert_eq!(
                scene["nodes"][node.as_u64().unwrap() as usize]["name"],
                name
            );
        }
    }
}

#[test]
#[should_panic(expected = "duplicate house source 1")]
fn two_bodies_cannot_claim_the_same_source_in_one_house() {
    let pieces = [1, 2].map(|body| HouseChunk {
        body,
        source: 1,
        draw: HouseDraw::Individual,
    });
    // Validate even chunks the stationary fallback would otherwise skip.
    batches(Pack::Footings, &pieces, &encode::Group::new("duplicate"));
}

#[test]
fn a_full_mesh_must_start_a_new_batch_before_its_next_source() {
    let mut batch = Batch::default();
    let small = gltf::Chunk {
        positions: vec![[0.; 3]; 3],
        indices: vec![0, 1, 2],
        ..Default::default()
    };
    batch
        .mesh
        .indices
        .resize(3 * (encode::MAX_TRIANGLES - 1), 0);
    assert!(batch.fits(&small));
    batch.mesh.indices.extend([0, 1, 2]);
    assert!(!batch.fits(&small));
    batch.mesh.indices.clear();
    batch.mesh.positions.resize(bake::MAX_VERTICES, [0.; 3]);
    assert!(!batch.fits(&small));
}
