//! Writes baked pieces as one binary glTF (`.glb`) scene, for uploading a whole group
//! to Roblox as a single Model asset (Open Cloud's Assets API) instead of building
//! its meshes in the server at startup. Each piece is a node in its parent's frame, in
//! metres, with its vertex colours and one white material that lets them through. The
//! colours are sRGB, not glTF's linear: Roblox's importer reads COLOR_0 as sRGB.

use std::fmt::Write as _;
use std::path::Path;

use crate::bake::Piece;

const ARRAY_BUFFER: u32 = 34962;
const ELEMENT_ARRAY_BUFFER: u32 = 34963;
const FLOAT: u32 = 5126;
const UNSIGNED_INT: u32 = 5125;
const UNSIGNED_SHORT: u32 = 5123;
const UNSIGNED_BYTE: u32 = 5121;

struct Builder {
    bin: Vec<u8>,
    views: Vec<String>,
    accessors: Vec<String>,
}

impl Builder {
    fn view(&mut self, bytes: &[u8], target: u32) -> usize {
        while !self.bin.len().is_multiple_of(4) {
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

    /// Triangle corners, as 16-bit indices when every vertex fits (most chunks).
    fn indices(&mut self, values: &[u32]) -> usize {
        let short = values.iter().all(|&v| v <= u16::MAX as u32);
        let (bytes, kind): (Vec<u8>, u32) = if short {
            let bytes = values
                .iter()
                .flat_map(|&v| (v as u16).to_le_bytes())
                .collect();
            (bytes, UNSIGNED_SHORT)
        } else {
            (
                values.iter().flat_map(|v| v.to_le_bytes()).collect(),
                UNSIGNED_INT,
            )
        };
        let view = self.view(&bytes, ELEMENT_ARRAY_BUFFER);
        self.accessors.push(format!(
            "{{\"bufferView\":{view},\"componentType\":{kind},\"count\":{},\"type\":\"SCALAR\"}}",
            values.len()
        ));
        self.accessors.len() - 1
    }

    /// Vertex colours (sRGB and opacity, 0 to 1) as normalized bytes, four to a vertex
    /// so each element keeps the 4-byte alignment vertex attributes need: the port's
    /// colours are bytes already, so this loses nothing against floats.
    fn colors(&mut self, values: impl Iterator<Item = [f32; 4]>) -> usize {
        let bytes: Vec<u8> = values
            .flat_map(|c| c.map(|v| (v.clamp(0.0, 1.0) * 255.0).round() as u8))
            .collect();
        let view = self.view(&bytes, ARRAY_BUFFER);
        self.accessors.push(format!(
            "{{\"bufferView\":{view},\"componentType\":{UNSIGNED_BYTE},\"normalized\":true,\"count\":{},\"type\":\"VEC4\"}}",
            bytes.len() / 4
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
            let color = builder.colors(mesh.colors.iter().map(|c| {
                let c = c.map(crate::bake::linear_to_srgb);
                [c.x as f32, c.y as f32, c.z as f32, 1.0]
            }));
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
    while !builder.bin.len().is_multiple_of(4) {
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

/// One mesh chunk of a group as its bytes decode (`encode::decode`, what `MeshData`
/// builds an EditableMesh from): a vertex per distinct corner, in its piece's frame.
#[derive(Default)]
pub struct Chunk<'a> {
    /// Its 1-based id in the group's index: its node is `c<id>`.
    pub id: usize,
    pub positions: Vec<[f32; 3]>,
    pub normals: Vec<[f32; 3]>,
    /// sRGB and opacity, 0 to 1.
    pub colors: Vec<[f32; 4]>,
    pub uvs: Option<Vec<[f32; 2]>>,
    pub see_through: bool,
    pub indices: Vec<u32>,
    /// The image it samples (`Meshes/Images` id), embedded as its material's texture.
    pub image: Option<(u16, &'a crate::bake::Image)>,
}

/// The texture alpha below which a cut-out image is clear (the trees'
/// `FOLIAGE_CUTOFF`).
const CUTOUT: f32 = 0.35;

impl Chunk<'_> {
    pub fn bounds(&self) -> (glam::DVec3, glam::DVec3) {
        use glam::DVec3;
        let (low, high) = self.positions.iter().fold(
            (DVec3::splat(f64::INFINITY), DVec3::splat(f64::NEG_INFINITY)),
            |(l, h), &p| {
                let p = glam::Vec3::from_array(p).as_dvec3();
                (l.min(p), h.max(p))
            },
        );
        ((low + high) / 2.0, high - low)
    }
}

/// No interpolation: each vertex follows a single joint, at full weight.
/// Joint 0 is an unweighted root at the origin. Other joints are siblings with distinct names.
#[derive(Default)]
pub struct Skin {
    pub joints: Vec<(usize, [f32; 3])>,
    pub vertices: Vec<u8>,
}

impl Skin {
    fn write(
        &self,
        id: usize,
        builder: &mut Builder,
        nodes: &mut Vec<String>,
        attributes: &mut String,
    ) -> String {
        use serde_json::json;
        assert!(
            self.vertices
                .iter()
                .all(|&joint| (1..=self.joints.len()).contains(&(joint as usize)))
        );
        let root = nodes.len();
        let joints: Vec<_> = (root..=root + self.joints.len()).collect();
        nodes.push(json!({"name": format!("r{id}"), "children": &joints[1..]}).to_string());
        let mut bind = glam::Mat4::IDENTITY.to_cols_array().to_vec();
        for &(body, [x, y, z]) in &self.joints {
            // The same half turn as the mesh, with inverse translations in column order.
            nodes.push(json!({"name":format!("b{id}_{body}"),"translation":[-x,y,-z]}).to_string());
            bind.extend(glam::Mat4::from_translation(glam::vec3(x, -y, z)).to_cols_array());
        }
        let matrices = builder.untyped_view(
            &bind
                .iter()
                .flat_map(|v| v.to_le_bytes())
                .collect::<Vec<_>>(),
        );
        let inverse = builder.accessors.len();
        builder.accessors.push(
            json!({"bufferView":matrices,"componentType":FLOAT,"count":joints.len(),"type":"MAT4"})
                .to_string(),
        );
        let indices = self
            .vertices
            .iter()
            .flat_map(|&j| [j, 0, 0, 0])
            .collect::<Vec<_>>();
        let view = builder.view(&indices, ARRAY_BUFFER);
        let joint_ids = builder.accessors.len();
        builder.accessors.push(json!({"bufferView":view,"componentType":UNSIGNED_BYTE,"count":self.vertices.len(),"type":"VEC4"}).to_string());
        let weights = builder.floats(&[1., 0., 0., 0.].repeat(self.vertices.len()), 4, false);
        write!(
            attributes,
            ",\"JOINTS_0\":{joint_ids},\"WEIGHTS_0\":{weights}"
        )
        .unwrap();
        json!({"name":format!("s{id}"),"skeleton":root,"joints":joints,"inverseBindMatrices":inverse}).to_string()
    }
}

/// Encodes a group's mesh chunks as a GLB scene: a node `c<id>` per chunk at the identity,
/// each with its own mesh (a group stores identical chunks once), on one white
/// vertex-colour material or on its image's material, the image embedded as a PNG.
/// Roblox's importer turns a scene 180° about Y (glTF's +Z forward to Roblox's −Z),
/// so positions and normals are written as (−x, y, −z): imported, a part's vertices lie
/// as the EditableMesh path places them.
pub fn scene(chunks: &[Chunk], rigs: &[Skin]) -> Vec<u8> {
    assert!(rigs.is_empty() || rigs.len() == chunks.len());
    let mut builder = Builder {
        bin: Vec::new(),
        views: Vec::new(),
        accessors: Vec::new(),
    };
    let mut materials = vec![
        "{\"name\":\"vertex colour\",\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,1,1,1],\"metallicFactor\":0,\"roughnessFactor\":1}}".to_string(),
    ];
    let mut textures = Vec::new();
    let mut images = Vec::new();
    let mut image_materials: Vec<(u16, usize)> = Vec::new();
    let mut meshes = Vec::new();
    let mut nodes = Vec::new();
    let mut roots = Vec::new();
    let mut skins = Vec::new();
    for (i, chunk) in chunks.iter().enumerate() {
        let material = match chunk.image {
            None => 0,
            Some((id, image)) => match image_materials.iter().find(|(known, _)| *known == id) {
                Some(&(_, material)) => material,
                None => {
                    let view = builder.untyped_view(&png_bytes(image));
                    images.push(format!(
                        "{{\"name\":\"image {id}\",\"bufferView\":{view},\"mimeType\":\"image/png\"}}"
                    ));
                    textures.push(format!("{{\"sampler\":0,\"source\":{}}}", images.len() - 1));
                    let alpha = if image.channels == 4 {
                        format!(",\"alphaMode\":\"MASK\",\"alphaCutoff\":{CUTOUT}")
                    } else {
                        String::new()
                    };
                    materials.push(format!(
                        "{{\"name\":\"image {id}\",\"pbrMetallicRoughness\":{{\"baseColorFactor\":[1,1,1,1],\"baseColorTexture\":{{\"index\":{}}},\"metallicFactor\":0,\"roughnessFactor\":1}}{alpha}}}",
                        textures.len() - 1
                    ));
                    image_materials.push((id, materials.len() - 1));
                    materials.len() - 1
                }
            },
        };
        let turned =
            |v: &[[f32; 3]]| -> Vec<f32> { v.iter().flat_map(|p| [-p[0], p[1], -p[2]]).collect() };
        let position = builder.floats(&turned(&chunk.positions), 3, true);
        let normal = builder.floats(&turned(&chunk.normals), 3, false);
        let color = builder.colors(chunk.colors.iter().copied());
        let mut attributes =
            format!("\"POSITION\":{position},\"NORMAL\":{normal},\"COLOR_0\":{color}");
        if let Some(uvs) = &chunk.uvs {
            let flat: Vec<f32> = uvs.iter().flatten().copied().collect();
            let uv = builder.floats(&flat, 2, false);
            write!(attributes, ",\"TEXCOORD_0\":{uv}").unwrap();
        }
        let mut binding = String::new();
        if let Some(rig) = rigs.get(i) {
            assert_eq!(rig.vertices.len(), chunk.positions.len());
            roots.push(nodes.len().to_string());
            skins.push(rig.write(chunk.id, &mut builder, &mut nodes, &mut attributes));
            binding = format!(",\"skin\":{i}");
        }
        let indices = builder.indices(&chunk.indices);
        meshes.push(format!(
            "{{\"name\":\"c{}\",\"primitives\":[{{\"attributes\":{{{attributes}}},\"indices\":{indices},\"material\":{material}}}]}}",
            chunk.id
        ));
        roots.push(nodes.len().to_string());
        nodes.push(format!(
            "{{\"name\":\"c{}\",\"mesh\":{}{binding}}}",
            chunk.id,
            meshes.len() - 1
        ));
    }
    let mut json = format!(
        "{{\"asset\":{{\"version\":\"2.0\",\"generator\":\"sloppy-roblox-export\"}},\"scene\":0,\"scenes\":[{{\"nodes\":[{}]}}],\"nodes\":[{}],\"meshes\":[{}],\"materials\":[{}]",
        roots.join(","),
        nodes.join(","),
        meshes.join(","),
        materials.join(",")
    );
    if !skins.is_empty() {
        write!(json, ",\"skins\":[{}]", skins.join(",")).unwrap();
    }
    if !images.is_empty() {
        // Linear magnification, trilinear minification, repeating.
        write!(
            json,
            ",\"textures\":[{}],\"images\":[{}],\"samplers\":[{{\"magFilter\":9729,\"minFilter\":9987,\"wrapS\":10497,\"wrapT\":10497}}]",
            textures.join(","),
            images.join(",")
        )
        .unwrap();
    }
    write!(
        json,
        ",\"accessors\":[{}],\"bufferViews\":[{}],\"buffers\":[{{\"byteLength\":{}}}]}}",
        builder.accessors.join(","),
        builder.views.join(","),
        builder.bin.len()
    )
    .unwrap();
    pack(json, builder.bin)
}

impl Builder {
    /// A view of image bytes or inverse bind matrices (no buffer target).
    fn untyped_view(&mut self, bytes: &[u8]) -> usize {
        while !self.bin.len().is_multiple_of(4) {
            self.bin.push(0);
        }
        let offset = self.bin.len();
        self.bin.extend_from_slice(bytes);
        self.views.push(format!(
            "{{\"buffer\":0,\"byteOffset\":{offset},\"byteLength\":{}}}",
            bytes.len()
        ));
        self.views.len() - 1
    }
}

/// A binary glTF of `json` and its buffer.
fn pack(json: String, mut bin: Vec<u8>) -> Vec<u8> {
    while !bin.len().is_multiple_of(4) {
        bin.push(0);
    }
    let mut json = json.into_bytes();
    while !json.len().is_multiple_of(4) {
        json.push(b' ');
    }
    let total = 12 + 8 + json.len() + 8 + bin.len();
    let mut glb = Vec::with_capacity(total);
    glb.extend_from_slice(&0x4654_6C67u32.to_le_bytes());
    glb.extend_from_slice(&2u32.to_le_bytes());
    glb.extend_from_slice(&(total as u32).to_le_bytes());
    glb.extend_from_slice(&(json.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x4E4F_534Au32.to_le_bytes());
    glb.extend_from_slice(&json);
    glb.extend_from_slice(&(bin.len() as u32).to_le_bytes());
    glb.extend_from_slice(&0x004E_4942u32.to_le_bytes());
    glb.extend_from_slice(&bin);
    glb
}

/// An image's sRGB bytes (rows from the top) as a PNG.
fn png_bytes(image: &crate::bake::Image) -> Vec<u8> {
    let color = if image.channels == 4 {
        image::ExtendedColorType::Rgba8
    } else {
        image::ExtendedColorType::Rgb8
    };
    let mut out = Vec::new();
    image::ImageEncoder::write_image(
        image::codecs::png::PngEncoder::new(&mut out),
        &image.pixels,
        image.width as u32,
        image.height as u32,
        color,
    )
    .expect("encode a png");
    out
}
