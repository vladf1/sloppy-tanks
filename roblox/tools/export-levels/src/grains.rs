//! The timber walls' shared boards. Every member of a wall has weather and grain of its
//! own, so each would be a mesh and a draw of its own. Members of one shape draw with
//! [`GRAINS`] of their boards instead, each member with one close to its own colours: no
//! board twice in a wall, and no two walls alike.

use std::collections::{BTreeMap, HashSet};

use crate::gltf::Chunk;

/// The boards that members of one shape share.
const GRAINS: usize = 6;

/// How far apart two boards of one shape look: the mean square of their corners' colour
/// differences.
fn distance(a: &[[f32; 3]], b: &[[f32; 3]]) -> f64 {
    let square = |(a, b): (&[f32; 3], &[f32; 3])| {
        let apart = |k: usize| f64::from(a[k] - b[k]).powi(2);
        apart(0) + apart(1) + apart(2)
    };
    a.iter().zip(b).map(square).sum::<f64>() / a.len().max(1) as f64
}

/// The `count` boards that the rest lie nearest to, by the boards' `apart` distances:
/// each added where it helps most, then traded while that brings the rest nearer.
fn nearest_boards(apart: &[Vec<f64>], count: usize) -> Vec<usize> {
    let cost = |picked: &[usize]| -> f64 {
        apart
            .iter()
            .map(|row| picked.iter().map(|&p| row[p]).fold(f64::INFINITY, f64::min))
            .sum()
    };
    let best = |picked: &[usize], slot: usize| {
        (0..apart.len())
            .filter(|board| !picked.contains(board))
            .map(|board| {
                let mut next = picked.to_vec();
                next.insert(slot, board);
                (cost(&next), next)
            })
            .min_by(|a, b| a.0.total_cmp(&b.0))
    };
    let mut picked = Vec::new();
    while picked.len() < count.min(apart.len()) {
        picked = best(&picked, picked.len()).expect("a board to add").1;
    }
    loop {
        let before = cost(&picked);
        for slot in 0..picked.len() {
            let mut rest = picked.clone();
            rest.remove(slot);
            if let Some((after, next)) = best(&rest, slot)
                && after < cost(&picked)
            {
                picked = next;
            }
        }
        if cost(&picked) >= before - 1e-12 {
            return picked;
        }
    }
}

/// Every way to give `members` (rows of distances to the boards) a board each, none
/// twice, the nearest first.
fn arrangements(members: &[Vec<f64>]) -> Vec<(f64, Vec<usize>)> {
    let mut ways = vec![(0.0, Vec::new())];
    for row in members {
        ways = ways
            .into_iter()
            .flat_map(|(cost, taken): (f64, Vec<usize>)| {
                (0..row.len())
                    .filter(|board| !taken.contains(board))
                    .map(|board| {
                        let mut next = taken.clone();
                        next.push(board);
                        (cost + row[board], next)
                    })
                    .collect::<Vec<_>>()
            })
            .collect();
    }
    ways.sort_by(|a, b| a.0.total_cmp(&b.0));
    ways
}

/// The chunk each member's draws with, by the member's chunk id; `walls` lists each
/// wall's members and `chunk` reads one. A shape with no more boards than [`GRAINS`], or
/// that one wall holds more often, keeps its own.
pub fn share<'a>(
    walls: &[Vec<usize>],
    chunk: impl Fn(usize) -> Chunk<'a>,
) -> BTreeMap<usize, usize> {
    // Members by their shape: every corner's place and normal.
    let mut shapes: BTreeMap<Vec<[u32; 6]>, Vec<usize>> = BTreeMap::new();
    let mut colors: BTreeMap<usize, Vec<[f32; 3]>> = BTreeMap::new();
    for &id in walls.iter().flatten() {
        if colors.contains_key(&id) {
            continue;
        }
        let mesh = chunk(id);
        let corners = mesh.indices.iter().map(|&i| i as usize);
        let shape = corners.clone().map(|i| {
            let ([x, y, z], [a, b, c]) = (mesh.positions[i], mesh.normals[i]);
            [x, y, z, a, b, c].map(f32::to_bits)
        });
        shapes.entry(shape.collect()).or_default().push(id);
        let color = corners.map(|i| {
            let [r, g, b, _] = mesh.colors[i];
            [r, g, b]
        });
        colors.insert(id, color.collect());
    }
    let mut boards: Vec<(Vec<usize>, Vec<usize>)> = Vec::new();
    for members in shapes.into_values() {
        let most = |wall: &Vec<usize>| wall.iter().filter(|id| members.contains(id)).count();
        if members.len() <= GRAINS || walls.iter().map(most).max() > Some(GRAINS) {
            continue;
        }
        let apart: Vec<Vec<f64>> = members
            .iter()
            .map(|a| {
                members
                    .iter()
                    .map(|b| distance(&colors[a], &colors[b]))
                    .collect()
            })
            .collect();
        let picked = nearest_boards(&apart, GRAINS);
        boards.push((
            members.clone(),
            picked.iter().map(|&p| members[p]).collect(),
        ));
    }
    let mut shared = BTreeMap::new();
    let mut patterns = HashSet::new();
    for wall in walls {
        // The wall's members of each shape, and the ways to dress them.
        let groups: Vec<(Vec<usize>, &Vec<usize>, Vec<(f64, Vec<usize>)>)> = boards
            .iter()
            .filter_map(|(members, picked)| {
                let own: Vec<usize> = wall
                    .iter()
                    .copied()
                    .filter(|id| members.contains(id))
                    .collect();
                let rows: Vec<Vec<f64>> = own
                    .iter()
                    .map(|id| {
                        picked
                            .iter()
                            .map(|p| distance(&colors[id], &colors[p]))
                            .collect()
                    })
                    .collect();
                (!own.is_empty()).then(|| (own, picked, arrangements(&rows)))
            })
            .collect();
        // The nearest dress no other wall wears: one shape at a time takes its next best.
        let dress = |ways: &[usize]| -> Vec<(usize, usize)> {
            groups
                .iter()
                .zip(ways)
                .flat_map(|((own, picked, all), &way)| {
                    own.iter()
                        .zip(&all[way].1)
                        .map(|(&id, &board)| (id, picked[board]))
                })
                .collect()
        };
        let mut ways = vec![0; groups.len()];
        let mut dressed = dress(&ways);
        let pattern = |dressed: &[(usize, usize)]| -> Vec<usize> {
            dressed.iter().map(|&(_, board)| board).collect()
        };
        while dressed.len() > 1 && patterns.contains(&pattern(&dressed)) {
            let next = (0..groups.len())
                .filter(|&k| ways[k] + 1 < groups[k].2.len())
                .min_by(|&a, &b| {
                    let more = |k: usize| groups[k].2[ways[k] + 1].0 - groups[k].2[ways[k]].0;
                    more(a).total_cmp(&more(b))
                });
            let Some(k) = next else { break };
            ways[k] += 1;
            dressed = dress(&ways);
        }
        patterns.insert(pattern(&dressed));
        shared.extend(dressed.into_iter().filter(|(id, board)| id != board));
    }
    shared
}

#[cfg(test)]
mod tests {
    use super::*;

    fn board(id: usize, width: f32, shade: f32) -> Chunk<'static> {
        Chunk {
            id,
            positions: vec![[0.0; 3], [width, 0.0, 0.0], [0.0, 1.0, 0.0]],
            normals: vec![[0.0, 0.0, 1.0]; 3],
            colors: vec![[shade, shade, shade, 1.0]; 3],
            uvs: None,
            see_through: false,
            indices: vec![0, 1, 2],
            image: None,
        }
    }

    #[test]
    fn walls_share_six_near_boards_and_no_two_look_alike() {
        // Ten walls of three members of one shape, and one of a shape of its own.
        let walls: Vec<Vec<usize>> = (0..10)
            .map(|w| (0..4).map(|m| w * 4 + m + 1).collect())
            .collect();
        let read = |id: usize| {
            let lone = id == 4;
            let shade = (id * 7 % 40) as f32 / 40.0;
            board(id, if lone { 2.0 } else { 1.0 }, shade)
        };
        let shared = share(&walls, read);
        let drawn = |id: &usize| *shared.get(id).unwrap_or(id);
        let used: HashSet<usize> = walls.iter().flatten().map(drawn).collect();
        assert_eq!(used.len(), GRAINS + 1);
        assert_eq!(drawn(&4), 4);
        let patterns: HashSet<Vec<usize>> = walls
            .iter()
            .map(|wall| {
                let pattern: Vec<usize> = wall.iter().map(drawn).collect();
                assert_eq!(pattern.iter().collect::<HashSet<_>>().len(), pattern.len());
                pattern
            })
            .collect();
        assert_eq!(patterns.len(), walls.len());
    }
}
