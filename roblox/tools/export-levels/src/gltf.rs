//! Writes baked pieces as one binary glTF (`.glb`) scene, for uploading a whole group
//! to Roblox as a single Model asset (Open Cloud's Assets API) instead of building
//! its meshes in the server at startup. Each piece is a node in its parent's frame, in
//! metres, with its vertex colours (linear, as glTF's COLOR_0 is) and one white
//! material that lets them through.

use std::fmt::Write as _;
use std::path::Path;

use crate::bake::Piece;

const ARRAY_BUFFER: u32 = 34962;
const ELEMENT_ARRAY_BUFFER: u32 = 34963;
const FLOAT: u32 = 5126;
const UNSIGNED_INT: u32 = 5125;

struct Builder {
    bin: Vec<u8>,
    views: Vec<String>,
    accessors: Vec<String>,
}

impl Builder {
    fn view(&mut self, bytes: &[u8], target: u32) -> usize {
        while self.bin.len() % 4 != 0 {
            self.bin.push(0);
        }
        let offset = self.bin.len();
        self.bin.extend_from_slice(bytes);
        self.views.push(format!(
            "{{\"buffer\":0,\"byteOffset\":{offset},\"byteLength\":{},\"target\":{target}}}",
            bytes.len()
        ));
        self.views.len() - 1
    }

    fn floats(&mut self, values: &[f32], width: usize, bounds: bool) -> usize {
        let bytes: Vec<u8> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
        let view = self.view(&bytes, ARRAY_BUFFER);
        let kind = ["", "SCALAR", "VEC2", "VEC3", "VEC4"][width];
        let mut accessor = format!(
            "{{\"bufferView\":{view},\"componentType\":{FLOAT},\"count\":{},\"type\":\"{kind}\"",
            values.len() / width
        );
        if bounds {
            let mut min = vec![f32::INFINITY; width];
            let mut max = vec![f32::NEG_INFINITY; width];
            for vertex in values.chunks(width) {
                for (axis, value) in vertex.iter().enumerate() {
                    min[axis] = min[axis].min(*value);
                    max[axis] = max[axis].max(*value);
                }
            }
            let list = |v: &[f32]| {
                v.iter()
                    .map(|x| format!("{x}"))
                    .collect::<Vec<_>>()
                    .join(",")
            };
            write!(
                accessor,
                ",\"min\":[{}],\"max\":[{}]",
                list(&min),
                list(&max)
            )
            .unwrap();
        }
        accessor.push('}');
        self.accessors.push(accessor);
        self.accessors.len() - 1
    }

    fn indices(&mut self, values: &[u32]) -> usize {
        let bytes: Vec<u8> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
        let view = self.view(&bytes, ELEMENT_ARRAY_BUFFER);
        self.accessors.push(format!(
            "{{\"bufferView\":{view},\"componentType\":{UNSIGNED_INT},\"count\":{},\"type\":\"SCALAR\"}}",
            values.len()
        ));
        self.accessors.len() - 1
    }
}

/// Writes `pieces` (a model tree, each piece's `local` frame in its parent's) as `path`.
pub fn write(path: &Path, pieces: &[Piece]) {
    let mut builder = Builder {
        bin: Vec::new(),
        views: Vec::new(),
        accessors: Vec::new(),
    };
    let mut meshes = Vec::new();
    let mut nodes = Vec::new();
    let mut children: Vec<Vec<usize>> = vec![Vec::new(); pieces.len()];
    let mut roots = Vec::new();
    for (index, piece) in pieces.iter().enumerate() {
        match piece.parent {
            Some(parent) => children[parent].push(index),
            None => roots.push(index),
        }
    }
    for (index, piece) in pieces.iter().enumerate() {
        let mesh = &piece.mesh;
        let mut node = format!("{{\"name\":\"{}\"", piece.name.replace('"', ""));
        if !mesh.indices.is_empty() {
            let flat3 = |v: &[glam::DVec3]| -> Vec<f32> {
                v.iter()
                    .flat_map(|p| [p.x as f32, p.y as f32, p.z as f32])
                    .collect()
            };
            let position = builder.floats(&flat3(&mesh.positions), 3, true);
            let normal = builder.floats(&flat3(&mesh.normals), 3, false);
            let color = builder.floats(&flat3(&mesh.colors), 3, false);
            let indices = builder.indices(&mesh.indices);
            meshes.push(format!(
                "{{\"name\":\"{}\",\"primitives\":[{{\"attributes\":{{\"POSITION\":{position},\"NORMAL\":{normal},\"COLOR_0\":{color}}},\"indices\":{indices},\"material\":0}}]}}",
                piece.name.replace('"', "")
            ));
            write!(node, ",\"mesh\":{}", meshes.len() - 1).unwrap();
        }
        let matrix = piece.local.to_cols_array();
        if piece.local != glam::DMat4::IDENTITY {
            let list: Vec<String> = matrix.iter().map(|v| format!("{}", *v as f32)).collect();
            write!(node, ",\"matrix\":[{}]", list.join(",")).unwrap();
        }
        if !children[index].is_empty() {
            let list: Vec<String> = children[index].iter().map(usize::to_string).collect();
            write!(node, ",\"children\":[{}]", list.join(",")).unwrap();
        }
        node.push('}');
        nodes.push(node);
    }
    while builder.bin.len() % 4 != 0 {
        builder.bin.push(0);
    }
    let roots: Vec<String> = roots.iter().map(usize::to_string).collect();
    let json = format!(
        "{{\"asset\":{{\"version\":\"2.0\",\"generator\":\"sloppy-roblox-export\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[{}]}}],\"nodes\":[{}],\"meshes\":[{}],\"materials\":[{{\"name\":\"vertex colour\",\"pbrMetallicRoughness\":{{\"baseColorFactor\":[1,1,1,1],\"metallicFactor\":0,\"roughnessFactor\":1}}}}],\"accessors\":[{}],\"bufferViews\":[{}],\"buffers\":[{{\"byteLength\":{}}}]}}",
        roots.join(","),
        nodes.join(","),
        meshes.join(","),
        builder.accessors.join(","),
        builder.views.join(","),
        builder.bin.len()
    );
    let mut json = json.into_bytes();
    while json.len() % 4 != 0 {
        json.push(b' ');
    }
    let total = 12 + 8 + json.len() + 8 + builder.bin.len();
    let mut glb = Vec::with_capacity(total);
    glb.extend_from_slice(&0x4654_6C67u32.to_le_bytes());
    glb.extend_from_slice(&2u32.to_le_bytes());
    glb.extend_from_slice(&(total as u32).to_le_bytes());
    glb.extend_from_slice(&(json.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x4E4F_534Au32.to_le_bytes());
    glb.extend_from_slice(&json);
    glb.extend_from_slice(&(builder.bin.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x004E_4942u32.to_le_bytes());
    glb.extend_from_slice(&builder.bin);
    std::fs::write(path, glb).expect("write the glb");
}
