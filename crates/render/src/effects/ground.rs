//! What the arena floor throws up when something strikes it: the dust color and
//! the darker clods of each map's ground, so a blast on a village lane kicks
//! brown dirt, on its meadows dark earth and grass, on the harbor's concrete grey
//! grit and in the quarry pale sand.

use sloppy_core::models::{in_village_square, is_village_dirt};
use sloppy_core::sim::senda_layout::{is_senda_paved, senda_design_point};

use crate::color::hex_to_linear;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Ground {
    #[default]
    Village,
    Harbor,
    Quarry,
    Senda,
}

/// The dust raised from a surface and the clods thrown off it, sRGB hex.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Soil {
    pub dust: u32,
    pub clods: [u32; 3],
}

const LANE: Soil = Soil {
    dust: 0xc29a6b,
    clods: [0x6b4a2c, 0x8a6440, 0x4d3520],
};
const MEADOW: Soil = Soil {
    dust: 0x77706a,
    clods: [0x4a3a26, 0x454026, 0x5c4a30],
};
const CONCRETE: Soil = Soil {
    dust: 0xa9a7a0,
    clods: [0x7d7b76, 0x5e5c58, 0x9a978f],
};
const SAND: Soil = Soil {
    dust: 0xd4a07a,
    clods: [0xa86a48, 0xc68a60, 0x80503a],
};

/// Dry grass on a clod of turf (a truer green reads as an emerald in the map grades).
const SOD: u32 = 0x42462a;

impl Soil {
    /// The grass on top of this soil's clods of turf, if it grows any.
    pub fn sod(&self) -> Option<u32> {
        (*self == MEADOW).then_some(SOD)
    }
}

/// Whether the world point `(x, z)` lies on Senda's paving.
fn senda_paved(x: f64, z: f64) -> bool {
    let at = senda_design_point(x, z);
    is_senda_paved(at.x, at.y)
}

/// Whether the ground at `(x, z)` on the map of `theme` is paved (concrete, asphalt or
/// setts), which tracks scuff but cannot sink into.
pub fn is_paved(theme: &str, x: f64, z: f64) -> bool {
    match theme {
        "harbor" => true,
        "village" => in_village_square(x, z, 0.0),
        "neighborhood" => senda_paved(x, z),
        _ => false,
    }
}

impl Ground {
    pub fn from_theme(theme: &str) -> Self {
        match theme {
            "harbor" => Self::Harbor,
            "quarry" => Self::Quarry,
            "neighborhood" => Self::Senda,
            _ => Self::Village,
        }
    }

    /// The soil at a point of this map.
    pub fn soil(self, x: f64, z: f64) -> Soil {
        match self {
            Self::Village if is_village_dirt(x, z) => LANE,
            Self::Village => MEADOW,
            Self::Harbor => CONCRETE,
            Self::Quarry => SAND,
            // The level answers in its design metres.
            Self::Senda if senda_paved(x, z) => CONCRETE,
            Self::Senda => MEADOW,
        }
    }

    /// Linear dust color at a point.
    pub fn dust(self, x: f64, z: f64) -> [f64; 3] {
        hex_to_linear(self.soil(x, z).dust).map(f64::from)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sloppy_core::sim::senda_layout::{SENDA_SCALE, Street};

    #[test]
    fn streets_are_paved_and_the_greenbelt_is_not() {
        for street in Street::ALL {
            let line = street.line();
            let (at, _) = line.at(line.length() / 2.0);
            let at = at * SENDA_SCALE;
            assert!(is_paved("neighborhood", at.x, at.y), "{street:?}");
        }
        assert!(!is_paved("neighborhood", 1e3, 1e3));
    }
}
