//! Senda's houses drawn from models made in Blender instead of
//! [`super::house_model`]'s boxes, for the styles [`HOUSE_MODELS`] lists. The models come
//! in one file the page downloads as a hashed runtime file ([`MODELS_PATH`], packed from
//! Blender's exports, [`super::house_pack`]) and hands over with [`install`]; until then,
//! and natively without one, the coded house stands. A model drawn for one
//! lot fits every lot of its styles ([`ModelFit`]): mirrored for a garage on the other
//! side, stretched to the lot's box, wall top and ridge.
//!
//! Its meshes are named `<HousePart>__<Surface>` (`FrontWall__Siding`,
//! `LeftRoof__Roof`, `Ground__Stone`): each lies in the plane of one of the coded
//! house's [`HousePart`]s and is painted as that finish, so the importer hands them to
//! the structural house as its [`CottagePieces`], and the coded structure (its colliders,
//! supports and the cells each part is drawn from) cuts them when it breaks exactly as
//! it cuts the coded meshes. Layout, colliders and navigation stay the coded house's.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::f64::consts::FRAC_PI_2;
use std::sync::{Arc, Mutex};

use glam::{DVec2, DVec3};

use super::batching::batch;
use super::building_kit::{Palette, Surface, uv_per_metre};
use super::house_model::{
    CottagePiece, CottagePieces, cottage_pieces, grime, paint_cottage_whole, palette_for,
};
use super::model_primitives::Cache;
use super::tank_kit::KitMeshes;
use super::village_ground::{fbm, noise};
use crate::geometry::Mesh;
use crate::geometry::{narrow, widen};
use crate::scene::Node;
use crate::sim::arena::cover_turn;
use crate::sim::house_layout::{
    HOUSE_MODELS, HouseDesign, HouseModel, HousePart, HousePlan, ModelFit, PLINTH, SENDA_STYLES,
    house_model, wall_frames,
};
use crate::sim::kinds::CoverKind;

/// The runtime file every model downloads in.
pub const MODELS_PATH: &str = "models/houses.bin";

/// Glass nearer than this (m) is one pane: a bar crosses it.
const PANE_JOIN: f64 = 0.02;

/// An imported model: its meshes by part and finish, in the build frame of the lot it was
/// drawn for (ridge along z, front +z, ground at y = 0), or fitted to another lot.
pub struct ImportedHouse {
    meshes: Vec<(HousePart, Surface, Arc<Mesh>)>,
    /// The office and entry before the front (`Entry__<Surface>`), drawn as a cover of
    /// their own ([`standing_entry`]); a fitted house keeps none.
    entry: Vec<(Surface, Arc<Mesh>)>,
}

impl ImportedHouse {
    /// `part`'s meshes by finish, its stucco weathered up to `ridge` as the coded
    /// house's siding is (its material reads vertex colours).
    fn part_meshes(&self, part: HousePart, ridge: f64) -> KitMeshes<Surface> {
        let mut meshes: KitMeshes<Surface> = self
            .meshes
            .iter()
            .filter(|(p, ..)| *p == part)
            .map(|(_, surface, mesh)| (*surface, mesh.clone()))
            .collect();
        let streaked = meshes
            .iter()
            .find(|(surface, _)| *surface == Surface::Siding)
            .map(|(_, mesh)| mesh.colors.clone())
            .unwrap_or_default();
        grime(&mut meshes, ridge);
        for (surface, mesh) in &mut meshes {
            if *surface == Surface::Siding {
                soil(Arc::make_mut(mesh), ridge, &streaked);
            }
        }
        meshes
    }

    /// The window glass in wall `index` as `[u0, y0, u1, y1]` in its frame: triangles that
    /// touch are one pane, however many bars cross it.
    fn panes(&self, design: &HouseDesign, index: usize) -> Vec<[f64; 4]> {
        let (center, _, along, _) = wall_frames(design.w, design.d)[index];
        let mut panes: Vec<[f64; 4]> = Vec::new();
        let glass = self
            .meshes
            .iter()
            .filter(|(part, surface, _)| *part == HousePart::wall(index) && *surface == Surface::Glass);
        for (_, _, mesh) in glass {
            for corners in mesh.indices.as_ref().expect("indexed").as_chunks::<3>().0 {
                let mut pane = [f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY];
                for &corner in corners {
                    let p = widen(mesh.positions[corner as usize]);
                    let (u, y) = ((p - center).dot(along), p.y);
                    pane = [pane[0].min(u), pane[1].min(y), pane[2].max(u), pane[3].max(y)];
                }
                while let Some(touching) = panes.iter().position(|other| {
                    (0..2).all(|axis| {
                        pane[axis] < other[axis + 2] + PANE_JOIN && other[axis] < pane[axis + 2] + PANE_JOIN
                    })
                }) {
                    let other = panes.swap_remove(touching);
                    pane = [
                        pane[0].min(other[0]),
                        pane[1].min(other[1]),
                        pane[2].max(other[2]),
                        pane[3].max(other[3]),
                    ];
                }
                panes.push(pane);
            }
        }
        panes
    }

    /// Each mesh's part (`Entry` for the entry's), finish and triangle count, for
    /// measuring.
    pub fn summary(&self) -> Vec<(String, String, usize)> {
        let triangles =
            |mesh: &Mesh| mesh.indices.as_ref().map_or(mesh.positions.len(), Vec::len) / 3;
        self.meshes
            .iter()
            .map(|(part, surface, mesh)| (format!("{part:?}"), surface, mesh))
            .chain(
                self.entry
                    .iter()
                    .map(|(surface, mesh)| (ENTRY_PART.to_string(), surface, mesh)),
            )
            .map(|(part, surface, mesh)| (part, format!("{surface:?}"), triangles(mesh)))
            .collect()
    }
}

/// The installed models by name: what [`install`] read, not a store of built values, so
/// a plain map that installing fills and [`uninstall`] empties.
static MODELS: Mutex<Option<HashMap<&'static str, Arc<ImportedHouse>>>> = Mutex::new(None);
/// A fitted model's key: its name and its fit's measures (the mirror folded in).
type FitKey = (&'static str, [u64; 6]);
/// The installed models fitted to other lots, by name and fit.
static FITTED: Cache<FitKey, ImportedHouse> = Cache::new("imported_house::FITTED");
/// The entries' meshes fitted to their covers, by model and fit, in the cover's frame.
static ENTRIES: Cache<FitKey, Vec<(Surface, Arc<Mesh>)>> = Cache::new("imported_house::ENTRIES");
/// The node prefix of a model's office and entry.
const ENTRY_PART: &str = "Entry";

/// Install every model the bytes of [`MODELS_PATH`] hold; an error installs none and leaves
/// the coded houses.
pub fn install(bytes: &[u8]) -> Result<(), String> {
    install_models(bytes, |_| true)
}

/// Install only the model `name` from the bytes of [`MODELS_PATH`] (the render lab draws
/// one at a time).
pub fn install_model(name: &str, bytes: &[u8]) -> Result<(), String> {
    install_models(bytes, |model| model == name)?;
    if installed(name) {
        Ok(())
    } else {
        Err(format!("no house model {name} in the file"))
    }
}

fn install_models(bytes: &[u8], wanted: impl Fn(&str) -> bool) -> Result<(), String> {
    let mut houses = Vec::new();
    for (name, house) in parse_pack(bytes)? {
        let model = HOUSE_MODELS
            .iter()
            .find(|model| model.name == name)
            .ok_or_else(|| format!("no house model {name}"))?;
        if wanted(model.name) {
            houses.push((model.name, Arc::new(house)));
        }
    }
    MODELS
        .lock()
        .expect("house models")
        .get_or_insert_with(HashMap::new)
        .extend(houses);
    FITTED.clear();
    ENTRIES.clear();
    Ok(())
}

/// Go back to the coded houses (the render lab compares the two).
pub fn uninstall() {
    MODELS.lock().expect("house models").take();
    FITTED.clear();
    ENTRIES.clear();
}

/// Whether the model `name` is installed.
pub fn installed(name: &str) -> bool {
    MODELS
        .lock()
        .expect("house models")
        .as_ref()
        .is_some_and(|models| models.contains_key(name))
}

/// The imported model for `design`, fitted to its lot, if its style has one installed.
fn model_for(design: &HouseDesign) -> Option<Arc<ImportedHouse>> {
    let (model, fit) = house_model(design)?;
    let source = MODELS
        .lock()
        .expect("house models")
        .as_ref()?
        .get(model.name)?
        .clone();
    if fit.identity() {
        return Some(source);
    }
    Some(FITTED.get_or_insert(fit_key(model.name, &fit), || source.fitted(&fit)))
}

/// A fit's cache key: the model's name and the fit's measures (the mirror folded in).
fn fit_key(name: &'static str, fit: &ModelFit) -> FitKey {
    (
        name,
        [
            fit.scale_x,
            fit.scale_z,
            fit.from.0,
            fit.from.1,
            fit.to.0,
            fit.to.1,
        ]
        .map(|v| v.to_bits() ^ u64::from(fit.mirror)),
    )
}

/// `mesh` fitted by `fit`: each point placed, normals with it, a mirror's triangles
/// turned back to face out.
fn fitted_mesh(mesh: &Mesh, fit: &ModelFit) -> Mesh {
    let mut mesh = mesh.clone();
    for (p, n) in mesh.positions.iter_mut().zip(&mut mesh.normals) {
        let at = widen(*p);
        *n = narrow(fit.normal(widen(*n), at.y));
        *p = narrow(fit.point(at));
    }
    if fit.mirror
        && let Some(indices) = &mut mesh.indices
    {
        for triangle in indices.as_chunks_mut::<3>().0 {
            triangle.swap(1, 2);
        }
    }
    mesh
}

impl ImportedHouse {
    /// The model fitted to a lot: each point placed by `fit`, normals with it, a mirror's
    /// triangles turned back to face out and its flanks and slopes swapped. The entry is
    /// fitted for its cover alone ([`standing_entry`]).
    pub fn fitted(&self, fit: &ModelFit) -> ImportedHouse {
        let meshes = self
            .meshes
            .iter()
            .map(|(part, surface, mesh)| {
                let part = if fit.mirror {
                    mirrored(*part, fit.mirror_z)
                } else {
                    *part
                };
                (part, *surface, Arc::new(fitted_mesh(mesh, fit)))
            })
            .collect();
        ImportedHouse {
            meshes,
            entry: Vec::new(),
        }
    }

    /// The entry's meshes fitted by `fit`, then moved and turned by `place` into its
    /// cover's frame.
    fn fitted_entry(
        &self,
        fit: &ModelFit,
        place: impl Fn(DVec3) -> DVec3,
        turn: f64,
    ) -> Vec<(Surface, Arc<Mesh>)> {
        self.entry
            .iter()
            .map(|(surface, mesh)| {
                let mut mesh = fitted_mesh(mesh, fit);
                for (p, n) in mesh.positions.iter_mut().zip(&mut mesh.normals) {
                    *p = narrow(place(widen(*p)));
                    *n = narrow(turned(widen(*n), turn));
                }
                (*surface, Arc::new(mesh))
            })
            .collect()
    }
}

/// [`entry_source`] from the shipped models, whatever is installed.
#[cfg(test)]
pub(super) fn shipped_entry_source(plan: HousePlan, size: (f64, f64, f64)) -> Option<EntrySource> {
    let EntryFit { model, fit, centre, turn } = entry_fit(plan, size)?;
    // Parsed once: the entry tests ask for every shape's model in turn.
    static PACK: std::sync::LazyLock<Vec<(String, ImportedHouse)>> = std::sync::LazyLock::new(|| {
        let path = format!("{}/../../public/{MODELS_PATH}", env!("CARGO_MANIFEST_DIR"));
        let pack = std::fs::read(&path).expect("the models are shipped");
        parse_pack(&pack).expect("the shipped models parse")
    });
    let house = &PACK.iter().find(|(name, _)| name == model.name)?.1;
    let meshes = house.fitted_entry(&fit, |p| turned(p - centre, turn), turn);
    Some(EntrySource {
        meshes: Some(Arc::new(meshes)),
        ..entry_source(plan, 0.0, 0.0, size)?
    })
}

/// The part a mirror across x (or across z, `along_z`) draws `part` as.
fn mirrored(part: HousePart, along_z: bool) -> HousePart {
    use HousePart::{
        BackRoof, BackWall, FrontRoof, FrontWall, LeftRoof, LeftWall, RightRoof, RightWall,
    };
    match (part, along_z) {
        (RightWall, false) => LeftWall,
        (LeftWall, false) => RightWall,
        (RightRoof, false) => LeftRoof,
        (LeftRoof, false) => RightRoof,
        (FrontWall, true) => BackWall,
        (BackWall, true) => FrontWall,
        (FrontRoof, true) => BackRoof,
        (BackRoof, true) => FrontRoof,
        (other, _) => other,
    }
}

/// The structural house's pieces for `design`: its imported model's where it has one,
/// otherwise the coded ones. The wall openings (where torn boards keep clear) are the
/// coded house's, cut where the plan, and so the model, has them, and the model's panes,
/// which are often wider.
pub(super) fn house_pieces(design: &HouseDesign, x: f64, z: f64, ground: bool) -> CottagePieces {
    let coded = cottage_pieces(design, x, z, ground);
    let Some(model) = model_for(design) else {
        return coded;
    };
    let palette = palette_for(design, x, z);
    let mut parts = Vec::new();
    let mut yard = Node::group("");
    for part in HousePart::ALL {
        let meshes = model.part_meshes(part, coded.roof.ridge);
        if part == HousePart::Ground {
            continue;
        }
        parts.push(CottagePiece {
            part,
            meshes,
            shingles: None,
            nodes: Vec::new(),
        });
    }
    // The plinth, driveway, path and planting stay the coded house's: they are the lot's.
    if ground {
        yard = coded.ground;
    }
    let panes = std::array::from_fn(|wall| model.panes(design, wall));
    let mut openings = coded.openings;
    for (openings, panes) in openings.iter_mut().zip(&panes) {
        openings.extend(panes);
    }
    CottagePieces {
        roof: coded.roof,
        palette,
        parts,
        openings,
        panes,
        ground: yard,
    }
}

/// The standing house drawn from its imported model, every part whole: one draw per
/// finish, turned into the world as the coded house is; `None` for a house without one.
pub(super) fn standing_imported(design: &HouseDesign, x: f64, z: f64) -> Option<Node> {
    let model = model_for(design)?;
    let palette = palette_for(design, x, z);
    let ridge = design.roof().ridge;
    let mut group = Node::group("");
    for part in HousePart::ALL {
        paint_cottage_whole(&mut group, model.part_meshes(part, ridge), design, &palette);
    }
    // The lot's yard as the coded house draws it (its pieces' ground).
    group
        .children
        .push(cottage_pieces(design, x, z, true).ground);
    batch(&mut group);
    group.set_rotation_euler(0.0, design.yaw(), 0.0);
    Some(group)
}

/// How an office and entry is drawn for its cover: its house's model, the fit that
/// mirrors and stretches it as its house is, where that fit puts the entry's box centre
/// in the house's build frame and the turn (radians) from that frame to the cover's.
struct EntryFit {
    model: &'static HouseModel,
    fit: ModelFit,
    centre: DVec3,
    turn: f64,
}

/// [`EntryFit`] for a cover: `plan` is its house's (the cover carries it) and `(w, d, h)`
/// the cover's box, `w` across the house's front and `d` out from it. The entry stands
/// below the house's wall top, where its house's fit is a stretch along each axis, so the
/// box fixes that fit: the entry is mirrored and stretched exactly as its house is.
fn entry_fit(plan: HousePlan, (w, d, h): (f64, f64, f64)) -> Option<EntryFit> {
    let style = SENDA_STYLES[usize::from(plan.style) % SENDA_STYLES.len()];
    let model = HOUSE_MODELS.iter().find(|model| {
        model
            .styles
            .iter()
            .any(|&other| SENDA_STYLES[usize::from(other)] == style)
    })?;
    let authored = model.authored();
    let entry = authored.entry?;
    // A house whose door is in its eave wall is built a quarter turn round: its street
    // front is the build frame's +x wall, and its street frame turns back from it.
    let along = authored.door_wall == 2;
    let (build_w, build_d) = if along { (d, w) } else { (w, d) };
    let lift = h / entry.h;
    let fit = ModelFit {
        mirror: plan.garage != authored.garage,
        mirror_z: along,
        scale_x: build_w / entry.w,
        scale_z: build_d / entry.d,
        from: (authored.wall, authored.ridge),
        to: (
            authored.wall * lift,
            authored.ridge - authored.wall + authored.wall * lift,
        ),
    };
    Some(EntryFit {
        model,
        fit,
        centre: fit.point(DVec3::new(entry.x, 0.0, entry.z)),
        turn: if along { -FRAC_PI_2 } else { 0.0 },
    })
}

/// `p` turned `angle` (radians) about +y, as a house's build frame turns into the world.
fn turned(p: DVec3, angle: f64) -> DVec3 {
    let (sin, cos) = angle.sin_cos();
    DVec3::new(p.x * cos + p.z * sin, p.y, -p.x * sin + p.z * cos)
}

/// The office and entry before a planned house, standing, for its cover at `(x, z)`
/// ([`entry_fit`]): drawn in the cover's frame, the house's street frame about the box's
/// middle, which the cover turns into the world. `None` while the house's model is not
/// installed.
pub(super) fn standing_entry(
    plan: HousePlan,
    x: f64,
    z: f64,
    size: (f64, f64, f64),
) -> Option<Node> {
    let source = entry_source(plan, x, z, size)?;
    let meshes = source.meshes?;
    let mut group = Node::group("");
    paint_cottage_whole(&mut group, (*meshes).clone(), &source.design, &source.palette);
    batch(&mut group);
    Some(group)
}

/// What an entry is drawn from: its house's model of it fitted to its cover, in the cover's
/// frame (`None` while that model is not installed), and its house's design and paints.
pub(super) struct EntrySource {
    pub meshes: Option<Arc<KitMeshes<Surface>>>,
    pub design: HouseDesign,
    pub palette: Palette,
}

/// [`EntrySource`] for the entry before a house of `plan` whose cover stands at `(x, z)`
/// with a box of `size`.
pub(super) fn entry_source(
    plan: HousePlan,
    x: f64,
    z: f64,
    size: (f64, f64, f64),
) -> Option<EntrySource> {
    let EntryFit {
        model,
        fit,
        centre,
        turn,
    } = entry_fit(plan, size)?;
    let source = MODELS
        .lock()
        .expect("house models")
        .as_ref()
        .and_then(|models| models.get(model.name).cloned());
    let meshes = source.map(|source| {
        ENTRIES.get_or_insert(fit_key(model.name, &fit), || {
            let mut meshes = source.fitted_entry(&fit, |p| turned(p - centre, turn), turn);
            grime(&mut meshes, fit.to.1);
            meshes
        })
    });
    // The house's centre, for its paint (its roof's shade varies with where it stands).
    let offset = turned(centre, cover_turn(CoverKind::Concrete, Some(plan)) + turn);
    let (house_x, house_z) = (x - offset.x, z - offset.z);
    let authored = model.authored();
    let design = HouseDesign::planned(
        house_x,
        house_z,
        authored.w,
        authored.d,
        authored.ridge,
        plan,
    );
    let palette = palette_for(&design, house_x, house_z);
    Some(EntrySource {
        meshes,
        design,
        palette,
    })
}

fn part_named(name: &str) -> Option<HousePart> {
    HousePart::ALL
        .into_iter()
        .find(|part| format!("{part:?}") == name)
}

fn surface_named(name: &str) -> Option<Surface> {
    use super::tank_kit::Finishes;
    Surface::ALL
        .iter()
        .copied()
        .find(|surface| format!("{surface:?}") == name)
}

/// The models the bytes of [`MODELS_PATH`] hold, by name ([`super::house_pack`]).
pub fn parse_pack(bytes: &[u8]) -> Result<Vec<(String, ImportedHouse)>, String> {
    super::house_pack::unpack(bytes)?
        .into_iter()
        .map(|(name, objects)| {
            let house = house_from(objects).map_err(|error| format!("{name}: {error}"))?;
            Ok((name, house))
        })
        .collect()
}

/// A model from its objects, named `<HousePart>__<Surface>` (or `Entry__<Surface>`, the
/// office and entry before the front), in the build frame (Blender's +Y up and -Z forward
/// export lands there as is), their metre UVs scaled to each finish's texture.
fn house_from(mut objects: Vec<(String, Mesh)>) -> Result<ImportedHouse, String> {
    let mut meshes = Vec::new();
    let mut entry = Vec::new();
    let panels = solar_panels(&objects);
    // A roof is cut into the house's parts, and a slope or a valley runs on across them: it
    // weathers as one.
    let mut roofs: Vec<Option<Tiles>> = (objects.iter_mut())
        .map(|(name, mesh)| {
            let surface = name.split('.').next()?.split_once("__")?.1;
            (surface_named(surface)? == Surface::Roof).then(|| {
                let tiles = round_tiles(mesh);
                split_rows(mesh);
                tiles
            })
        })
        .collect();
    let weather = Weather::new(roofs.iter().flatten());
    for ((name, mut mesh), tiles) in objects.into_iter().zip(&mut roofs) {
        let base = name.split('.').next().unwrap_or(&name);
        let Some((part, surface)) = base.split_once("__") else {
            return Err(format!("object {name} is not <HousePart>__<Surface>"));
        };
        let part = if part == ENTRY_PART {
            None
        } else {
            Some(part_named(part).ok_or_else(|| format!("no part {part}"))?)
        };
        let surface = surface_named(surface).ok_or_else(|| format!("no surface {surface}"))?;
        let uv_scale = uv_per_metre(surface) as f32;
        for uv in &mut mesh.uvs {
            *uv = uv.map(|c| c * uv_scale);
        }
        if let Some(tiles) = tiles.take() {
            tile_tones(&mut mesh, &tiles, &panels, &weather);
        }
        match part {
            Some(part) => meshes.push((part, surface, Arc::new(mesh))),
            None => entry.push((surface, Arc::new(mesh))),
        }
    }
    let panes: Vec<(HousePart, Arc<Mesh>)> = meshes
        .iter()
        .filter(|(_, surface, _)| *surface == Surface::Glass)
        .map(|(part, _, mesh)| (*part, mesh.clone()))
        .collect();
    for (part, surface, mesh) in &mut meshes {
        if *surface == Surface::Siding {
            cut_across(Arc::make_mut(mesh), (PLINTH + SPLASH_BAND.0) as f32);
        }
        let glass = panes.iter().find(|(wall, _)| wall == part);
        if let (Surface::Siding, Some((_, glass))) = (*surface, glass) {
            streak_wall(Arc::make_mut(mesh), glass, &entry);
        }
    }
    Ok(ImportedHouse { meshes, entry })
}

/// The triangles of the solar panels on a house's roof.
fn solar_panels(objects: &[(String, Mesh)]) -> Vec<[DVec3; 3]> {
    let mut panels = Vec::new();
    for (_, mesh) in objects.iter().filter(|(name, _)| name.contains("__Solar")) {
        let indices = mesh.indices.as_deref().unwrap_or_default();
        for t in indices.as_chunks::<3>().0 {
            panels.push(t.map(|i| widen(mesh.positions[i as usize])));
        }
    }
    panels
}

/// Whether a tile at `p` on a slope facing `top` lies under `panel`, or so near it that a
/// slipped one would reach it.
fn lies_under(p: DVec3, top: DVec3, panel: &[DVec3; 3]) -> bool {
    let middle = (panel[0] + panel[1] + panel[2]) / 3.0;
    if (p - middle).dot(top).abs() > 0.3 {
        return false;
    }
    let side = |k: usize| {
        let (a, b) = (panel[k], panel[(k + 1) % 3]);
        let along = (b - a) - top * (b - a).dot(top);
        let inward = top.cross(along).normalize_or_zero();
        let way = inward.dot(middle - a).signum();
        (p - a).dot(inward) * way
    };
    (0..3).all(|k| side(k) > -PANEL_ROOM)
}

/// What a tract house's stucco keeps of its paint at its foot, linear: dust and splashed
/// soil, warmer than the coded cottages' grime.
const STUCCO_FOOT: [f32; 3] = [0.61, 0.58, 0.55];
/// The splash band over the plinth, where rain throws the soil up the wall: its height (m)
/// and how much of the way from the foot's light to clean the wall has come at its top.
const SPLASH_BAND: (f64, f32) = (0.7, 0.72);

/// Cuts the `wall`'s triangles that cross the level `y` in two along it, so its vertex
/// colours can turn there.
fn cut_across(wall: &mut Mesh, y: f32) {
    let Some(indices) = wall.indices.take() else {
        return;
    };
    let mut kept = Vec::with_capacity(indices.len() * 2);
    // Where the edge from `a` to `b` meets the level.
    let meet = |wall: &mut Mesh, a: u32, b: u32| {
        let (a, b) = (a as usize, b as usize);
        let (from, to) = (wall.positions[a], wall.positions[b]);
        let t = (y - from[1]) / (to[1] - from[1]);
        let between = |i: usize| from[i] + (to[i] - from[i]) * t;
        wall.positions.push([between(0), y, between(2)]);
        wall.normals.push(wall.normals[a]);
        let (from, to) = (wall.uvs[a], wall.uvs[b]);
        wall.uvs
            .push(std::array::from_fn(|i| from[i] + (to[i] - from[i]) * t));
        wall.positions.len() as u32 - 1
    };
    for &corners in indices.as_chunks::<3>().0 {
        let above = corners.map(|i| wall.positions[i as usize][1] > y + 0.002);
        let below = corners.map(|i| wall.positions[i as usize][1] < y - 0.002);
        // The corner alone on its side of the level, the other two both across it.
        let alone = (0..3).find(|&k| {
            let (b, c) = ((k + 1) % 3, (k + 2) % 3);
            (above[k] && below[b] && below[c]) || (below[k] && above[b] && above[c])
        });
        let Some(k) = alone else {
            kept.extend(corners);
            continue;
        };
        let [a, b, c] = [corners[k], corners[(k + 1) % 3], corners[(k + 2) % 3]];
        let (ab, ac) = (meet(wall, a, b), meet(wall, a, c));
        kept.extend([a, ab, ac, ab, b, c, ab, c, ac]);
    }
    wall.indices = Some(kept);
}

/// The streaks rain leaves down the stucco under a window's sill: how far out from the
/// pane the wall's face stands and the sill's height (`house_kit.py`), how far proud of
/// the wall they are drawn and past the pane they reach on either side, their length down
/// the wall (m).
const PANE_DEPTH: f64 = 0.11;
const SILL_HEIGHT: f64 = 0.035;
const STREAK_PROUD: f64 = 0.006;
const STREAK_PAST: f64 = 0.06;
const STREAK_LENGTH: (f64, f64) = (0.5, 1.3);
/// The drips: how far along the sill each edge between them lies, what the wall keeps of
/// its light there under the sill, and how much of the streak's length it runs down.
const DRIPS: [(f64, f32, f64); 7] = [
    (0.0, 1.0, 0.3),
    (0.1, 0.6, 1.0),
    (0.27, 0.91, 0.5),
    (0.48, 0.7, 0.75),
    (0.7, 0.93, 0.4),
    (0.9, 0.64, 0.85),
    (1.0, 1.0, 0.3),
];
/// What the wall's returns into a window, round its pane, keep of the wall's light.
const REVEAL_LIGHT: f32 = 0.5;
/// How far past its pane a window's frame reaches at most (m).
const FRAME_REACH: f64 = 0.12;
/// How far (m) from a streak's plane the stucco it runs down may lie, and how far apart it is
/// looked for down the wall and across the streak.
const ON_STUCCO: f64 = 0.02;
const STUCCO_STEP: (f64, f64) = (0.05, 7.0);

/// Whether `q` lies in one of the triangles `faces`, whichever way they wind.
fn covered(faces: &[[DVec2; 3]], q: DVec2) -> bool {
    faces.iter().any(|[a, b, c]| {
        let side = |from: DVec2, to: DVec2| (to - from).perp_dot(q - from);
        let sides = [side(*a, *b), side(*b, *c), side(*c, *a)];
        sides.iter().all(|&d| d >= -1e-6) || sides.iter().all(|&d| d <= 1e-6)
    })
}

/// Adds the streaks under each of `panes`' windows to its `wall`, in the wall's own draw:
/// their light (the wall's elsewhere) is left in the vertex colours for [`soil`]. They keep
/// to the stucco: a pane in a garage door has none under it, and one over a door stops above
/// its frame. None runs down behind the `entry`, which stands apart from the house.
fn streak_wall(wall: &mut Mesh, panes: &Mesh, entry: &[(Surface, Arc<Mesh>)]) {
    let Some(panes_indices) = &panes.indices else {
        return;
    };
    wall.colors = vec![[1.0; 3]; wall.positions.len()];
    let (entry_low, entry_high) = entry
        .iter()
        .flat_map(|(_, mesh)| &mesh.positions)
        .fold((DVec3::INFINITY, DVec3::NEG_INFINITY), |(low, high), &p| {
            (low.min(widen(p)), high.max(widen(p)))
        });
    let metres = uv_per_metre(Surface::Siding) as f32;
    let faces = wall.positions.len();
    let stucco: Vec<([DVec3; 3], DVec3)> = (wall.indices.iter())
        .flat_map(|indices| indices.as_chunks::<3>().0)
        .map(|t| {
            let points = t.map(|i| widen(wall.positions[i as usize]));
            (points, widen(wall.normals[t[0] as usize]))
        })
        .collect();
    // The upright panes: how far out each one's wall faces, which way its width runs, and
    // its corners across and up.
    let upright: Vec<(DVec3, DVec3, f64, DVec3, DVec3)> = panes_indices
        .as_chunks::<6>()
        .0
        .iter()
        .filter_map(|quad| {
            let out = widen(panes.normals[quad[0] as usize]);
            if out.y.abs() > 0.01 {
                return None;
            }
            let along = DVec3::Y.cross(out).normalize();
            let depth = widen(panes.positions[quad[0] as usize]).dot(out);
            let corners = quad.iter().map(|&i| widen(panes.positions[i as usize]));
            let (low, high) = corners.fold(
                (DVec3::INFINITY, DVec3::NEG_INFINITY),
                |(low, high), p| {
                    let p = DVec3::new(p.dot(along), p.y, 0.0);
                    (low.min(p), high.max(p))
                },
            );
            Some((out, along, depth, low, high))
        })
        .collect();
    for &(out, along, depth, low, high) in &upright {
        for i in 0..faces {
            let p = widen(wall.positions[i]);
            let (u, inward) = (p.dot(along), p.dot(out) - depth);
            if widen(wall.normals[i]).dot(out).abs() < 0.5
                && (low.x - FRAME_REACH..high.x + FRAME_REACH).contains(&u)
                && (low.y - FRAME_REACH..high.y + FRAME_REACH).contains(&p.y)
                && (-0.05..PANE_DEPTH + 0.02).contains(&inward)
            {
                wall.colors[i] = [REVEAL_LIGHT; 3];
            }
        }
        let chance = ((low.x * 12.9898 + low.y * 78.233 + depth * 37.719).sin() * 43_758.547)
            .fract()
            .abs();
        let top = low.y - SILL_HEIGHT;
        let length = (STREAK_LENGTH.0 + (STREAK_LENGTH.1 - STREAK_LENGTH.0) * chance)
            .min(top - PLINTH - 0.1);
        // It ends above the head of a window below it.
        let length = upright
            .iter()
            .filter(|(_, _, _, l, h)| h.y < low.y && l.x < high.x + 0.2 && h.x > low.x - 0.2)
            .fold(length, |length, (.., h)| length.min(top - h.y - 2.0 * FRAME_REACH));
        let (from, to) = (low.x - STREAK_PAST, high.x + STREAK_PAST);
        // It ends where the stucco under the sill does, clear of the frame there.
        let behind: Vec<[DVec2; 3]> = stucco
            .iter()
            .filter(|(points, normal)| {
                normal.dot(out) > 0.99
                    && (points[0].dot(out) - depth - PANE_DEPTH).abs() < ON_STUCCO
            })
            .map(|(points, _)| points.map(|p| DVec2::new(p.dot(along), p.y)))
            .collect();
        let (down, across) = STUCCO_STEP;
        let bare = (1..=(length / down).ceil() as usize).find(|&row| {
            let y = top - down * row as f64;
            !(0..=across as usize).all(|k| {
                let u = from + (to - from) * k as f64 / across;
                covered(&behind, DVec2::new(u, y))
            })
        });
        let length = bare.map_or(length, |row| {
            length.min(down * (row - 1) as f64 - FRAME_REACH)
        });
        if length < 0.15 {
            continue;
        }
        let feet = [from, to].map(|u| {
            along * u + out * (depth + PANE_DEPTH + STREAK_PROUD) + DVec3::Y * (top - length)
        });
        if feet
            .iter()
            .any(|p| p.cmpge(entry_low).all() && p.cmple(entry_high).all())
        {
            continue;
        }
        let (Some(indices), first) = (&mut wall.indices, wall.positions.len() as u32) else {
            return;
        };
        for k in 0..DRIPS.len() {
            // From one end of the sill or the other.
            let (share, light, run) = DRIPS[if chance < 0.5 { k } else { DRIPS.len() - 1 - k }];
            let u = from + (to - from) * share;
            for (y, light) in [(top, light), (top - length * run, 1.0)] {
                let p = along * u + out * (depth + PANE_DEPTH + STREAK_PROUD) + DVec3::Y * y;
                wall.positions.push(narrow(p));
                wall.normals.push(narrow(out));
                wall.uvs.push([u as f32 * metres, y as f32 * metres]);
                wall.colors.push([light, light * 0.985, light * 0.96]);
            }
        }
        for k in 0..DRIPS.len() as u32 - 1 {
            let a = first + 2 * k;
            // Wound to face out whichever end they start from.
            indices.extend(if chance < 0.5 {
                [a, a + 1, a + 3, a, a + 3, a + 2]
            } else {
                [a, a + 3, a + 1, a, a + 2, a + 3]
            });
        }
    }
}

/// Soils a stucco wall from [`STUCCO_FOOT`] at the plinth, up through its splash band
/// ([`SPLASH_BAND`], cut into it by [`cut_across`]) to clean at the `ridge`, and darker by
/// its `streaks`' light ([`streak_wall`]), where it has any.
fn soil(wall: &mut Mesh, ridge: f64, streaks: &[[f32; 3]]) {
    let span = (ridge - PLINTH).max(1.0) as f32;
    wall.colors = wall
        .positions
        .iter()
        .enumerate()
        .map(|(i, p)| {
            let (band, reached) = (SPLASH_BAND.0 as f32, SPLASH_BAND.1);
            let over = p[1] - PLINTH as f32;
            let up = if over < band {
                reached * over / band
            } else {
                reached + (1.0 - reached) * (over - band) / (span - band).max(0.1)
            };
            let streak = streaks.get(i).copied().unwrap_or([1.0; 3]);
            std::array::from_fn(|c| (STUCCO_FOOT[c] + (1.0 - STUCCO_FOOT[c]) * up) * streak[c])
        })
        .collect();
}

/// Roof tiles' tones: rows of tiles are split into lengths of at most this (m) so a row
/// can change along its run, and a triangle whose shortest side is over this (m) is the
/// sheet under the rows, which is left whole.
const TILE_RUN: f32 = 8.0;
const TILE_ROW: f32 = 0.4;
/// How far each tile's brightness strays either way, and the soft weathering's: its
/// patches' size (m) and depth, and the light a slope keeps at its eave, where dirt
/// gathers.
const TILE_STRAY: f32 = 0.08;
const ROOF_WEATHER: (f64, f32) = (4.5, 0.2);
/// How a slope fades from its ridge, bleached by the sun, to its eave, which dirt washes
/// down to: its tint at the ridge, and at the eave of the cleanest and the most weathered.
const RIDGE_TINT: [f32; 3] = [1.3, 1.34, 1.37];
const EAVE_TINTS: [[f32; 3]; 2] = [[0.8, 0.76, 0.72], [0.58, 0.55, 0.53]];
/// The line of dirt along a slope's eave: how high up it reaches (m), and its light.
const EAVE_LINE: (f64, f32) = (0.12, 0.78);
/// The least light a slope keeps however old, worn and drained it is.
const ROOF_DARKEST: f32 = 0.62;
/// The lichen and soot a slope's worn part gathers: its patches' size (m), the tint at
/// their thickest, and how the slope's age moves the level its noise has to pass.
const ROOF_WORN: (f64, [f32; 3]) = (3.4, [0.56, 0.6, 0.62]);
const ROOF_WORN_LEVEL: (f64, f64) = (0.66, 0.38);
/// The runs rain leaves down a slope: how wide (m), and how far their light strays.
const ROOF_RUNS: (f64, f32) = (0.7, 0.26);
/// How far (m) from a valley, where two slopes drain, its dirt reaches, and its tint.
const VALLEY_REACH: f64 = 1.1;
const VALLEY_TINT: [f32; 3] = [0.5, 0.48, 0.47];

/// The Blender kit's tile course (`house_kit.py`): the height of a course's upright lip on
/// clay and on flat tile, and how far its top runs up the slope from there (m).
const LIP_HEIGHTS: [f64; 2] = [0.0466, 0.03];
const LIP_RUN: f64 = 0.136;
/// Edges between faces that turn less than this (its cosine) are a barrel's crest.
const CREST_TURN: f64 = 0.55;
/// How far a barrel's side turns back up at its foot, from its flat facet toward its
/// crest: seen from overhead the side turned away lies near edge-on, and glints there.
const BARREL_FOOT: f64 = 0.68;
/// The light a barrel keeps at its crest and down in the valley beside it, and a course's
/// lip at its top and foot.
const BARREL_LIGHT: (f32, f32) = (1.0, 0.83);
/// How far a lip leans back toward its slope: upright, each row of them drew the same
/// sawtooth across the whole roof from the overhead camera.
const LIP_LEAN: f64 = 2.6;
const LIP_LIGHT: (f32, f32) = (0.88, 0.75);

/// The kit's barrel: half its width, and its height on clay and on flat tile (m); and the
/// length of a course on each.
const BARREL_HALF: f64 = 0.15 * 0.533;
const BARREL_HEIGHTS: [f64; 2] = [0.07 * 0.533, 0.025 * 0.533];
const TILE_COURSES: [f64; 2] = [0.42 * 0.533, 0.34 * 0.533];
/// The tiles laid over the model's own where a slope wears out first, replaced ones:
/// how far they stand proud of it (m), the share of the tiles that get one in the thick of a
/// group ([`Weather::broken`]), their tints (a sooty, a paler and a barely different kind) and how far a
/// tint strays to warm or cool.
const LAID_PROUD: f64 = 0.007;
/// How far a laid tile's light turns to its sides, as a barrel's does.
const LAID_ROUND: f64 = 0.4;
const LAID_SHARE: f64 = 0.3;
const LAID_TINTS: [(f64, f64); 3] = [(0.87, 0.94), (1.04, 1.11), (0.94, 1.0)];
const LAID_WARM: f64 = 0.04;
/// The groups they keep to: their size (m), the level the noise has to pass, and how high
/// (m) over the eave they still are; the others lie as far from a valley as its dirt.
const LAID_GROUP: (f64, f64, f64) = (1.3, 0.64, 0.4);
/// How far (m) from a solar panel no tile is laid.
const PANEL_ROOM: f64 = 0.25;
/// A barrel of the model's tiles: its crest from the eave's end up, the way its slope
/// faces and its height.
struct Barrel {
    low: DVec3,
    high: DVec3,
    top: DVec3,
    height: f64,
}

/// The upper edge of a course's lip from end to end, the way its slope faces and the lip's
/// height.
struct Lip {
    ends: [DVec3; 2],
    top: DVec3,
    height: f64,
}

/// One slope of a roof: the way it faces, how far its plane stands out that way, and its
/// eave's and its ridge's heights.
struct Slope {
    top: DVec3,
    out: f64,
    low: f64,
    high: f64,
}

/// What [`round_tiles`] finds of a roof's tiles: its barrels and its courses' lips.
#[derive(Default)]
struct Tiles {
    barrels: Vec<Barrel>,
    lips: Vec<Lip>,
}

impl Lip {
    fn course(&self) -> f64 {
        let flat = (self.height - LIP_HEIGHTS[1]).abs() < 0.005;
        TILE_COURSES[usize::from(flat)]
    }

    fn shares_slope(&self, barrel: &Barrel) -> bool {
        self.top.dot(barrel.top) > 0.999 && (self.ends[0] - barrel.low).dot(barrel.top).abs() < 0.03
    }
}

impl Slope {
    /// Whether `p`, on tiles facing about `normal`, lies on the slope.
    fn holds(&self, p: DVec3, normal: DVec3) -> bool {
        (p.dot(self.top) - self.out).abs() < 0.12 && normal.dot(self.top) > 0.85
    }
}

/// How a roof has weathered: its slopes, each its own age, and its valleys.
struct Weather {
    slopes: Vec<Slope>,
    valleys: Vec<DVec3>,
}

impl Weather {
    /// The weather of a whole roof, from the tiles of all its pieces.
    fn new<'a>(pieces: impl Iterator<Item = &'a Tiles> + Clone) -> Weather {
        let mut slopes: Vec<Slope> = Vec::new();
        let barrels = || pieces.clone().flat_map(|tiles| &tiles.barrels);
        let ends = barrels().flat_map(|b| [(b.top, b.low), (b.top, b.high)]);
        let lips = pieces.clone().flat_map(|tiles| &tiles.lips);
        for (top, at) in ends.chain(lips.map(|lip| (lip.top, lip.ends[0]))) {
            let out = at.dot(top);
            let same = |s: &&mut Slope| s.top.dot(top) > 0.999 && (s.out - out).abs() < 0.12;
            if let Some(slope) = slopes.iter_mut().find(same) {
                slope.low = slope.low.min(at.y);
                slope.high = slope.high.max(at.y);
            } else {
                slopes.push(Slope {
                    top,
                    out,
                    low: at.y,
                    high: at.y,
                });
            }
        }
        // A valley runs where barrels end above their slope's eave and none carries on
        // below them, as it does past the cut between two pieces: one spot of it every half
        // metre or so.
        let cell = |p: DVec3, size: f64| (p / size).round().as_ivec3().to_array();
        let mut tops: BTreeSet<[i32; 3]> = BTreeSet::new();
        for barrel in barrels() {
            let [x, y, z] = cell(barrel.high, 0.15);
            for near in 0..27 {
                tops.insert([x + near % 3 - 1, y + near / 3 % 3 - 1, z + near / 9 - 1]);
            }
        }
        let valleys: BTreeMap<[i32; 3], DVec3> = barrels()
            .filter(|barrel| {
                let slope = slopes.iter().find(|s| s.holds(barrel.low, barrel.top));
                slope.is_some_and(|slope| barrel.low.y > slope.low + 0.35)
                    && !tops.contains(&cell(barrel.low, 0.15))
            })
            .map(|barrel| (cell(barrel.low, 0.5), barrel.low))
            .collect();
        Weather {
            slopes,
            valleys: valleys.into_values().collect(),
        }
    }

    /// How worn the slope `k` is at `p`, from 0 to 1: in one or two wide patches, few on
    /// a clean slope.
    fn worn(&self, k: usize, p: DVec3) -> f64 {
        let (size, _) = ROOF_WORN;
        let (clean, old) = ROOF_WORN_LEVEL;
        let level = clean + (old - clean) * self.age(k);
        let patch = fbm(p.x / size + 7.3 * k as f64, p.z / size, 211);
        ((patch - level) / 0.16).clamp(0.0, 1.0)
    }

    /// How near `p` lies to a valley, from 0 at its dirt's reach to 1 in it.
    fn drained(&self, p: DVec3) -> f64 {
        let nearest = (self.valleys.iter())
            .map(|at| at.distance_squared(p))
            .fold(f64::INFINITY, f64::min);
        (1.0 - nearest.sqrt() / VALLEY_REACH).clamp(0.0, 1.0)
    }

    /// How many of the slope `k`'s tiles have been replaced about `p`, from 0 to 1: a tight
    /// group here and there along its eave and its valleys, where water stands longest.
    fn broken(&self, k: usize, p: DVec3) -> f64 {
        let (size, level, over_eave) = LAID_GROUP;
        if p.y - self.slopes[k].low > over_eave && self.drained(p) <= 0.0 {
            return 0.0;
        }
        let group = fbm(p.x / size + 3.1 * k as f64, p.z / size, 227);
        ((group - level) / 0.08).clamp(0.0, 1.0)
    }

    /// How old the slope `k` looks, from 0 to 1.
    fn age(&self, k: usize) -> f64 {
        let top = self.slopes[k].top;
        let seed = k as f64 * 12.9898 + top.x * 78.233 + top.z * 37.719;
        (seed.sin() * 43_758.545).fract().abs()
    }

    /// The slope `p` lies on, on tiles facing about `normal`.
    fn slope(&self, p: DVec3, normal: DVec3) -> Option<usize> {
        (0..self.slopes.len())
            .filter(|&k| self.slopes[k].holds(p, normal))
            .max_by(|&a, &b| {
                let facing = |k: usize| self.slopes[k].top.dot(normal);
                facing(a).total_cmp(&facing(b))
            })
    }

    /// The tint the weather leaves at `p`, on tiles facing about `normal`.
    fn tint(&self, p: DVec3, normal: DVec3) -> [f32; 3] {
        let (size, depth) = ROOF_WEATHER;
        let mottle = 1.0 + 2.0 * depth * (fbm(p.x / size, p.z / size, 97) as f32 - 0.5);
        let Some(k) = self.slope(p, normal) else {
            return [mottle; 3];
        };
        let slope = &self.slopes[k];
        let age = self.age(k) as f32;
        let up = ((p.y - slope.low) / (slope.high - slope.low).max(0.5)).clamp(0.0, 1.0) as f32;
        // Runs of dirt down the slope, thickening toward its eave.
        let across = p.dot(slope.top.cross(DVec3::Y).normalize_or_zero());
        let (width, stray) = ROOF_RUNS;
        let run = noise(across / width, k as f64 * 5.7, 223) as f32 - 0.5;
        let run = 1.0 + 2.0 * stray * run * (1.0 - 0.6 * up);
        let drained = self.drained(p) as f32;
        let worn = self.worn(k, p) as f32;
        let (line, dirt) = EAVE_LINE;
        let eave_line = if p.y - slope.low < line { dirt } else { 1.0 };
        std::array::from_fn(|c| {
            let eave = EAVE_TINTS[0][c] + (EAVE_TINTS[1][c] - EAVE_TINTS[0][c]) * age;
            let faded = eave + (RIDGE_TINT[c] - eave) * up;
            let toward = |tint: f32, share: f32| 1.0 + (tint - 1.0) * share;
            let dirt = eave_line * toward(ROOF_WORN.1[c], worn) * toward(VALLEY_TINT[c], drained);
            mottle * run * (faded * dirt).max(ROOF_DARKEST)
        })
    }
}

impl Tiles {
    /// The first course line at or above `barrel`'s foot, as a length up its crest (m), the
    /// courses' length and their lips' height: `None` where its slope has no course.
    fn courses(&self, barrel: &Barrel) -> Option<(f64, f64, f64)> {
        let up = (barrel.high - barrel.low).normalize();
        let lip = self.lips.iter().find(|lip| lip.shares_slope(barrel))?;
        let course = lip.course();
        let first = (lip.ends[0] - barrel.low).dot(up).rem_euclid(course);
        Some((first, course, lip.height))
    }
}

/// A vertex's place to 2 mm, its three coordinates packed so that keys sort as the places
/// do, x first; a house is far smaller than the 2 km each holds either way.
fn place_key(p: [f32; 3]) -> u64 {
    p.iter().fold(0, |key, c| {
        key << 21 | ((c * 500.0).round() as i64 + (1 << 20)) as u64
    })
}

/// Shades a roof's tiles round without moving a vertex. The model's barrels are two flat
/// facets and its courses one flat wedge across them, so in the sun every wedge showed
/// between the crests as a pale chip. The facets' normals here meet at the crest, the wedge
/// takes its slope's own normal, and the vertex colours, which [`tile_tones`] goes on to
/// tone, darken the valleys the wedges run down into.
fn round_tiles(mesh: &mut Mesh) -> Tiles {
    let mut tiles = Tiles::default();
    let Some(indices) = &mesh.indices else {
        return tiles;
    };
    let triangles = indices.as_chunks::<3>().0;
    let place = |i: u32| widen(mesh.positions[i as usize]);
    let facing = |i: u32| widen(mesh.normals[i as usize]);
    // Each face has corners of its own, so an edge two faces share is found by its place:
    // by the ranks of its ends among all places, which sort as the places do. Both sorts
    // order (key, index) pairs, so the binary holds one sort for the two.
    let mut order: Vec<(u64, u32)> = mesh
        .positions
        .iter()
        .map(|&p| place_key(p))
        .zip(0..)
        .collect();
    order.sort_unstable();
    let mut ranks = vec![0u32; order.len()];
    for pair in order.windows(2) {
        let [(before_key, before), (key, i)] = [pair[0], pair[1]];
        ranks[i as usize] = ranks[before as usize] + u32::from(key != before_key);
    }
    let corners = |side: u32| {
        let (t, k) = (&triangles[side as usize / 3], side as usize % 3);
        [t[k], t[(k + 1) % 3], t[(k + 2) % 3]]
    };
    // Every triangle's sides by their ends, an edge's faces in the mesh's order.
    let mut edges: Vec<(u64, u32)> = (0..triangles.len() as u32 * 3)
        .map(|side| {
            let [a, b, _] = corners(side).map(|i| u64::from(ranks[i as usize]));
            (a.min(b) << 32 | a.max(b), side)
        })
        .collect();
    edges.sort_unstable();
    let mut normals: Vec<Option<DVec3>> = vec![None; mesh.positions.len()];
    let mut light: Vec<Option<f32>> = vec![None; mesh.positions.len()];
    // The crest's normal over each way a barrel's facet turns.
    let turn = |facet: DVec3| (facet * 50.0).round().as_ivec3().to_array();
    let mut crests: BTreeMap<[i32; 3], DVec3> = BTreeMap::new();
    // The corners whose neighbours in their own face are still to follow them: a crest's,
    // a wedge's top or a lip's edge.
    let mut crest = vec![false; mesh.positions.len()];
    let mut wedge = vec![false; mesh.positions.len()];
    let mut edge = vec![false; mesh.positions.len()];
    for sides in edges.chunk_by(|a, b| a.0 == b.0) {
        let &[(_, one), (_, two)] = sides else {
            continue;
        };
        let (one, two) = (corners(one), corners(two));
        let (n, m) = (facing(one[0]), facing(two[0]));
        let convex = (place(two[2]) - place(two[0])).dot(n) < -1e-4;
        if !convex || n.dot(m) > 0.9999 {
            continue;
        }
        let run = |[a, b, c]: [u32; 3]| {
            let along = (place(b) - place(a)).normalize_or_zero();
            let across = place(c) - place(a);
            (across - along * across.dot(along)).length()
        };
        let near = |x: f64, wanted: f64| (x - wanted).abs() < 0.05 * wanted;
        if n.dot(m) > CREST_TURN {
            // The cap tiles over the ridges and hips have crests of their own, wider ones.
            let (a, b, top) = (place(one[0]), place(one[1]), (n + m).normalize());
            let barrel = BARREL_HEIGHTS.into_iter().find(|&height| {
                let side = BARREL_HALF.hypot(height);
                near(run(one), side) && near(run(two), side)
            });
            if let Some(height) = barrel
                && (a.y - b.y).abs() > 0.1
            {
                let (low, high) = if a.y < b.y { (a, b) } else { (b, a) };
                tiles.barrels.push(Barrel {
                    low,
                    high,
                    top,
                    height,
                });
            }
            for facet in [n, m] {
                crests.insert(turn(facet), (n + m).normalize());
            }
            for i in [one[0], one[1], two[0], two[1]] {
                normals[i as usize] = Some((n + m).normalize());
                light[i as usize] = Some(BARREL_LIGHT.0);
                crest[i as usize] = true;
            }
            continue;
        }
        let is_lip = |t| LIP_HEIGHTS.iter().any(|&height| near(run(t), height));
        let (lip, top) = if is_lip(one) && near(run(two), LIP_RUN) {
            (one, two)
        } else if is_lip(two) && near(run(one), LIP_RUN) {
            (two, one)
        } else {
            continue;
        };
        let (front, tilted) = (facing(lip[0]), facing(top[0]));
        let slope = (tilted - front * tilted.dot(front)).normalize();
        tiles.lips.push(Lip {
            ends: [place(lip[0]), place(lip[1])],
            top: slope,
            height: run(lip),
        });
        for i in [top[0], top[1]] {
            normals[i as usize] = Some(slope);
            light[i as usize] = Some(BARREL_LIGHT.0);
            wedge[i as usize] = true;
        }
        // The lip leans back as a tile's rounded edge does, so no row of them glints in the
        // sun or goes black out of it.
        for i in [lip[0], lip[1]] {
            normals[i as usize] = Some((front + slope * LIP_LEAN).normalize());
            light[i as usize] = Some(LIP_LIGHT.0);
            edge[i as usize] = true;
        }
    }
    for t in triangles {
        let leads = |i: u32| crest[i as usize] || wedge[i as usize] || edge[i as usize];
        let lead = t.iter().copied().find(|&i| leads(i));
        let Some(lead) = lead else { continue };
        let top = normals[lead as usize].expect("a crest has a normal");
        for &i in t {
            let at = i as usize;
            if normals[at].is_some() {
                continue;
            }
            let flat = facing(i);
            let (normal, foot) = if edge[lead as usize] {
                (top, LIP_LIGHT.1)
            } else if wedge[lead as usize] {
                (top, BARREL_LIGHT.1)
            } else {
                let leaning = flat.lerp(top, BARREL_FOOT).normalize();
                (leaning, BARREL_LIGHT.1)
            };
            normals[at] = Some(normal);
            light[at] = Some(foot);
        }
    }
    // The joint between two of the house's pieces can part a barrel along its crest: each
    // half is shaded as if the other were there.
    for t in triangles {
        let facet = facing(t[0]);
        let Some(&top) = crests.get(&turn(facet)) else {
            continue;
        };
        if t.iter().any(|&i| normals[i as usize].is_some()) {
            continue;
        }
        let height = t.map(|i| place(i).dot(top));
        let crown = height.iter().copied().fold(f64::MIN, f64::max);
        for (&i, height) in t.iter().zip(height) {
            let at_crest = crown - height < 0.01;
            normals[i as usize] = Some(if at_crest {
                top
            } else {
                facet.lerp(top, BARREL_FOOT).normalize()
            });
            let (crest, foot) = BARREL_LIGHT;
            light[i as usize] = Some(if at_crest { crest } else { foot });
        }
    }
    // A row cut by a hip or a valley has more corners along its foot, in triangles that
    // reach no crest: they are like the foot's corners beside them.
    for t in triangles {
        let done = |&i: &u32| normals[i as usize].is_some();
        let Some(beside) = t.iter().copied().rfind(done) else {
            continue;
        };
        for &i in t {
            if normals[i as usize].is_none() {
                normals[i as usize] = normals[beside as usize];
                light[i as usize] = light[beside as usize];
            }
        }
    }
    mesh.colors = light
        .iter()
        .map(|light| [light.unwrap_or(1.0); 3])
        .collect();
    for (normal, rounded) in mesh.normals.iter_mut().zip(normals) {
        if let Some(rounded) = rounded {
            *normal = narrow(rounded);
        }
    }
    tiles
}

/// Splits the long triangles of a roof's rows at their longest sides' middles until none
/// is longer than [`TILE_RUN`]: neighbours split a side they share at the same point.
fn split_rows(mesh: &mut Mesh) {
    let Some(indices) = mesh.indices.take() else {
        return;
    };
    let mut pending: Vec<[u32; 3]> = indices.as_chunks::<3>().0.to_vec();
    let mut middles: HashMap<(u32, u32), u32> = HashMap::new();
    let mut split = Vec::with_capacity(indices.len() * 4);
    while let Some(triangle) = pending.pop() {
        let side = |k: usize| {
            let [a, b] = [triangle[k], triangle[(k + 1) % 3]].map(|i| mesh.positions[i as usize]);
            (0..3).map(|i| (a[i] - b[i]).powi(2)).sum::<f32>().sqrt()
        };
        let sides = [side(0), side(1), side(2)];
        let longest = (0..3)
            .max_by(|&a, &b| sides[a].total_cmp(&sides[b]))
            .expect("three sides");
        let shortest = sides.iter().copied().fold(f32::INFINITY, f32::min);
        if sides[longest] <= TILE_RUN || shortest > TILE_ROW {
            split.extend(triangle);
            continue;
        }
        let [a, b, c] = [0, 1, 2].map(|k| triangle[(longest + k) % 3]);
        let middle = *middles.entry((a.min(b), a.max(b))).or_insert_with(|| {
            let [i, j] = [a as usize, b as usize];
            let halfway = |x: f32, y: f32| (x + y) / 2.0;
            let position =
                std::array::from_fn(|k| halfway(mesh.positions[i][k], mesh.positions[j][k]));
            let normal = std::array::from_fn(|k| halfway(mesh.normals[i][k], mesh.normals[j][k]));
            let uv = std::array::from_fn(|k| halfway(mesh.uvs[i][k], mesh.uvs[j][k]));
            mesh.positions.push(position);
            let color = std::array::from_fn(|k| halfway(mesh.colors[i][k], mesh.colors[j][k]));
            mesh.normals.push(normal);
            mesh.uvs.push(uv);
            mesh.colors.push(color);
            mesh.positions.len() as u32 - 1
        });
        pending.extend([[a, middle, c], [middle, b, c]]);
    }
    mesh.indices = Some(split);
}

/// Tones a roof's tiles through vertex colours: whole slopes fading from a bleached ridge to
/// a dirty eave, each as old as it looks, worn in a patch or two and dark along the valleys
/// ([`Weather`]), each tile only a little lighter or darker than its neighbours; and lays single tiles of other tones over
/// them ([`lay_tiles`]). The roof's paint multiplies it all (`house_model`), in the draw it
/// was in already. `panels` are its solar panels' triangles.
fn tile_tones(mesh: &mut Mesh, tiles: &Tiles, panels: &[[DVec3; 3]], weather: &Weather) {
    mesh.colors = (mesh.positions.iter().zip(&mesh.normals))
        .zip(&mesh.colors)
        .map(|((&p, &normal), shade)| {
            // One tone to a tile, whichever of its corners this is.
            let tile = p.map(|c| (c * 4.0).round());
            let chance = |salt: f32| {
                let seed = tile[0] * 12.9898 + tile[1] * 37.719 + tile[2] * 78.233 + salt;
                (seed.sin() * 43_758.547).fract().abs()
            };
            let light = 1.0 + TILE_STRAY * (2.0 * chance(1.0) - 1.0);
            let warm = 0.05 * (chance(3.0) - 0.5);
            let tone = [light * (1.0 + warm), light, light * (1.0 - warm)];
            let tint = weather.tint(widen(p), widen(normal));
            std::array::from_fn(|i| tone[i] * tint[i] * shade[i])
        })
        .collect();
    lay_tiles(mesh, tiles, panels, weather);
}

/// Lays single tiles over a roof's barrels, each a course long and one barrel wide, a hair
/// proud of the model's, on its barrels alone (on flat tile each looked like a brick left
/// lying there): some sooty and some paler than the rest, all where the slope is
/// wettest.
/// None lies under a solar panel or stands above the roof's own top, so a roof keeps its
/// box. `weather` is what the roof has been through.
fn lay_tiles(mesh: &mut Mesh, tiles: &Tiles, panels: &[[DVec3; 3]], weather: &Weather) {
    let ceiling = mesh
        .positions
        .iter()
        .fold(f64::NEG_INFINITY, |high, p| high.max(f64::from(p[1])));
    let mut lay_tile = |top: DVec3, rows: [[DVec3; 2]; 2], tints: [[f32; 3]; 2]| {
        if rows.iter().flatten().all(|p| p.y <= ceiling) {
            lay_tile(mesh, top, rows, tints);
        }
    };
    for (n, barrel) in tiles.barrels.iter().enumerate() {
        let Some((first, course, lip)) = tiles.courses(barrel) else {
            continue;
        };
        let up = (barrel.high - barrel.low).normalize();
        let length = barrel.low.distance(barrel.high);
        let across = up.cross(barrel.top);
        let deck = barrel.low - barrel.top * barrel.height;
        let at = |v: f64, side: f64, height: f64| {
            deck + up * v + across * (side * BARREL_HALF) + barrel.top * (height + LAID_PROUD)
        };
        let row = |v: f64, height: f64| [-1.0, 1.0].map(|side| at(v, side, height));
        let Some(slope) = weather.slope(barrel.low + up * (length / 2.0), barrel.top) else {
            continue;
        };
        for k in 0..((length - first) / course) as usize {
            let foot = first + k as f64 * course;
            let chance = |salt: f64| {
                let seed = n as f64 * 12.9898 + k as f64 * 78.233 + salt * 37.719;
                (seed.sin() * 43_758.545).fract().abs()
            };
            let middle = barrel.low + up * (foot + course / 2.0);
            if chance(0.0) >= LAID_SHARE * weather.broken(slope, middle)
                || panels
                    .iter()
                    .any(|panel| lies_under(middle, barrel.top, panel))
            {
                continue;
            }
            let (dark, pale) = LAID_TINTS[(chance(1.0) * 3.0) as usize % 3];
            let tint = dark + (pale - dark) * chance(2.0);
            let warm = LAID_WARM * (2.0 * chance(3.0) - 1.0);
            let own = weather.tint(at(foot + course / 2.0, 0.0, 0.0), barrel.top);
            let tint = [tint * (1.0 + warm), tint, tint * (1.0 - warm)];
            let tint: [f32; 3] = std::array::from_fn(|c| tint[c] as f32 * own[c]);
            // A tile starts at its lip's height and comes down to the barrel's crest under
            // the next, as the course's own wedge does.
            let head = foot + course;
            let rows = [row(foot, lip), row(head, barrel.height)];
            lay_tile(barrel.top, rows, [tint; 2]);
        }
    }
}

/// One flat tile facing `top` between its lower and its upper edge, each from left to right
/// and with its own tint, lit across as the barrel it lies on.
fn lay_tile(mesh: &mut Mesh, top: DVec3, rows: [[DVec3; 2]; 2], tints: [[f32; 3]; 2]) {
    let first = mesh.positions.len() as u32;
    let across = (rows[0][1] - rows[0][0]).normalize();
    for (row, tint) in rows.into_iter().zip(tints) {
        for (p, side) in row.into_iter().zip([-1.0, 1.0]) {
            let normal = (top + across * (side * LAID_ROUND)).normalize();
            mesh.positions.push(narrow(p));
            mesh.normals.push(narrow(normal));
            mesh.uvs.push([0.0; 2]);
            mesh.colors.push(tint);
        }
    }
    if let Some(indices) = &mut mesh.indices {
        indices.extend([0, 1, 3, 0, 3, 2].map(|k| first + k));
    }
}

/// Development dump: the coded home's pieces as an OBJ (one group per
/// `<HousePart>__<Surface>`, in the build frame), for an underlay in Blender, with its
/// triangle count per part.
pub fn coded_pieces_obj(design: &HouseDesign, x: f64, z: f64) -> (String, Vec<(String, usize)>) {
    use std::fmt::Write;
    let pieces = cottage_pieces(design, x, z, true);
    let mut obj = String::new();
    let mut counts = Vec::new();
    let mut base = 1;
    let mut emit = |obj: &mut String, name: String, mesh: &Mesh| {
        let _ = writeln!(obj, "o {name}");
        for p in &mesh.positions {
            let _ = writeln!(obj, "v {} {} {}", p[0], p[1], p[2]);
        }
        let triangles: Vec<u32> = match &mesh.indices {
            Some(indices) => indices.clone(),
            None => (0..mesh.positions.len() as u32).collect(),
        };
        for t in triangles.as_chunks::<3>().0 {
            let _ = writeln!(obj, "f {} {} {}", t[0] + base, t[1] + base, t[2] + base);
        }
        base += mesh.positions.len() as u32;
        triangles.len() / 3
    };
    for piece in &pieces.parts {
        let mut count = 0;
        for (surface, mesh) in &piece.meshes {
            count += emit(&mut obj, format!("{:?}__{surface:?}", piece.part), mesh);
        }
        if let Some(shingles) = &piece.shingles {
            count += emit(&mut obj, format!("{:?}__Shingles", piece.part), shingles);
        }
        counts.push((format!("{:?}", piece.part), count));
    }
    (obj, counts)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sim::house_layout::{
        GARAGE_HOUSE_PITCH, GarageSide, HouseModel, HousePlan, OpeningKind, REFERENCE_HOUSE,
        SENDA_STYLES,
    };
    use crate::models::house_parts_model::keep_panes_whole;
    use crate::sim::house_structure::{PartCell, PartKind, house_structure, part_outline};
    use crate::sim::senda_layout::senda_houses;

    /// The shipped file's bytes.
    fn shipped_pack() -> Vec<u8> {
        let path = format!("{}/../../public/{MODELS_PATH}", env!("CARGO_MANIFEST_DIR"));
        std::fs::read(&path).expect("the models are shipped")
    }

    /// The shipped models, by name.
    fn shipped(name: &str) -> ImportedHouse {
        parse_pack(&shipped_pack())
            .expect("the models parse")
            .into_iter()
            .find(|(model, _)| model == name)
            .expect("the model is shipped")
            .1
    }

    /// A model's objects as Blender exported it (`assets/models/houses/<name>.glb`, which
    /// `scripts/pack-houses.ts` packs): each mesh node's name and first primitive, UVs in
    /// metres.
    fn source(name: &str) -> Vec<(String, Mesh)> {
        let path = format!(
            "{}/../../assets/models/houses/{name}.glb",
            env!("CARGO_MANIFEST_DIR")
        );
        let bytes = std::fs::read(&path).expect("the model's source");
        let u32_at = |at: usize| u32::from_le_bytes(bytes[at..at + 4].try_into().expect("4 bytes"));
        assert_eq!(&bytes[0..4], b"glTF");
        let json_length = u32_at(12) as usize;
        let json: serde_json::Value =
            serde_json::from_slice(&bytes[20..20 + json_length]).expect("glTF JSON");
        let bin = &bytes[20 + json_length + 8..];
        let accessor = |index: &serde_json::Value| -> (&[u8], usize, u64) {
            let accessor = &json["accessors"][index.as_u64().expect("accessor") as usize];
            let view =
                &json["bufferViews"][accessor["bufferView"].as_u64().expect("view") as usize];
            assert!(view["byteStride"].is_null(), "an interleaved view");
            let offset = view["byteOffset"].as_u64().unwrap_or(0) as usize
                + accessor["byteOffset"].as_u64().unwrap_or(0) as usize;
            let count = accessor["count"].as_u64().expect("count") as usize;
            (
                &bin[offset..],
                count,
                accessor["componentType"].as_u64().expect("type"),
            )
        };
        let floats = |index: &serde_json::Value, n: usize| -> Vec<f32> {
            let (data, count, component) = accessor(index);
            assert_eq!(component, 5126, "float components");
            data[..count * n * 4]
                .as_chunks::<4>()
                .0
                .iter()
                .map(|b| f32::from_le_bytes(*b))
                .collect()
        };
        let mut objects = Vec::new();
        for node in json["nodes"].as_array().expect("nodes") {
            let Some(mesh) = node["mesh"].as_u64() else {
                continue;
            };
            assert!(
                node["translation"].is_null()
                    && node["rotation"].is_null()
                    && node["scale"].is_null()
            );
            let primitive = &json["meshes"][mesh as usize]["primitives"][0];
            let attributes = &primitive["attributes"];
            let (data, count, component) = accessor(&primitive["indices"]);
            assert_eq!(component, 5123, "16-bit indices");
            let indices = data[..count * 2]
                .as_chunks::<2>()
                .0
                .iter()
                .map(|b| u32::from(u16::from_le_bytes(*b)))
                .collect();
            let mesh = Mesh {
                positions: floats(&attributes["POSITION"], 3)
                    .as_chunks::<3>()
                    .0
                    .to_vec(),
                normals: floats(&attributes["NORMAL"], 3).as_chunks::<3>().0.to_vec(),
                uvs: floats(&attributes["TEXCOORD_0"], 2)
                    .as_chunks::<2>()
                    .0
                    .to_vec(),
                indices: Some(indices),
                ..Mesh::default()
            };
            objects.push((node["name"].as_str().expect("a name").to_string(), mesh));
        }
        objects
    }

    /// How far the shipped file's geometry may sit from Blender's: positions (m), normals
    /// (degrees) and UVs (m, before the finish's scale).
    const PACKED_POSITION: f32 = 0.0002;
    const PACKED_NORMAL: f32 = 1.0;
    const PACKED_UV: f32 = 1.0 / 512.0;

    #[test]
    fn the_shipped_pack_holds_every_model_as_blender_exported_it() {
        let pack = super::super::house_pack::unpack(&shipped_pack()).expect("the pack reads");
        let names: Vec<&str> = pack.iter().map(|(name, _)| name.as_str()).collect();
        let mut expected: Vec<&str> = HOUSE_MODELS.iter().map(|model| model.name).collect();
        expected.sort_unstable();
        assert_eq!(
            names, expected,
            "the pack's models (rebuild it: bun run house:pack)"
        );
        for (name, objects) in &pack {
            let source = source(name);
            assert_eq!(
                objects.iter().map(|(object, _)| object).collect::<Vec<_>>(),
                source.iter().map(|(object, _)| object).collect::<Vec<_>>(),
                "{name}: objects (rebuild the pack: bun run house:pack)"
            );
            for ((object, packed), (_, blender)) in objects.iter().zip(&source) {
                let stale = format!("{name} {object} (rebuild the pack: bun run house:pack)");
                assert_eq!(packed.indices, blender.indices, "{stale}: indices");
                assert_eq!(packed.positions.len(), blender.positions.len(), "{stale}");
                for vertex in 0..blender.positions.len() {
                    let (p, q) = (
                        widen(packed.positions[vertex]),
                        widen(blender.positions[vertex]),
                    );
                    assert!(
                        (p - q).abs().max_element() <= f64::from(PACKED_POSITION),
                        "{stale}: vertex {vertex} at {p} against {q}"
                    );
                    let (n, m) = (
                        widen(packed.normals[vertex]),
                        widen(blender.normals[vertex]),
                    );
                    assert!(
                        n.angle_between(m).to_degrees() <= f64::from(PACKED_NORMAL),
                        "{stale}: vertex {vertex} normal {n} against {m}"
                    );
                    let (uv, blender_uv) = (packed.uvs[vertex], blender.uvs[vertex]);
                    assert!(
                        (0..2).all(|k| (uv[k] - blender_uv[k]).abs() <= PACKED_UV),
                        "{stale}: vertex {vertex} UV {uv:?} against {blender_uv:?}"
                    );
                }
            }
        }
    }

    /// Everything `surface` names in `objects`' walls, by part: its triangles and the way
    /// each faces.
    fn wall_faces(
        objects: &[(HousePart, Surface, Arc<Mesh>)],
        part: HousePart,
        surface: Surface,
    ) -> Vec<([DVec3; 3], DVec3)> {
        (objects.iter())
            .filter(|(p, s, _)| *p == part && *s == surface)
            .flat_map(|(_, _, mesh)| {
                (mesh.indices.as_ref().expect("indexed").as_chunks::<3>().0)
                    .iter()
                    .map(|t| {
                        let points = t.map(|i| widen(mesh.positions[i as usize]));
                        (points, widen(mesh.normals[t[0] as usize]))
                    })
            })
            .collect()
    }

    /// How far before a door or a pane (m) a wall's face still hides it.
    const HIDES: f64 = 0.5;

    #[test]
    fn doors_and_panes_keep_their_paint_under_the_walls_wear() {
        for (name, objects) in super::super::house_pack::unpack(&shipped_pack()).expect("a pack") {
            let bare: Vec<(HousePart, Surface, Arc<Mesh>)> = (objects.iter())
                .filter_map(|(object, mesh)| {
                    let (part, surface) = object.split('.').next()?.split_once("__")?;
                    Some((part_named(part)?, surface_named(surface)?, Arc::new(mesh.clone())))
                })
                .collect();
            let worn = shipped(&name);
            let mut doors = 0;
            // A drip's light is warm, the rest of the wall's grey.
            let drips = (worn.meshes.iter())
                .flat_map(|(_, _, mesh)| &mesh.colors)
                .filter(|c| c[0] != c[2])
                .count();
            for part in HousePart::ALL {
                let walls = [&bare, &worn.meshes].map(|m| wall_faces(m, part, Surface::Siding));
                for surface in [Surface::GarageDoor, Surface::Glass, Surface::Trim] {
                    for (points, out) in wall_faces(&bare, part, surface) {
                        if out.y.abs() > 0.01 {
                            continue;
                        }
                        doors += usize::from(surface == Surface::GarageDoor);
                        let along = DVec3::Y.cross(out).normalize();
                        let middle = (points[0] + points[1] + points[2]) / 3.0;
                        for q in [middle].into_iter().chain(points.map(|p| p.lerp(middle, 0.2))) {
                            let [before, after] = [&walls[0], &walls[1]].map(|wall| {
                                let over: Vec<[DVec2; 3]> = (wall.iter())
                                    .filter(|(face, normal)| {
                                        normal.dot(out) > 0.99
                                            && (0.0..HIDES).contains(&(face[0] - q).dot(out))
                                    })
                                    .map(|(face, _)| face.map(|p| DVec2::new(p.dot(along), p.y)))
                                    .collect();
                                covered(&over, DVec2::new(q.dot(along), q.y))
                            });
                            assert!(
                                before || !after,
                                "{name}: the wall's wear hides the {part:?}'s {surface:?} at {q}"
                            );
                        }
                    }
                }
            }
            assert!(doors > 0, "{name}: no garage door");
            assert!(drips > 0, "{name}: no drips on its walls");
        }
    }

    #[test]
    fn a_damaged_pack_is_refused() {
        let pack = shipped_pack();
        for length in [0, 3, 5, pack.len() / 2, pack.len() - 1] {
            assert!(parse_pack(&pack[..length]).is_err(), "cut at {length}");
        }
        let mut longer = pack.clone();
        longer.push(0);
        assert!(parse_pack(&longer).is_err(), "a byte after it");
    }
    /// What a house may cost phones: model triangles and finishes (each a draw).
    const TRIANGLE_BUDGET: usize = 6000;
    const FINISH_BUDGET: usize = 16;
    /// How far (m) past its walls a model may reach: its flanks (eaves, a porch beside the
    /// house), its back (eaves), its front (a wing or porch before the house, as the coded
    /// houses' reach) and over its ridge.
    const REACH: (f64, f64, f64, f64) = (1.1, 0.6, 2.1, 0.45);
    /// The model's wall faces lie this close to the wall's plane.
    const ON_PLANE: f64 = 0.01;

    /// Every lot a model draws, and the same lots mirrored and narrowed, as the street's
    /// other lots would ask of it.
    fn lots(model: &HouseModel) -> Vec<HouseDesign> {
        let mut designs: Vec<HouseDesign> = senda_houses()
            .into_iter()
            .map(|house| house.design())
            .filter(|design| house_model(design).is_some_and(|(found, _)| found.name == model.name))
            .collect();
        for &style in model.styles {
            for garage in [GarageSide::Left, GarageSide::Right] {
                for (w, d, plate) in [(5.8, 7.4, 3.15), (6.2, 7.7, 3.25), (6.2, 8.0, 3.2)] {
                    let plan = HousePlan {
                        style,
                        street: 0,
                        angle: 0,
                        garage,
                    };
                    let h = plate + GARAGE_HOUSE_PITCH * w / 2.0;
                    designs.push(HouseDesign::planned(0.0, 0.0, w, d, h, plan));
                }
            }
        }
        designs
    }

    #[test]
    fn the_shipped_models_parse_within_their_budgets_and_lots() {
        for model in HOUSE_MODELS {
            let house = shipped(model.name);
            let triangles: usize = house.summary().iter().map(|(.., n)| n).sum();
            assert!(
                triangles <= TRIANGLE_BUDGET,
                "{}: {triangles} triangles",
                model.name
            );
            let finishes: std::collections::HashSet<_> =
                house.meshes.iter().map(|(_, s, _)| *s).collect();
            assert!(
                finishes.len() <= FINISH_BUDGET,
                "{}: {finishes:?}",
                model.name
            );
            let authored = model.authored();
            let (hx, hz) = (authored.w / 2.0, authored.d / 2.0);
            for (part, surface, mesh) in &house.meshes {
                assert_eq!(
                    mesh.positions.len(),
                    mesh.normals.len(),
                    "{part:?} {surface:?}"
                );
                for p in mesh.positions.iter().map(|p| widen(*p)) {
                    // Along the front's axis out from it, back from the back, and across.
                    let (out, half_out, across, half_across) = if authored.door_wall == 2 {
                        (p.x, hx, p.z, hz)
                    } else {
                        (p.z, hz, p.x, hx)
                    };
                    assert!(
                        across.abs() <= half_across + REACH.0
                            && out >= -half_out - REACH.1
                            && out <= half_out + REACH.2
                            && (-0.01..=authored.ridge + REACH.3).contains(&p.y),
                        "{}: {part:?} {surface:?} reaches {p}",
                        model.name
                    );
                }
            }
        }
    }

    #[test]
    fn the_home_keeps_its_models_plan() {
        let home = senda_houses()
            .into_iter()
            .find(|house| {
                SENDA_STYLES[usize::from(house.plan.style)]
                    == SENDA_STYLES[usize::from(REFERENCE_HOUSE)]
            })
            .expect("the reference house")
            .design();
        // Drawn as modelled but for its small plan's depth: unmirrored, its front as drawn
        // and its heights within a lot's plate of it (a layout change to the reference
        // house's lot fails here rather than stretching the reference house across its front).
        let (model, fit) = house_model(&home).expect("the reference house has a model");
        let across = if home.door_wall == 0 {
            fit.scale_x
        } else {
            fit.scale_z
        };
        assert!(
            !fit.mirror
                && (across - 1.0).abs() < 1e-9
                && (fit.from.0 - fit.to.0).abs() < 0.1
                && (fit.from.1 - fit.to.1).abs() < 0.1,
            "{fit:?}"
        );
        // Its front as drawn, the openings of its other walls where the fit puts them.
        let near = |a: f64, b: f64| (a - b).abs() < 1e-6;
        for index in 0..4 {
            let plan = home.wall_plan(index);
            let authored = model.authored().walls_for_test(fit.source_wall(index));
            let scale = if index == home.door_wall {
                1.0
            } else if index < 2 {
                fit.scale_x
            } else {
                fit.scale_z
            };
            assert!(
                plan.ground.len() == authored.ground.len()
                    && plan
                        .ground
                        .iter()
                        .zip(&authored.ground)
                        .all(|(a, b)| near(a.0, b.0 * scale) && a.1 == b.1)
                    && plan.upper.len() == authored.upper.len()
                    && plan
                        .upper
                        .iter()
                        .zip(&authored.upper)
                        .all(|(a, b)| near(*a, *b * scale)),
                "wall {index}: {plan:?} against the model's {authored:?}"
            );
        }
    }

    #[test]
    fn every_lot_frames_its_models_windows() {
        for model in HOUSE_MODELS {
            for design in lots(model) {
                let structure = house_structure(&design);
                for index in 0..4 {
                    let plan = design.wall_plan(index);
                    let (center, _, along, half) = wall_frames(design.w, design.d)[index];
                    let windows = |upper: bool| {
                        structure
                            .parts
                            .iter()
                            .filter(|part| {
                                let role = part.house();
                                role.kind == PartKind::Window
                                    && role.wall == Some(index)
                                    && role.upper_storey == upper
                            })
                            .map(|part| ((part.min + part.max) / 2.0 - center).dot(along))
                            .collect::<Vec<_>>()
                    };
                    let (lower, upper) = (windows(false), windows(true));
                    for &(u, kind) in &plan.ground {
                        assert!(
                            u.abs() < half,
                            "{} wall {index}: opening at {u} past the wall",
                            model.name
                        );
                        if kind == OpeningKind::Window {
                            assert!(
                                lower.iter().any(|w| (w - u).abs() < 0.3),
                                "{} {design:?} wall {index}: no window at {u} in {lower:?}",
                                model.name
                            );
                        }
                    }
                    for &u in &plan.upper {
                        assert!(
                            upper.iter().any(|w| (w - u).abs() < 0.6),
                            "{} wall {index}: no upper window at {u} in {upper:?}",
                            model.name
                        );
                    }
                }
            }
        }
    }

    #[test]
    fn every_planned_opening_is_open_in_the_fitted_model() {
        for model in HOUSE_MODELS {
            let source = shipped(model.name);
            for design in lots(model) {
                let (_, fit) = house_model(&design).expect("a model");
                let house = source.fitted(&fit);
                let roof = design.roof();
                let (sill, height) = roof.ground_window();
                let (upper_sill, upper_height) = roof.upper_window();
                for index in 0..4 {
                    let plan = design.wall_plan(index);
                    let (center, out, along, _) = wall_frames(design.w, design.d)[index];
                    let part = HousePart::wall(index);
                    let mut faces: Vec<[DVec2; 3]> = Vec::new();
                    for (_, _, mesh) in house
                        .meshes
                        .iter()
                        .filter(|(p, s, _)| *p == part && *s == Surface::Siding)
                    {
                        for t in mesh.indices.as_ref().expect("indexed").as_chunks::<3>().0 {
                            let points = t.map(|i| widen(mesh.positions[i as usize]));
                            if points
                                .iter()
                                .all(|p| (*p - center).dot(out).abs() < ON_PLANE)
                            {
                                faces.push(
                                    points.map(|p: DVec3| DVec2::new((p - center).dot(along), p.y)),
                                );
                            }
                        }
                    }
                    assert!(
                        !faces.is_empty(),
                        "{} wall {index} has no stucco face",
                        model.name
                    );
                    let covered = |q: DVec2| {
                        faces.iter().any(|[a, b, c]| {
                            let side = |p: DVec2, r: DVec2, s: DVec2| (r - p).perp_dot(s - p);
                            let (d0, d1, d2) = (side(*a, *b, q), side(*b, *c, q), side(*c, *a, q));
                            (d0 >= 0.0 && d1 >= 0.0 && d2 >= 0.0)
                                || (d0 <= 0.0 && d1 <= 0.0 && d2 <= 0.0)
                        })
                    };
                    for &(u, kind) in &plan.ground {
                        let y = match kind {
                            OpeningKind::Window => sill + height / 2.0,
                            OpeningKind::Door | OpeningKind::Garage => roof.plinth + 0.8,
                        };
                        assert!(
                            !covered(DVec2::new(u, y)),
                            "{} {:?} {} wall {index}: stucco over the {kind:?} at {u}",
                            model.name,
                            design.garage,
                            design.w
                        );
                    }
                    for &u in &plan.upper {
                        let y = upper_sill + upper_height / 2.0;
                        assert!(
                            !covered(DVec2::new(u, y)),
                            "{} {:?} {} wall {index}: stucco over the upper window at {u}",
                            model.name,
                            design.garage,
                            design.w
                        );
                    }
                }
            }
        }
    }

    /// The structure's columns are not the model's windows: an upper window wider than its
    /// column or off its middle lies over two parts' cells, and stood cut in half beside
    /// the hole when one of them fell.
    #[test]
    fn a_window_stands_or_falls_whole() {
        let mut moved = 0;
        for model in HOUSE_MODELS {
            let source = shipped(model.name);
            for design in lots(model) {
                let (_, fit) = house_model(&design).expect("a model");
                let house = source.fitted(&fit);
                let layout = house_structure(&design);
                for wall in 0..4 {
                    let panes = house.panes(&design, wall);
                    let built: Vec<(usize, PartCell)> = layout
                        .parts
                        .iter()
                        .enumerate()
                        .flat_map(|(index, part)| part.house().cells.iter().map(move |cell| (index, *cell)))
                        .filter(|(_, cell)| cell.part == HousePart::wall(wall))
                        .collect();
                    let mut cells = built.clone();
                    let top = part_outline(&design, HousePart::wall(wall)).iter().fold(0.0, |top: f64, q| top.max(q.y));
                    keep_panes_whole(&mut cells, &panes, top);
                    moved += usize::from(cells != built);
                    for pane in &panes {
                        let mut holders: Vec<(usize, DVec2)> = cells
                            .iter()
                            .map(|(index, cell)| {
                                let low = cell.min.max(DVec2::new(pane[0], pane[1]));
                                let high = cell.max.min(DVec2::new(pane[2], pane[3]));
                                (*index, high - low)
                            })
                            .filter(|(_, shared)| shared.x > 0.03 && shared.y > 0.1)
                            .collect();
                        holders.dedup_by_key(|(index, _)| *index);
                        assert!(
                            !holders.is_empty() || pane[2] - pane[0] <= 0.03 || pane[3] - pane[1] <= 0.1,
                            "{} {:?} {}x{} wall {wall}: no part holds the pane {pane:.2?}",
                            model.name, design.garage, design.w, design.d
                        );
                        let first = holders.first().map(|(index, _)| *index);
                        assert!(
                            holders.iter().all(|(index, _)| Some(*index) == first),
                            "{} {:?} {}x{} wall {wall}: parts {holders:?} share the pane {pane:.2?}",
                            model.name, design.garage, design.w, design.d
                        );
                    }
                    // The strips change hands: nothing is left out or drawn twice.
                    let clip = |cell: &PartCell| {
                        let size = cell.max.min(DVec2::splat(9.0)) - cell.min.max(DVec2::splat(-9.0));
                        size.x.max(0.0) * size.y.max(0.0)
                    };
                    let area = |cells: &[(usize, PartCell)]| cells.iter().map(|(_, cell)| clip(cell)).sum::<f64>();
                    assert!((area(&cells) - area(&built)).abs() < 1e-6, "{} wall {wall}", model.name);
                }
            }
        }
        assert!(moved > 0, "no lot's window lies over two parts");
    }

    /// How far (m) past its box an entry's model may reach: its steps, piers and planter
    /// before it, its eaves and the reference house's passage behind the house's front.
    const ENTRY_REACH: f64 = 1.0;

    #[test]
    fn every_model_draws_its_entry_apart_inside_its_box() {
        for model in HOUSE_MODELS {
            let house = shipped(model.name);
            let entry = model.authored().entry.expect("an entry box in the plan");
            assert!(!house.entry.is_empty(), "{}: no Entry__ nodes", model.name);
            let inside = |p: DVec3, grow: f64, top: f64| {
                (p.x - entry.x).abs() < entry.w / 2.0 + grow
                    && (p.z - entry.z).abs() < entry.d / 2.0 + grow
                    && p.y < top
            };
            for (surface, mesh) in &house.entry {
                for p in mesh.positions.iter().map(|p| widen(*p)) {
                    assert!(
                        p.y >= -0.01 && inside(p, ENTRY_REACH, entry.h + 0.01),
                        "{}: Entry {surface:?} reaches {p}",
                        model.name
                    );
                }
            }
            // The house keeps nothing in the entry's box: it stands whole once it is gone.
            for (part, surface, mesh) in &house.meshes {
                for p in mesh.positions.iter().map(|p| widen(*p)) {
                    assert!(
                        !inside(p, -0.05, entry.h - 0.05),
                        "{}: {part:?} {surface:?} at {p} inside the entry's box",
                        model.name
                    );
                }
            }
        }
    }

    #[test]
    fn an_entry_cover_fits_its_entry_as_its_house_fits_the_house() {
        use crate::sim::senda_entries::design_entry;
        let mut plans: Vec<(HousePlan, f64, f64, f64)> = senda_houses()
            .into_iter()
            .map(|house| (house.plan, house.w, house.d, house.h))
            .collect();
        for model in HOUSE_MODELS {
            for garage in [GarageSide::Left, GarageSide::Right] {
                for (w, d, plate) in [(5.8, 7.4, 3.15), (6.2, 7.7, 3.25), (6.2, 8.0, 3.2)] {
                    let plan = HousePlan {
                        style: model.styles[0],
                        street: 1,
                        angle: 0,
                        garage,
                    };
                    plans.push((plan, w, d, plate + GARAGE_HOUSE_PITCH * w / 2.0));
                }
            }
        }
        for (plan, w, d, h) in plans {
            let design = HouseDesign::planned(0.0, 0.0, w, d, h, plan);
            let (model, house) = house_model(&design).expect("a model");
            let place = design_entry(&design).expect("an entry");
            let entry = entry_fit(plan, (place.w, place.d, place.h)).expect("an entry fit");
            let near = |a: f64, b: f64| (a - b).abs() < 2e-3 * b.abs().max(1.0);
            assert!(
                entry.model.name == model.name
                    && entry.fit.mirror == house.mirror
                    && entry.fit.mirror_z == house.mirror_z
                    && near(entry.fit.scale_x, house.scale_x)
                    && near(entry.fit.scale_z, house.scale_z)
                    && near(entry.fit.to.0, house.to.0),
                "{}: {:?} against the house's {house:?}",
                model.name,
                entry.fit
            );
            // The cover's middle is where the house's fit puts the entry's, and its frame
            // turns into the world as the house's build frame does.
            let at = design.to_world(house.point(DVec3::new(
                model.authored().entry.expect("a box").x,
                0.0,
                model.authored().entry.expect("a box").z,
            )));
            let cover = turned(
                turned(entry.centre, entry.turn),
                crate::sim::arena::cover_turn(CoverKind::Concrete, Some(plan)),
            );
            assert!(
                at.distance(DVec3::new(place.at.x, 0.0, place.at.y)) < 1e-3
                    && at.distance(cover) < 2e-3,
                "{}: entry at {at}, cover at {}, turned {cover}",
                model.name,
                place.at
            );
        }
    }
}
