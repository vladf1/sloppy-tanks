//! An office and entry before a Senda home ([`super::senda_entries`]) as a structure: the
//! room's street wall (a pier either side of its window, the sill under it and the header
//! over it) and its two side walls, the porch's posts and beams or stucco arches, its
//! floor, and the roof over them in sheets: the entry's builder for the structure engine
//! ([`super::structure`]).
//!
//! The roof leans on the house: its upper edge sits on a ledger bolted to the house's
//! front wall. A sheet whose street wall is shot out swings down off the ledger; when the
//! house's wall behind it goes, the ledger goes with it
//! ([`Simulation::let_go_entry`](super::simulation::Simulation)) and the roof drops.
//!
//! Each design's forms are its model's (`assets/blender/house_kit.py` and the house's own
//! script), measured in metres about the middle of the entry's box as the model was drawn,
//! +z out to the street and the garage on +x. An entry is laid out in its cover's frame at
//! its design's size and stands [`SENDA_SCALE`] times larger, as its house does; its model
//! (`models::entry_model`) is cut to the same cells.

use std::sync::Arc;

use glam::{DVec2, DVec3};

use super::arena::cover_turn;
use super::debris_physics::DebrisMaterial;
use super::house_layout::{GarageSide, HOUSE_MODELS, HousePlan, SENDA_STYLES};
use super::house_structure::{COTTAGE_DEBRIS, PartKind};
use super::kinds::CoverKind;
use super::senda_layout::SENDA_SCALE;
use super::structure::{
    Brace, Breaking, Build, Contact, End, HeldLayouts, Levelling, Lie, Material, Part, PartSet, PartShape,
    Role, Structure, Support, Tipping,
};

/// How thick (m) an entry's walls and its roof's deck are.
pub const WALL: f64 = 0.2;
pub const ROOF_DECK: f64 = 0.1;
/// A window's foot and head (m): the piers beside it reach its head, the header runs over.
const WINDOW: (f64, f64) = (0.5, 1.27);
/// Where the room's walls end under the roof (m).
pub const WALL_TOP: f64 = 1.62;
/// Where a post meets its beam and an arch's pier its arch (m), and the beams' top.
const POST_TOP: f64 = 1.36;
const ARCH_SPRING: f64 = 1.24;
const BEAM_TOP: f64 = 1.52;
/// The head (m) of an arch's opening.
const ARCH_HEAD: f64 = 1.44;
/// The posts' square and the beams' width (m).
const POST: f64 = 0.26;
const BEAM: f64 = 0.16;
/// The ledger on the house wall: how high and how deep it is (m).
const LEDGER: (f64, f64) = (0.15, 0.05);
/// How far (m) before an entry's front only its steps, piers and planter reach.
const STEPS_OUT: f64 = 0.35;
/// An edge of a cell that runs on past the model.
pub const FAR: f64 = 50.0;

/// What an entry's part is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EntryPartKind {
    /// Part of the room's walls or of a stucco arch.
    Wall,
    Window,
    /// The course over the window, or a porch's beam or arch.
    Header,
    Post,
    /// The porch's floor and steps.
    Floor,
    Sheet,
    /// What the roof hangs from on the house's wall: seen and struck by nothing.
    Ledger,
}

/// A side of an entry its model is cut on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EntryFace {
    /// The street front: `(x, y)`.
    Front,
    /// The room's outer wall, the wall between it and the porch, and the porch's open
    /// side: `(z, y)`.
    Outer,
    Inner,
    Porch,
    /// The porch's floor and steps, all one part.
    Floor,
    /// Roof `k` of the entry's ([`EntryForm::roofs`]), in plan: `(x, z)`.
    Roof(usize),
}

/// A rectangle of one of an entry's faces a part is drawn from.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EntryCell {
    pub face: EntryFace,
    pub min: DVec2,
    pub max: DVec2,
}

/// What an entry's part is and the cells of the model it is drawn from.
#[derive(Clone, Debug, PartialEq)]
pub struct EntryRole {
    pub kind: EntryPartKind,
    pub cells: Vec<EntryCell>,
}

/// How a roof over an entry falls.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Pitch {
    /// From the house's wall to the street.
    Shed { top: f64 },
    /// Both ways from a ridge running out from the house.
    Gable { rise: f64 },
    /// From a ridge out from the house to `ridge` (z), and to the street.
    Hip { top: f64, ridge: f64 },
    /// From a level top edge along the house, its ends falling over `end` metres.
    Lean { top: f64, end: f64 },
}

/// A roof over an entry: its eaves' span along the street, how far it oversails the
/// street wall, its eave's height and where its sheets part.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EntryRoof {
    x: (f64, f64),
    over: f64,
    eave: f64,
    pitch: Pitch,
    splits: &'static [f64],
}

impl EntryRoof {
    /// The deck's top over `(x, z)` for an entry reaching `half` metres either way from
    /// the middle of its depth.
    fn top(&self, x: f64, z: f64, half: f64) -> f64 {
        let (from, to) = self.x;
        let (middle, wide) = ((from + to) / 2.0, (to - from) / 2.0);
        let street = half + self.over;
        let run = street + half;
        let aside = (1.0 - (x - middle).abs() / wide).clamp(0.0, 1.0);
        let out = street - z;
        self.eave
            + match self.pitch {
                Pitch::Shed { top } => (top - self.eave) * out / run,
                Pitch::Gable { rise } => rise * aside,
                Pitch::Hip { top, ridge } => {
                    (top - self.eave) * aside.min((out / (street - ridge)).max(0.0))
                }
                Pitch::Lean { top, end } => {
                    (top - self.eave) * (aside * wide / end).min(out / run).min(1.0)
                }
            }
    }
}

/// How a porch bay's roof is carried.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Porch {
    /// Posts at these x under a beam.
    Posts(&'static [f64]),
    /// A stucco arch to the street (its opening's span along it) and one in its open side
    /// (its span out from the house), with a pier at the house's wall when `back`.
    Arches { street: (f64, f64), side: (f64, f64), back: bool },
}

/// The enclosed room: its walls' span along the street and its window's.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Room {
    x: (f64, f64),
    window: (f64, f64),
}

/// An entry as its house's model has it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EntryForm {
    room: Option<Room>,
    /// The porch bay's span along the street, its floor's height and what carries its roof.
    porch: ((f64, f64), f64, Porch),
    /// Highest first.
    roofs: &'static [EntryRoof],
}

const KIT_ROOM: Room = Room { x: (0.05, 1.4), window: (0.415, 1.035) };
const KIT_PORCH: (f64, f64) = (-1.4, 0.05);
const KIT_ARCHES: Porch = Porch::Arches { street: (-1.18, 0.0), side: (-0.45, 0.5), back: true };
const KIT_SHED: EntryRoof = EntryRoof {
    x: (-0.2, 1.42),
    over: 0.25,
    eave: 1.72,
    pitch: Pitch::Shed { top: 2.05 },
    splits: &[0.72],
};
const KIT_COVER: EntryRoof = EntryRoof {
    x: (-1.52, 0.05),
    over: 0.15,
    eave: 1.56,
    pitch: Pitch::Shed { top: 1.86 },
    splits: &[],
};
/// A small street gable over the porch bay, parted along its ridge.
const KIT_COVER_GABLE: EntryRoof = EntryRoof {
    pitch: Pitch::Gable { rise: 0.33 },
    splits: &[-0.735],
    ..KIT_COVER
};

/// Each model's entry, by the model's name.
const FORMS: [(&str, EntryForm); 9] = [
    (
        "small-monterey",
        EntryForm {
            room: Some(KIT_ROOM),
            porch: (KIT_PORCH, 0.36, Porch::Posts(&[-1.28])),
            roofs: &[EntryRoof {
                x: (-1.52, 1.42),
                pitch: Pitch::Shed { top: 2.2 },
                splits: &[-0.675, 0.05, 0.72],
                ..KIT_SHED
            }],
        },
    ),
    (
        "spanish",
        EntryForm {
            room: Some(Room { x: (-1.4, 0.15), window: (-0.935, -0.315) }),
            porch: ((0.15, 1.4), 0.24, Porch::Arches { street: (0.29, 1.26), side: (-0.75, 0.45), back: false }),
            roofs: &[EntryRoof {
                x: (-1.52, 1.42),
                pitch: Pitch::Hip { top: 2.0, ridge: -0.47 },
                splits: &[-0.8, -0.05, 0.7],
                ..KIT_SHED
            }],
        },
    ),
    (
        "craftsman",
        EntryForm {
            room: None,
            porch: ((-1.4, 1.4), 0.12, Porch::Posts(&[-1.26, 1.26])),
            roofs: &[EntryRoof {
                x: (-1.6, 1.6),
                over: 0.2,
                eave: 1.55,
                pitch: Pitch::Lean { top: 2.0, end: 0.7 },
                splits: &[-0.6, 0.5],
            }],
        },
    ),
    (
        "prairie",
        EntryForm {
            room: Some(KIT_ROOM),
            porch: (KIT_PORCH, 0.24, Porch::Posts(&[-1.26])),
            roofs: &[KIT_SHED, EntryRoof { splits: &[-0.7], ..KIT_COVER }],
        },
    ),
    (
        "small-spanish",
        EntryForm {
            room: Some(KIT_ROOM),
            porch: (KIT_PORCH, 0.24, KIT_ARCHES),
            roofs: &[
                EntryRoof {
                    pitch: Pitch::Gable { rise: 0.243 },
                    splits: &[0.61],
                    ..KIT_SHED
                },
                KIT_COVER_GABLE,
            ],
        },
    ),
    (
        "medium-spanish",
        EntryForm {
            room: Some(KIT_ROOM),
            porch: (KIT_PORCH, 0.24, KIT_ARCHES),
            roofs: &[
                EntryRoof {
                    pitch: Pitch::Hip { top: 1.963, ridge: 0.19 },
                    splits: &[0.61],
                    ..KIT_SHED
                },
                EntryRoof { splits: &[-0.7], ..KIT_COVER },
            ],
        },
    ),
    (
        "medium-monterey",
        EntryForm {
            room: Some(KIT_ROOM),
            porch: (KIT_PORCH, 0.24, Porch::Posts(&[-1.26])),
            roofs: &[KIT_SHED, KIT_COVER_GABLE],
        },
    ),
    (
        "large-craftsman",
        EntryForm {
            room: Some(Room { x: (-1.4, 0.1), window: (-1.03, -0.27) }),
            porch: ((0.1, 1.4), 0.24, Porch::Posts(&[0.22, 1.3])),
            roofs: &[EntryRoof {
                x: (-1.5, 1.5),
                splits: &[-0.7, 0.1, 0.75],
                ..KIT_SHED
            }],
        },
    ),
    (
        "large-monterey",
        EntryForm {
            room: Some(Room { x: (-1.375, 0.475), window: (-0.75, -0.15) }),
            porch: ((0.475, 1.375), 0.24, Porch::Posts(&[1.285])),
            roofs: &[EntryRoof {
                x: (-1.575, 1.525),
                eave: 1.62,
                pitch: Pitch::Gable { rise: 0.4185 },
                splits: &[-0.8, -0.025, 0.75],
                ..KIT_SHED
            }],
        },
    ),
];

/// An entry's form fitted to its cover's box: from the metres its model was drawn in to
/// its cover's frame, mirrored for a garage on the other side.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EntryFrame {
    form: &'static EntryForm,
    /// Half the model's box along the street and out from the house.
    wide: f64,
    half: f64,
    /// Cover metres to a model metre along each axis, x negative when mirrored.
    scale: DVec3,
}

impl EntryFrame {
    /// The frame of the entry before a house of `plan` whose cover's box is `size` (its
    /// width across the front, its depth and its height) in the design's metres.
    pub fn of(plan: HousePlan, size: DVec3) -> Option<Self> {
        let style = plan.style % SENDA_STYLES.len() as u8;
        let model = HOUSE_MODELS.iter().find(|model| model.styles.contains(&style))?;
        let form = FORMS.iter().find(|(name, _)| *name == model.name).map(|(_, form)| form)?;
        let authored = model.authored();
        let entry = authored.entry?;
        let (across, out) = if authored.door_wall == 0 {
            (entry.w, entry.d)
        } else {
            (entry.d, entry.w)
        };
        let mirror = if plan.garage == authored.garage { 1.0 } else { -1.0 };
        debug_assert_eq!(authored.garage, GarageSide::Right);
        Some(Self {
            form,
            wide: across / 2.0,
            half: out / 2.0,
            scale: DVec3::new(mirror * size.x / across, size.y / entry.h, size.z / out),
        })
    }

    /// The face a triangle of the model (cover's frame) is cut on: `paved` for the finishes
    /// floors and steps are laid in.
    pub fn face_of(&self, triangle: [DVec3; 3], paved: bool) -> EntryFace {
        let [a, b, c] = triangle.map(|p| p / self.scale);
        let (at, top) = ((a + b + c) / 3.0, a.y.max(b.y).max(c.y));
        let ((from, to), floor, _) = self.form.porch;
        // The porch's floor and steps, and the piers and planter out before the eaves.
        if paved && top < floor + 0.01 || at.z > self.half + STEPS_OUT {
            return EntryFace::Floor;
        }
        for (k, roof) in self.form.roofs.iter().enumerate() {
            let within = at.x > roof.x.0 - 0.05 && at.x < roof.x.1 + 0.05;
            let eaves = at.z > self.half + 0.08 && at.y > roof.eave - 0.2;
            if within && (eaves || at.y > roof.top(at.x, at.z, self.half) - ROOF_DECK - 0.03) {
                return EntryFace::Roof(k);
            }
        }
        let front = if self.form.room.is_some() { 0.25 } else { 0.35 };
        if at.z > self.half - front {
            return EntryFace::Front;
        }
        // An open porch has a side beam at each end.
        let Some(room) = self.form.room else {
            return if at.x < 0.0 { EntryFace::Outer } else { EntryFace::Porch };
        };
        // The wall between the room and the porch, with the sills and brackets on it.
        let inner = if from < room.x.0 { to } else { from };
        let into_porch = (at.x - inner) * (inner - (room.x.0 + room.x.1) / 2.0).signum();
        if into_porch > 0.12 {
            EntryFace::Porch
        } else if into_porch.abs() < (room.x.1 - room.x.0) / 2.0 {
            EntryFace::Inner
        } else {
            EntryFace::Outer
        }
    }

    /// Whether `face` is a wall whose outer side faces the cover's +x (its front faces
    /// +z), and that side's x.
    pub fn side(&self, face: EntryFace) -> (bool, f64) {
        let ((from, to), ..) = self.form.porch;
        let at = match (face, self.form.room) {
            (EntryFace::Outer, Some(room)) if room.x.0 < from => room.x.0,
            (EntryFace::Outer, Some(room)) => room.x.1,
            (EntryFace::Inner, Some(room)) if room.x.0 < from => room.x.1,
            (EntryFace::Inner, Some(room)) => room.x.0,
            (_, Some(room)) if room.x.0 < from => to,
            _ => from,
        } * self.scale.x;
        let room = self.form.room.map_or(0.0, |room| (room.x.0 + room.x.1) / 2.0 * self.scale.x);
        let away = if face == EntryFace::Inner { at > room } else { at > 0.0 };
        (away, at)
    }

    /// The deck's top of roof `k` over `(x, z)`, and its span in plan.
    pub fn roof_top(&self, k: usize, x: f64, z: f64) -> f64 {
        self.form.roofs[k].top(x / self.scale.x, z / self.scale.z, self.half) * self.scale.y
    }

    pub fn roof_plan(&self, k: usize) -> (DVec2, DVec2) {
        let roof = &self.form.roofs[k];
        self.span(
            DVec2::new(roof.x.0, -self.half),
            DVec2::new(roof.x.1, self.half + roof.over),
            self.scale.z,
        )
    }

    /// Cover metres to a model metre upward.
    pub fn lift(&self) -> f64 {
        self.scale.y
    }

    /// Where roof `k`'s planes fold: the lines across the street front (x) and along it (z).
    pub fn roof_folds(&self, k: usize) -> (Vec<f64>, Vec<f64>) {
        let roof = &self.form.roofs[k];
        let (from, to) = roof.x;
        let middle = (from + to) / 2.0 * self.scale.x;
        match roof.pitch {
            Pitch::Shed { .. } => (Vec::new(), Vec::new()),
            Pitch::Gable { .. } => (vec![middle], Vec::new()),
            Pitch::Hip { ridge, .. } => (vec![middle], vec![ridge * self.scale.z]),
            Pitch::Lean { end, .. } => {
                let mut ends = [(from + end) * self.scale.x, (to - end) * self.scale.x];
                ends.sort_by(f64::total_cmp);
                (ends.to_vec(), Vec::new())
            }
        }
    }

    /// The room's floor in plan, inside its walls.
    pub fn room_floor(&self) -> Option<(DVec2, DVec2)> {
        let room = self.form.room?;
        Some(self.span(
            DVec2::new(room.x.0 + WALL, -self.half),
            DVec2::new(room.x.1 - WALL, self.half - WALL),
            self.scale.z,
        ))
    }

    /// The openings of `face` torn stucco keeps clear of (`[s0, y0, s1, y1]` in its cells'
    /// coordinates), those of a part still drawn alone (`window`: the room's).
    pub fn openings(&self, face: EntryFace, window: bool) -> Vec<[f64; 4]> {
        let (_, floor, porch) = self.form.porch;
        let mut openings = Vec::new();
        let mut open = |low: DVec2, high: DVec2| {
            let (min, max) = self.span(low, high, self.scale.y);
            openings.push([min.x, min.y, max.x, max.y]);
        };
        match face {
            EntryFace::Front => {
                if let Some(room) = self.form.room.filter(|_| window) {
                    open(DVec2::new(room.window.0, WINDOW.0), DVec2::new(room.window.1, WINDOW.1));
                }
                if let Porch::Arches { street, .. } = porch {
                    open(DVec2::new(street.0, floor), DVec2::new(street.1, ARCH_HEAD));
                }
            }
            EntryFace::Porch => {
                if let Porch::Arches { side, .. } = porch {
                    let (z, y) = (self.scale.z, self.scale.y);
                    openings.push([side.0 * z, floor * y, side.1 * z, ARCH_HEAD * y]);
                }
            }
            _ => {}
        }
        openings
    }

    /// Whether torn stucco shows along `face`'s cuts: a wall's, not a porch's posts and
    /// beams.
    pub fn walls(&self, face: EntryFace, x: f64) -> bool {
        let ((from, to), _, porch) = self.form.porch;
        let at = x / self.scale.x;
        match face {
            EntryFace::Outer | EntryFace::Inner => self.form.room.is_some(),
            EntryFace::Porch => matches!(porch, Porch::Arches { .. }),
            EntryFace::Front => {
                matches!(porch, Porch::Arches { .. }) || !(at > from && at < to)
            }
            _ => false,
        }
    }

    /// A rectangle's corners in the cover's frame, lowest first: its first axis along x,
    /// its second scaled by `second`.
    fn span(&self, low: DVec2, high: DVec2, second: f64) -> (DVec2, DVec2) {
        let scale = DVec2::new(self.scale.x, second);
        let (a, b) = (low * scale, high * scale);
        (a.min(b), a.max(b))
    }
}

/// A part being laid out, in the model's metres.
struct Laid {
    kind: EntryPartKind,
    shapes: Vec<PartShape>,
    cells: Vec<EntryCell>,
    lie: Lie,
    element: u16,
}

/// An entry being laid out in its model's metres.
struct Frame<'a> {
    form: &'a EntryForm,
    wide: f64,
    half: f64,
    parts: Vec<Laid>,
    supports: Vec<(usize, Support)>,
    braces: Vec<(usize, Brace)>,
}

fn boxed(min: DVec3, max: DVec3) -> PartShape {
    PartShape::aligned(min, max)
}

fn cell(face: EntryFace, s: (f64, f64), t: (f64, f64)) -> EntryCell {
    EntryCell {
        face,
        min: DVec2::new(s.0, t.0),
        max: DVec2::new(s.1, t.1),
    }
}

/// The shares of its support a part passes on: resting on it, framed into it at one end,
/// tied beside it or nailed to its edge.
const REST: f32 = 1.0;
const FRAMED: f32 = 0.9;
const TIED: f32 = 0.6;
const NAILED: f32 = 0.45;
/// Neighbouring roof sheets' decking.
const SHEET_TIE: f32 = 0.3;

/// The walls' and the roof's elements: a body landing hard breaks apart at them first.
const FRONT: u16 = 0;
const OUTER: u16 = 1;
const INNER: u16 = 2;
const PORCH: u16 = 3;
const ROOF: u16 = 4;

impl Frame<'_> {
    fn add(&mut self, kind: EntryPartKind, element: u16, lie: Lie, shapes: Vec<PartShape>, cells: Vec<EntryCell>) -> usize {
        self.parts.push(Laid { kind, shapes, cells, lie, element });
        self.parts.len() - 1
    }

    /// `part` held by `by`, which passes on `share`, at `end` of its span.
    fn hold(&mut self, part: usize, by: usize, share: f32, end: End) {
        self.supports.push((part, Support { by: by as u16, share, seat: 0.0, end }));
    }

    fn brace(&mut self, part: usize, any: &[usize]) {
        self.braces.push((part, Brace::any(any.iter().copied())));
    }

    fn build(&mut self) {
        use EntryPartKind as Kind;
        let (half, wide) = (self.half, self.wide);
        let form = *self.form;
        let ((from, to), floor, porch) = form.porch;
        // The ledgers: one behind the room's roof and one behind the porch's.
        let split = form.room.map_or(0.0, |room| if room.x.0 < from { from } else { to });
        let ends = form.roofs.iter().fold((f64::MAX, f64::MIN), |(low, high), roof| {
            (low.min(roof.x.0), high.max(roof.x.1))
        });
        let ends = (ends.0.max(-wide), ends.1.min(wide));
        let ledgers = [(ends.0, split), (split, ends.1)].map(|(a, b)| {
            let top = form
                .roofs
                .iter()
                .filter(|roof| roof.x.0 < (a + b) / 2.0 && (a + b) / 2.0 < roof.x.1)
                .map(|roof| roof.top((a + b) / 2.0, -half, half))
                .fold(0.0, f64::max);
            let shape = boxed(DVec3::new(a, top - LEDGER.0, -half), DVec3::new(b, top, -half + LEDGER.1));
            self.add(Kind::Ledger, ROOF, Lie::Any, vec![shape], Vec::new())
        });
        let ledger_at = |x: f64| ledgers[usize::from(x > split)];

        // The room: its street wall round the window, and its two side walls in two
        // panels each. The panels at the back are nailed to the house.
        let mut walls = Vec::new();
        let mut room_front = None;
        if let Some(room) = form.room {
            let (x0, x1) = room.x;
            let (u0, u1) = room.window;
            let face = Lie::Face(DVec3::Z);
            let low = half - WALL;
            // Out to the cells' far side where the model runs on past the room.
            let (left, right) = if x0 < from { (-FAR, x1) } else { (x0, FAR) };
            let mut front = |kind, x: (f64, f64), y: (f64, f64), s: (f64, f64), t: (f64, f64)| {
                let shape = boxed(DVec3::new(x.0, y.0, low), DVec3::new(x.1, y.1, half));
                self.add(kind, FRONT, face, vec![shape], vec![cell(EntryFace::Front, s, t)])
            };
            let (foot, head) = WINDOW;
            let piers = [
                front(Kind::Wall, (x0, u0), (0.0, head), (left, u0), (-FAR, head)),
                front(Kind::Wall, (u1, x1), (0.0, head), (u1, right), (-FAR, head)),
            ];
            let sill = front(Kind::Wall, (u0, u1), (0.0, foot), (u0, u1), (-FAR, foot));
            let glass = front(Kind::Window, (u0, u1), WINDOW, (u0, u1), WINDOW);
            let header = front(Kind::Header, (x0, x1), (head, WALL_TOP), (left, right), (head, FAR));
            let mut side = |face: EntryFace, x: (f64, f64), split: f64| {
                let element = if face == EntryFace::Outer { OUTER } else { INNER };
                [(-half, split), (split, half - WALL)].map(|z| {
                    let shape = boxed(DVec3::new(x.0, 0.0, z.0), DVec3::new(x.1, WALL_TOP, z.1));
                    let s = if z.0 == -half { (-FAR, split) } else { (split, FAR) };
                    self.add(Kind::Wall, element, Lie::Face(DVec3::X), vec![shape], vec![cell(face, s, (-FAR, FAR))])
                })
            };
            // Parted clear of the slit windows in them.
            let (first, last) = ((x0, x0 + WALL), (x1 - WALL, x1));
            let (outer_x, inner_x) = if x0 < from { (first, last) } else { (last, first) };
            let outer = side(EntryFace::Outer, outer_x, 0.17 * half / 0.75);
            let inner = side(EntryFace::Inner, inner_x, 0.0);
            // Which side wall stands behind each pier.
            let behind = if x0 < from { [outer, inner] } else { [inner, outer] };
            self.hold(glass, sill, REST, End::Any);
            for (k, (&pier, wall)) in piers.iter().zip(behind).enumerate() {
                let end = if k == 0 { End::A } else { End::B };
                self.hold(header, pier, REST, end);
                self.hold(header, wall[1], NAILED, end);
                self.brace(pier, &[wall[1], header]);
                self.brace(wall[0], &ledgers);
                self.brace(wall[1], &[wall[0], pier]);
                walls.extend(wall);
            }
            self.brace(sill, &piers);
            room_front = Some((header, behind, inner));
        }

        // The porch: what carries its roof at the street and along its open side.
        let outside = if form.room.is_none() || from < split { from } else { to };
        let inward = if outside == from { 1.0 } else { -1.0 };
        let inner = room_front.map(|(_, _, inner)| inner);
        let across = |a: f64, b: f64| if a < b { (a, b) } else { (b, a) };
        let porch_s = match form.room {
            None => (-FAR, FAR),
            Some(_) if outside == from => (-FAR, to),
            Some(_) => (from, FAR),
        };
        let along = Lie::Length(DVec3::X);
        let out = Lie::Length(DVec3::Z);
        let mut stands = Vec::new();
        let (beam, side_beams) = match porch {
            Porch::Posts(posts) => {
                for (k, &x) in posts.iter().enumerate() {
                    let r = POST / 2.0;
                    // Its collider keeps inside the entry's box.
                    let x = x.clamp(r - wide, wide - r);
                    let s = match k {
                        _ if posts.len() == 1 => porch_s,
                        0 => (porch_s.0, (posts[0] + posts[1]) / 2.0),
                        _ => ((posts[0] + posts[1]) / 2.0, porch_s.1),
                    };
                    let z = half - r;
                    let shape = boxed(DVec3::new(x - r, 0.0, z - r), DVec3::new(x + r, POST_TOP, z + r));
                    stands.push(self.add(
                        Kind::Post,
                        PORCH,
                        Lie::Length(DVec3::Y),
                        vec![shape],
                        vec![cell(EntryFace::Front, s, (-FAR, POST_TOP))],
                    ));
                }
                let shape = boxed(
                    DVec3::new(from, POST_TOP, half - BEAM),
                    DVec3::new(to, BEAM_TOP, half),
                );
                let beam = self.add(
                    Kind::Header,
                    PORCH,
                    along,
                    vec![shape],
                    vec![cell(EntryFace::Front, porch_s, (POST_TOP, FAR))],
                );
                let (first, last) = (stands[0], stands[stands.len() - 1]);
                self.hold(beam, first, REST, End::A);
                match inner {
                    Some(inner) if posts.len() == 1 => self.hold(beam, inner[1], FRAMED, End::B),
                    _ => self.hold(beam, last, REST, End::B),
                }
                // A beam back to the house from each open end.
                let sides: Vec<(f64, usize, EntryFace)> = if form.room.is_none() {
                    vec![(from, first, EntryFace::Outer), (to, last, EntryFace::Porch)]
                } else {
                    let outer = if outside == from { first } else { last };
                    vec![(outside, outer, EntryFace::Porch)]
                };
                let mut beams = Vec::new();
                for (x, post, face) in sides {
                    let step = if x == from { 1.0 } else { -1.0 };
                    let (a, b) = across(x + 0.05 * step, x + (0.05 + BEAM) * step);
                    let shape = boxed(
                        DVec3::new(a, POST_TOP, -half),
                        DVec3::new(b, BEAM_TOP, half - BEAM),
                    );
                    let cells = vec![cell(face, (-FAR, FAR), (-FAR, FAR))];
                    let beam = self.add(Kind::Header, PORCH, out, vec![shape], cells);
                    self.hold(beam, post, REST, End::A);
                    self.hold(beam, ledger_at(x), FRAMED, End::B);
                    beams.push(beam);
                }
                for &post in &stands {
                    let mut by = beams.clone();
                    by.push(beam);
                    self.brace(post, &by);
                }
                (beam, beams)
            }
            Porch::Arches { back, .. } => {
                let wide = 0.22 * inward;
                let (a, b) = across(outside, outside + wide);
                let middle = (from + to) / 2.0;
                let (outer_s, inner_s) = if outside == from {
                    ((porch_s.0, middle), (middle, porch_s.1))
                } else {
                    ((middle, porch_s.1), (porch_s.0, middle))
                };
                let side_x = across(outside, outside + WALL * inward);
                let corner = self.add(
                    Kind::Wall,
                    PORCH,
                    Lie::Length(DVec3::Y),
                    vec![boxed(DVec3::new(a, 0.0, half - 0.25), DVec3::new(b, ARCH_SPRING, half))],
                    vec![
                        cell(EntryFace::Front, outer_s, (-FAR, ARCH_SPRING)),
                        cell(EntryFace::Porch, (0.0, FAR), (-FAR, ARCH_SPRING)),
                    ],
                );
                stands.push(corner);
                // The arch's other jamb is the room's wall's.
                if let Some(inner) = inner {
                    self.parts[inner[1]]
                        .cells
                        .push(cell(EntryFace::Front, inner_s, (-FAR, ARCH_SPRING)));
                }
                let street = self.add(
                    Kind::Header,
                    PORCH,
                    Lie::Face(DVec3::Z),
                    vec![boxed(DVec3::new(from, ARCH_SPRING, half - WALL), DVec3::new(to, BEAM_TOP, half))],
                    vec![cell(EntryFace::Front, porch_s, (ARCH_SPRING, FAR))],
                );
                self.hold(street, corner, REST, End::A);
                if let Some(inner) = inner {
                    self.hold(street, inner[1], FRAMED, End::B);
                }
                let mut open_cells = vec![cell(EntryFace::Porch, (-FAR, FAR), (ARCH_SPRING, FAR))];
                let pier = back.then(|| {
                    let shape = boxed(
                        DVec3::new(side_x.0, 0.0, -half),
                        DVec3::new(side_x.1, ARCH_SPRING, -half + 0.3),
                    );
                    self.add(
                        Kind::Wall,
                        PORCH,
                        Lie::Length(DVec3::Y),
                        vec![shape],
                        vec![cell(EntryFace::Porch, (-FAR, 0.0), (-FAR, ARCH_SPRING))],
                    )
                });
                if pier.is_none() {
                    open_cells.push(cell(EntryFace::Porch, (-FAR, 0.0), (-FAR, ARCH_SPRING)));
                }
                let side = self.add(
                    Kind::Header,
                    PORCH,
                    Lie::Face(DVec3::X),
                    vec![boxed(
                        DVec3::new(side_x.0, ARCH_SPRING, -half),
                        DVec3::new(side_x.1, BEAM_TOP, half - WALL),
                    )],
                    open_cells,
                );
                self.hold(side, corner, REST, End::A);
                match pier {
                    Some(pier) => {
                        self.hold(side, pier, REST, End::B);
                        self.brace(pier, &ledgers);
                        walls.push(pier);
                    }
                    None => self.hold(side, ledger_at(outside), FRAMED, End::B),
                }
                self.brace(corner, &[street, side]);
                (street, vec![side])
            }
        };
        // The floor holds nothing up: it is broken out with the last of what stands on it.
        let (a, b) = (from, to);
        let slab = self.add(
            Kind::Floor,
            PORCH,
            Lie::Face(DVec3::Y),
            vec![boxed(DVec3::new(a, 0.0, -half), DVec3::new(b, floor, half))],
            vec![cell(EntryFace::Floor, (-FAR, FAR), (-FAR, FAR))],
        );
        let mut on_floor = stands.clone();
        on_floor.extend(inner.iter().flatten());
        self.brace(slab, &on_floor);

        // The roof's sheets, from the ledger to what stands at the street.
        for (k, roof) in form.roofs.iter().enumerate() {
            let mut lines = vec![-FAR];
            lines.extend(roof.splits);
            lines.push(FAR);
            let mut last: Option<usize> = None;
            for span in lines.windows(2) {
                let (a, b) = (span[0].max(roof.x.0).max(-wide), span[1].min(roof.x.1).min(wide));
                let middle = (a + b) / 2.0;
                let sheet = self.add(
                    Kind::Sheet,
                    ROOF,
                    self.sheet_lie(roof, middle),
                    vec![self.sheet_shape(roof, a, b)],
                    vec![cell(EntryFace::Roof(k), (span[0], span[1]), (-FAR, FAR))],
                );
                self.hold(sheet, ledger_at(middle), REST, End::B);
                let over_room = form.room.is_some_and(|room| middle > room.x.0 && middle < room.x.1);
                match room_front {
                    Some((header, behind, _)) if over_room => {
                        self.hold(sheet, header, REST, End::A);
                        // The side wall it also lies on carries it when the front is gone.
                        let room = form.room.expect("a room");
                        for (x, wall) in [(room.x.0, behind[0]), (room.x.1, behind[1])] {
                            if x > a - 0.3 && x < b + 0.3 {
                                self.hold(sheet, wall[1], TIED, End::A);
                            }
                        }
                    }
                    _ => {
                        self.hold(sheet, beam, REST, End::A);
                        for &side in &side_beams {
                            let (low, high) = shape_x(&self.parts[side].shapes[0]);
                            if high > a - 0.1 && low < b + 0.1 {
                                self.hold(sheet, side, TIED, End::A);
                            }
                        }
                    }
                }
                if let Some(last) = last {
                    self.hold(sheet, last, SHEET_TIE, End::Any);
                    self.hold(last, sheet, SHEET_TIE, End::Any);
                }
                last = Some(sheet);
            }
        }
    }

    /// The slab of `roof` between `a` and `b`, inside the entry's box: under its deck's
    /// corners and where its planes meet.
    fn sheet_shape(&self, roof: &EntryRoof, a: f64, b: f64) -> PartShape {
        let half = self.half;
        let mut xs = vec![a, b];
        let middle = (roof.x.0 + roof.x.1) / 2.0;
        if middle > a && middle < b {
            xs.push(middle);
        }
        let mut zs = vec![-half, half];
        if let Pitch::Hip { ridge, .. } = roof.pitch {
            zs.push(ridge);
        }
        PartShape::Hull(
            xs.iter()
                .flat_map(|&x| {
                    zs.iter().flat_map(move |&z| {
                        let top = roof.top(x, z, half);
                        [DVec3::new(x, top, z), DVec3::new(x, top - ROOF_DECK, z)]
                    })
                })
                .collect(),
        )
    }

    /// How a sheet of `roof` about `x` lies: tiles up.
    fn sheet_lie(&self, roof: &EntryRoof, x: f64) -> Lie {
        let at = |x: f64, z: f64| roof.top(x, z, self.half);
        let step = 0.1;
        let slope = DVec3::new(
            (at(x - step, 0.0) - at(x + step, 0.0)) / (2.0 * step),
            1.0,
            (at(x, -step) - at(x, step)) / (2.0 * step),
        );
        Lie::Roof(slope.normalize())
    }
}

/// The span of a box shape along x.
fn shape_x(shape: &PartShape) -> (f64, f64) {
    let points = shape.points();
    points.iter().fold((f64::MAX, f64::MIN), |(low, high), p| (low.min(p.x), high.max(p.x)))
}

/// What is left of an entry stands while its weight lies this far inside the ground it
/// stands on per metre up: a wall with nothing beside it tips over whole.
const ENTRY_TIPPING: Tipping = Tipping {
    margin: 0.0,
    rise: 0.1,
    snap: None,
};
/// An entry counts as brought down once its roof is down or less than this share of it
/// stands, and the dust that raises (m).
const LEVELLED: f64 = 0.4;
const ENTRY_DUST: f64 = 3.0;
/// An arch's piers are solid: they take two standard shells. So does a porch's floor, poured
/// concrete.
const PIER_STRENGTH: f64 = 60.0;
const FLOOR_STRENGTH: f64 = 75.0;
const FLOOR_DENSITY: f64 = 0.8;
/// More than anything strikes with: the ledger goes with the house's wall alone.
const LEDGER_STRENGTH: f64 = 1e9;

fn material(kind: EntryPartKind, element: u16) -> Material {
    let like = |kind: PartKind| kind.material();
    match kind {
        EntryPartKind::Wall if element == PORCH => Material {
            strength: PIER_STRENGTH,
            ..like(PartKind::Panel)
        },
        EntryPartKind::Wall => like(PartKind::Panel),
        EntryPartKind::Window => like(PartKind::Window),
        EntryPartKind::Header => like(PartKind::Gable),
        EntryPartKind::Post => like(PartKind::Post),
        EntryPartKind::Sheet => like(PartKind::Sheet),
        EntryPartKind::Floor => Material {
            strength: FLOOR_STRENGTH,
            density: FLOOR_DENSITY,
            surface: DebrisMaterial::Concrete,
            breaking: Breaking::Splinters,
            tear: 0.0,
        },
        EntryPartKind::Ledger => Material {
            strength: LEDGER_STRENGTH,
            ..like(PartKind::Plate)
        },
    }
}

/// Lay out the entry before a house of `plan` in its cover's box, `size` in the design's
/// metres.
fn lay_out(plan: HousePlan, size: DVec3) -> Option<Structure> {
    let frame = EntryFrame::of(plan, size)?;
    let mut laid = Frame {
        form: frame.form,
        wide: frame.wide,
        half: frame.half,
        parts: Vec::new(),
        supports: Vec::new(),
        braces: Vec::new(),
    };
    laid.build();
    let style = &SENDA_STYLES[usize::from(plan.style) % SENDA_STYLES.len()];
    let scale = frame.scale;
    let fit = |shape: &PartShape| match shape {
        PartShape::Hull(points) => PartShape::Hull(points.iter().map(|p| *p * scale).collect()),
        shape => {
            let (min, max) = shape
                .points()
                .iter()
                .fold((DVec3::INFINITY, DVec3::NEG_INFINITY), |(min, max), p| {
                    (min.min(*p * scale), max.max(*p * scale))
                });
            PartShape::aligned(min, max)
        }
    };
    let parts: Vec<Part> = laid
        .parts
        .iter()
        .map(|part| {
            let kind = part.kind;
            let cells = part
                .cells
                .iter()
                .map(|cell| {
                    let by = match cell.face {
                        EntryFace::Front => DVec2::new(scale.x, scale.y),
                        EntryFace::Roof(_) => DVec2::new(scale.x, scale.z),
                        _ => DVec2::new(scale.z, scale.y),
                    };
                    let (a, b) = (cell.min * by, cell.max * by);
                    EntryCell { min: a.min(b), max: a.max(b), ..*cell }
                })
                .collect();
            let mut made = Part::new(
                part.shapes.iter().map(fit).collect(),
                material(kind, part.element),
                Role::Entry(EntryRole { kind, cells }),
            );
            made.element = part.element;
            made.lie = match part.lie {
                Lie::Roof(up) => Lie::Roof((up / scale).normalize()),
                lie => lie,
            };
            made.grounded = made.min.y < 0.01 || kind == EntryPartKind::Ledger;
            made.paint = Some(match kind {
                EntryPartKind::Sheet => style.roof,
                EntryPartKind::Window | EntryPartKind::Post => style.trim,
                EntryPartKind::Floor => PAVING,
                _ => style.siding,
            });
            match kind {
                EntryPartKind::Ledger => {
                    made.footing = true;
                    made.contact = Contact::Nothing;
                }
                EntryPartKind::Floor => {
                    made.contact = Contact::Nothing;
                    made.blocks_ground = false;
                }
                EntryPartKind::Sheet => {}
                _ => made.upright = true,
            }
            if made.grounded && !matches!(kind, EntryPartKind::Ledger | EntryPartKind::Floor) {
                made.contacts = made.base();
            }
            made
        })
        .collect();
    let mut structure = Structure::new(
        Build::Entry { size },
        cover_turn(CoverKind::Concrete, Some(plan)),
        parts,
        COTTAGE_DEBRIS,
    );
    for (part, support) in laid.supports {
        structure.supports[part].push(support);
    }
    structure.tidy_supports();
    let ledgers = PartSet::from_indices(
        (0..structure.parts.len()).filter(|&index| structure.parts[index].footing),
    );
    structure.join_supports(&ledgers);
    // What hangs on the house by a ledger is held upright by it.
    for part in 0..structure.parts.len() {
        structure.parts[part].anchor =
            structure.supports[part].iter().any(|support| ledgers.contains(support.by as usize));
    }
    for (part, brace) in laid.braces {
        // So are the walls and piers standing against the house, nailed to it.
        if brace.any.iter().any(|&by| ledgers.contains(by as usize)) {
            structure.parts[part].anchor = true;
        }
        // The walls of a corner stand and fall together.
        for &by in &brace.any {
            let by = by as usize;
            let wall = |index: usize| structure.parts[index].upright && structure.parts[index].grounded;
            if wall(part) && wall(by) {
                structure.join(part, by);
            }
        }
        structure.parts[part].braces.push(brace);
    }
    for joints in &mut structure.joints {
        joints.sort_unstable();
    }
    // A shell on the box over the ledger or the floor strikes what is there to strike.
    let count = structure.parts.len();
    for index in 0..count {
        if structure.parts[index].contact != Contact::Nothing {
            continue;
        }
        let at = structure.parts[index].middle();
        let near = (0..count)
            .filter(|&other| structure.parts[other].contact != Contact::Nothing)
            .min_by(|&a, &b| {
                let gap = |other: usize| structure.parts[other].distance(at);
                gap(a).total_cmp(&gap(b)).then(a.cmp(&b))
            });
        structure.parts[index].struck_as = near.map(|other| other as u16);
    }
    structure.tipping = Some(ENTRY_TIPPING);
    structure.whole = true;
    structure.hinges = true;
    structure.levelling = Levelling {
        keys: PartSet::from_indices((0..count).filter(|&index| {
            matches!(&structure.parts[index].role, Role::Entry(role) if role.kind == EntryPartKind::Sheet)
        })),
        share: LEVELLED,
        announce: true,
        dust: ENTRY_DUST,
    };
    structure.variant = u32::from(plan.style) * 3 + plan.street.unsigned_abs() as u32;
    Some(structure)
}

/// The dust of a porch's poured floor.
const PAVING: u32 = 0xb8b2a6;

/// What an entry's layout follows from: its house's plan and its cover's size.
type EntryKey = (HousePlan, [u64; 3]);

fn key(plan: HousePlan, size: DVec3) -> EntryKey {
    (plan, size.to_array().map(f64::to_bits))
}

/// The entries laid out that something still holds, at their designs' size.
static ENTRIES: HeldLayouts<EntryKey> = HeldLayouts::new();
/// The entries as they stand in the world.
static STANDING: HeldLayouts<EntryKey> = HeldLayouts::new();

/// The structure of the entry before a house of `plan`, `size` its cover's box in the
/// design's metres, shared with whatever still holds it ([`HeldLayouts`]).
pub fn entry_structure(plan: HousePlan, size: DVec3) -> Option<Arc<Structure>> {
    EntryFrame::of(plan, size)?;
    Some(ENTRIES.get_or_lay_out(key(plan, size), || lay_out(plan, size).expect("a framed entry")))
}

/// The structure an entry cover of `size` (world metres) stands as.
pub fn standing_entry_structure(plan: HousePlan, size: DVec3) -> Option<Arc<Structure>> {
    let design = size / SENDA_SCALE;
    EntryFrame::of(plan, design)?;
    Some(STANDING.get_or_lay_out(key(plan, size), || {
        entry_structure(plan, design)
            .expect("a framed entry")
            .scaled(SENDA_SCALE)
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sim::senda_entries::entry_covers;
    use crate::sim::senda_layout::senda_houses;

    /// Every entry of the level, by its house's plan and design size.
    fn entries() -> Vec<(HousePlan, DVec3)> {
        entry_covers(&senda_houses())
            .iter()
            .map(|c| (c.house_plan.expect("its house's plan"), DVec3::new(c.w, c.h, c.d)))
            .collect()
    }

    fn falls(layout: &Structure, gone: &PartSet) -> PartSet {
        layout
            .giving_way_with(gone, DVec3::Z, &mut Default::default())
            .falling
    }

    fn of_kind(layout: &Structure, kind: EntryPartKind) -> PartSet {
        PartSet::from_indices(
            (0..layout.parts.len()).filter(|&k| layout.parts[k].entry().kind == kind),
        )
    }

    /// Whole, every entry stands and fills its cover's box, as the plain cover's collider
    /// did.
    #[test]
    fn every_entry_stands_whole_in_its_covers_box() {
        for (plan, size) in entries() {
            let layout = entry_structure(plan, size).expect("an entry's structure");
            assert!(falls(&layout, &PartSet::EMPTY).is_empty(), "{plan:?} falls as it stands");
            let (min, max) = layout.bounds();
            let half = DVec3::new(size.x / 2.0, 0.0, size.z / 2.0);
            for (a, b) in [(min.x, -half.x), (max.x, half.x), (min.y, 0.0), (min.z, -half.z), (max.z, half.z)] {
                assert!((a - b).abs() < 0.011, "{plan:?}: {min}..{max} in a box of {size}");
            }
            assert!(max.y <= size.y && max.y > size.y - 0.1, "{plan:?}: {} high of {}", max.y, size.y);
        }
    }

    /// No one wall, post or sheet takes the entry down with it; the roof comes down once
    /// what stands under its street edge is gone, or the house's wall behind it.
    #[test]
    fn an_entry_comes_down_a_wall_at_a_time() {
        for (plan, size) in entries() {
            let layout = entry_structure(plan, size).expect("an entry's structure");
            let sheets = of_kind(&layout, EntryPartKind::Sheet);
            for part in (0..layout.parts.len()).filter(|&part| !layout.parts[part].footing) {
                let down = falls(&layout, &PartSet::from_indices([part]));
                assert!(
                    sheets.iter().any(|sheet| sheet != part && !down.contains(sheet))
                        && (down.len() as f64) < layout.breakable() as f64 * (1.0 - LEVELLED),
                    "{plan:?}: {:?} {part} brings down {:?}",
                    layout.parts[part].entry().kind,
                    down.iter().collect::<Vec<_>>()
                );
            }
            let street = PartSet::from_indices((0..layout.parts.len()).filter(|&k| {
                let part = &layout.parts[k];
                part.grounded && !part.footing && part.contact == Contact::All
            }));
            for gone in [street, of_kind(&layout, EntryPartKind::Ledger)] {
                let down = falls(&layout, &gone);
                assert!(
                    sheets.iter().all(|sheet| down.contains(sheet)),
                    "{plan:?}: the roof stays up on nothing: {:?}",
                    down.iter().collect::<Vec<_>>()
                );
            }
        }
    }
}
