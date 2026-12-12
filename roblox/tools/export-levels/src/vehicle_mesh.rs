//! Simplify only the visual mesh, after material and size splits. Positions are in metres.
//! A moved bound would change how MeshData sizes and places the uploaded MeshPart.
use meshopt::{SimplifyOptions, simplify_with_attributes_and_locks_decoder};

use crate::{bake::Baked, encode};

// Aim for half the faces. The absolute error setting and the locks can stop us earlier.
const TARGET_TRIANGLE_DIVISOR: usize = 2;
const ERROR_METRES: f32 = 0.005;
// Normals, RGBA, then (for textured parts) UV.
const WEIGHTS: [f32; 9] = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 1.0, 1.0];

fn simplify(
    positions: &[[f32; 3]],
    attributes: &[[f32; 9]],
    textured: bool,
    indices: &[u32],
) -> Option<Vec<u32>> {
    assert_eq!(positions.len(), attributes.len());
    let target_triangles = indices.len() / 3 / TARGET_TRIANGLE_DIVISOR;
    if target_triangles == 0 {
        return None;
    }
    let extrema = |list: &[u32]| {
        [0, 1, 2].map(|axis| {
            let mut low = list[0] as usize;
            let mut high = low;
            for &index in list {
                let i = index as usize;
                if positions[i][axis] < positions[low][axis] {
                    low = i;
                }
                if positions[i][axis] > positions[high][axis] {
                    high = i;
                }
            }
            [low, high]
        })
    };
    let original = extrema(indices);
    let mut locks = vec![false; positions.len()];
    for i in original.into_iter().flatten() {
        locks[i] = true;
    }
    let result = simplify_with_attributes_and_locks_decoder(
        indices,
        positions,
        attributes.as_flattened(),
        &WEIGHTS[..if textured { 9 } else { 7 }],
        size_of::<[f32; 9]>(),
        &locks,
        target_triangles * 3,
        ERROR_METRES,
        SimplifyOptions::LockBorder | SimplifyOptions::ErrorAbsolute,
        None,
    );
    if result.is_empty() || result.len() >= indices.len() {
        return None;
    }
    // A locked vertex can still lose its last triangle.
    for (axis, pair) in extrema(&result).iter().enumerate() {
        if pair.map(|i| positions[i][axis]) != original[axis].map(|i| positions[i][axis]) {
            return None;
        }
    }
    Some(result)
}

pub fn encode(mesh: &Baked) -> Vec<u8> {
    let bytes = encode::encode(mesh);
    // Simplify the actual exported corners. Decoding welds equal quantized vertices
    // while preserving hard edges, colour seams and both sides of UV splits.
    let chunk = encode::decode(&bytes, 0);
    let attributes: Vec<_> = chunk
        .normals
        .iter()
        .enumerate()
        .map(|(i, &[x, y, z])| {
            let [r, g, b, a] = chunk.colors[i];
            let [u, v] = chunk.uvs.as_ref().map_or([0.; 2], |uv| uv[i]);
            [x, y, z, r, g, b, a, u, v]
        })
        .collect();
    let Some(mut indices) = simplify(
        &chunk.positions,
        &attributes,
        chunk.uvs.is_some(),
        &chunk.indices,
    ) else {
        return bytes;
    };
    // Every source corner welded to the same index packs to the same bytes on the
    // original grid. Reuse one of those corners and drop the now-unused table entries.
    let mut source = vec![0; chunk.positions.len()];
    for (&corner, &original) in chunk.indices.iter().zip(&mesh.indices) {
        source[corner as usize] = original;
    }
    for i in &mut indices {
        *i = source[*i as usize];
    }
    encode::encode_indices(mesh, &indices)
}
