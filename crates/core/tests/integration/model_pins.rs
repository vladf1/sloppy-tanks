//! Pins every value the model builders produce: the three themes' scenery, the
//! vehicles and their wrecks, and each map's covers as they stand, batched as
//! presentation draws them. A hash covers each node's name, transform and
//! visibility, and each drawable's material, flags, instances and mesh (positions,
//! normals, UVs, colours, indices and custom attributes, bit for bit), so a
//! construction speed-up that moves one vertex, reorders one triangle or drops one
//! node fails here. Update a pin only for an intentional change to a model.

use sloppy_core::models::MapTheme;
use sloppy_core::sim::map_options::MapId;

use crate::model_pin_hash::{covers_pin, scenery_pin, vehicles_pin};

/// Where a model's pin was recorded: an operating system and architecture
/// (`std::env::consts`) and whether it was a debug build.
type Platform = (&'static str, &'static str, bool);

const MAC_DEBUG: Platform = ("macos", "aarch64", true);
const MAC_RELEASE: Platform = ("macos", "aarch64", false);
const LINUX_DEBUG: Platform = ("linux", "x86_64", true);

/// The pin recorded for this platform and build, if any. Scenery that turns angles
/// takes `f64::sin` and its kin from the system's math library natively, whose last
/// bits differ between macOS and Linux, and between debug and release builds of the
/// same sources (already at 4ba8be26, before any of these speed-ups). CI pins Linux
/// debug; a platform with no pin reports its hash rather than failing.
fn platform_pin(pins: &[(Platform, u64)]) -> Option<u64> {
    let here = (
        std::env::consts::OS,
        std::env::consts::ARCH,
        cfg!(debug_assertions),
    );
    pins.iter()
        .find(|(platform, _)| *platform == here)
        .map(|(_, pin)| *pin)
}

fn assert_pin(what: &str, actual: u64, expected: impl Into<Option<u64>>) {
    let Some(expected) = expected.into() else {
        eprintln!("{what}: no pin for this platform; it hashes to {actual:#018x}");
        return;
    };
    assert_eq!(
        actual, expected,
        "{what} changed: pin {actual:#018x}, expected {expected:#018x}"
    );
}

#[test]
fn village_scenery_is_pinned() {
    assert_pin(
        "village scenery",
        scenery_pin(MapTheme::Village),
        platform_pin(&[
            (MAC_DEBUG, 0x3f65_4e92_8ac0_e73d),
            (MAC_RELEASE, 0x9e40_3a18_9cac_268a),
            (LINUX_DEBUG, 0x7d7d_5148_c5d1_dffa),
        ]),
    );
}

#[test]
fn harbor_scenery_is_pinned() {
    assert_pin(
        "harbor scenery",
        scenery_pin(MapTheme::Harbor),
        platform_pin(&[
            (MAC_DEBUG, 0xd571_5a4f_ce12_0310),
            (MAC_RELEASE, 0xd571_5a4f_ce12_0310),
            (LINUX_DEBUG, 0x74b5_1f76_a06d_eec8),
        ]),
    );
}

#[test]
fn quarry_scenery_is_pinned() {
    assert_pin(
        "quarry scenery",
        scenery_pin(MapTheme::Quarry),
        platform_pin(&[
            (MAC_DEBUG, 0x2c8a_c925_a331_02cb),
            (MAC_RELEASE, 0x3db3_8697_2d61_c71a),
            (LINUX_DEBUG, 0x3397_6e3d_5921_fcc1),
        ]),
    );
}

#[test]
fn vehicles_and_wrecks_are_pinned() {
    assert_pin("vehicles and wrecks", vehicles_pin(), 0xe8c8_acb7_44f3_904b);
}

#[test]
fn village_covers_are_pinned() {
    assert_pin(
        "village covers",
        covers_pin(MapId::Village),
        platform_pin(&[
            (MAC_DEBUG, 0xd49f_9f41_01f5_78a5),
            (MAC_RELEASE, 0xa11c_e1f4_2c2e_64e6),
            (LINUX_DEBUG, 0xde69_5f2d_c018_8640),
        ]),
    );
}

#[test]
fn harbor_covers_are_pinned() {
    assert_pin(
        "harbor covers",
        covers_pin(MapId::Harbor),
        0xf844_4ae0_a7d4_5f65,
    );
}

#[test]
fn quarry_covers_are_pinned() {
    assert_pin(
        "quarry covers",
        covers_pin(MapId::Quarry),
        0x821d_ab56_c31d_348f,
    );
}
