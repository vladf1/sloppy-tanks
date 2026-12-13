//! Simplify the exported mesh, after material and size splits. Positions are in metres.
//! A moved bound would change how MeshData sizes and places the uploaded MeshPart.
use meshopt::{SimplifyOptions, simplify_with_attributes_and_locks_decoder};

use crate::{bake::Baked, encode};

// Aim for half the faces. The absolute error setting and the locks can stop us earlier.
const TARGET_TRIANGLE_DIVISOR: usize = 2;
const ERROR_METRES: f32 = 0.005;
// Normals, RGBA, then (for textured parts) UV.
const WEIGHTS: [f32; 9] = [0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 1.0, 1.0];

// The baker adds reversed triangles for two-sided surfaces. Their edges
// look interior to meshoptimizer, so LockBorder alone lets it erase whole
// pennants and foliage cards at zero geometric error.
fn lock_two_sided(indices: &[u32], locks: &mut [bool]) {
    let mut faces = std::collections::HashSet::new();
    for &[a, b, c] in indices.as_chunks::<3>().0 {
        if faces.contains(&[a, c, b]) || faces.contains(&[c, b, a]) || faces.contains(&[b, a, c]) {
            for i in [a, b, c] {
                locks[i as usize] = true;
            }
        }
        faces.insert([a, b, c]);
    }
}

fn simplify(
    positions: &[[f32; 3]],
    attributes: &[[f32; 9]],
    textured: bool,
    indices: &[u32],
    hull: Option<Vec<bool>>,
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
    let mut locks = hull.clone().unwrap_or_else(|| vec![false; positions.len()]);
    for i in original.into_iter().flatten() {
        locks[i] = true;
    }
    lock_two_sided(indices, &mut locks);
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
    if let Some(mut required) = hull {
        for &index in &result {
            required[index as usize] = false;
        }
        if required.contains(&true) {
            return None;
        }
    }
    Some(result)
}

pub fn visual(mesh: &Baked) -> Vec<u8> {
    pack(mesh, false)
}

pub fn debris(mesh: &Baked) -> Vec<u8> {
    pack(mesh, true)
}

// FallenPieces enables collisions for these meshes. Keep the vertices of the
// original convex hull and any points missed by the single-precision hull fit.
fn hull_locks(positions: &[[f32; 3]]) -> Option<Vec<bool>> {
    use glam::DVec3;
    use parry3d::{math::Vector3, transformation::try_convex_hull};
    let points: Vec<_> = positions.iter().copied().map(Vector3::from_array).collect();
    let (vertices, faces) = try_convex_hull(&points).ok()?;
    if vertices.len() < 4 || faces.is_empty() {
        return None;
    }
    let vertex = |i: u32| DVec3::from(vertices[i as usize].to_array().map(f64::from));
    let mut locks = vec![false; positions.len()];
    for v in &vertices {
        locks[points.iter().position(|p| p == v)?] = true;
    }
    for [a, b, c] in faces {
        let a = vertex(a);
        let normal = (vertex(b) - a).cross(vertex(c) - a);
        for (lock, p) in locks.iter_mut().zip(positions) {
            *lock |= normal.dot(DVec3::from(p.map(f64::from)) - a) > 0.;
        }
    }
    Some(locks)
}

fn pack(mesh: &Baked, collides: bool) -> Vec<u8> {
    let bytes = encode::encode(mesh);
    // Simplify the actual exported corners. Decoding welds equal quantized vertices
    // while preserving hard edges, colour seams and both sides of UV splits.
    let chunk = encode::decode(&bytes, 0);
    let hull = if collides {
        let Some(locks) = hull_locks(&chunk.positions) else {
            return bytes;
        };
        Some(locks)
    } else {
        None
    };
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
        hull,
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

#[cfg(test)]
mod tests {
    use super::*;
    use glam::DVec3;

    #[test]
    fn reversed_faces_lock_both_sides_even_with_rotated_indices() {
        let mut locks = [false; 6];
        lock_two_sided(&[0, 1, 2, 3, 4, 5, 2, 1, 0], &mut locks);
        assert_eq!(locks, [true, true, true, false, false, false]);
    }

    #[test]
    fn debris_keeps_non_extremal_hull_points_while_reducing_flat_faces() {
        // Only the two centres can collapse. The first protrudes by just
        // 1 mm, with another corner already setting the bounding box.
        let mut mesh = Baked::default();
        for x in [0., 4.] {
            let start = mesh.positions.len() as u32;
            mesh.positions.extend([
                DVec3::new(x, 0., 0.),
                DVec3::new(x + 2., 0., 0.),
                DVec3::new(x + 2., 2., 0.),
                DVec3::new(x, 2., 0.),
                DVec3::new(x + 1., 1., if x == 0. { 0.001 } else { 0. }),
            ]);
            for i in 0..4 {
                mesh.indices
                    .extend([start + i, start + (i + 1) % 4, start + 4]);
            }
        }
        mesh.positions.extend([
            DVec3::new(6., 0., 0.002),
            DVec3::new(6., 1., 0.002),
            DVec3::new(6., 1., -1.),
        ]);
        mesh.indices.extend([10, 11, 12]);
        mesh.colors = vec![DVec3::ONE; mesh.positions.len()];
        mesh.normals = vec![DVec3::Z; mesh.positions.len()];
        mesh.textures = vec![0; mesh.triangle_count()];
        let visual = encode::decode(&visual(&mesh), 0);
        let reduced = encode::decode(&debris(&mesh), 0);
        assert!(reduced.indices.len() < mesh.indices.len());
        assert!(reduced.indices.len() > visual.indices.len());
        assert!(
            reduced
                .positions
                .iter()
                .any(|&[x, y, z]| x < 2. && y > 0. && z > 0.)
        );
    }
}
