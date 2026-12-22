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
            (MAC_DEBUG, 0xa8ad_87fe_187e_6447),
            (MAC_RELEASE, 0xcb41_0556_3caf_5504),
            (LINUX_DEBUG, 0xe18d_fe64_3b09_9688),
        ]),
    );
}

#[test]
fn harbor_scenery_is_pinned() {
    assert_pin(
        "harbor scenery",
        scenery_pin(MapTheme::Harbor),
        platform_pin(&[
            (MAC_DEBUG, 0xc897_bf01_ec5c_4759),
            (MAC_RELEASE, 0xc897_bf01_ec5c_4759),
            (LINUX_DEBUG, 0x978f_fdca_82b5_2040),
        ]),
    );
}

#[test]
fn quarry_scenery_is_pinned() {
    assert_pin(
        "quarry scenery",
        scenery_pin(MapTheme::Quarry),
        platform_pin(&[
            (MAC_DEBUG, 0x83e3_545c_f428_87ea),
            (MAC_RELEASE, 0xc884_5da6_a8a7_e757),
            (LINUX_DEBUG, 0x4b61_d62c_6eef_e3e7),
        ]),
    );
}

#[test]
fn vehicles_and_wrecks_are_pinned() {
    assert_pin("vehicles and wrecks", vehicles_pin(), 0x14fd_3cd8_e6f1_39e3);
}

#[test]
fn village_covers_are_pinned() {
    assert_pin(
        "village covers",
        covers_pin(MapId::Village),
        platform_pin(&[
            (MAC_DEBUG, 0x3143_5be5_2ebe_5078),
            (MAC_RELEASE, 0x849d_a746_4f30_63b7),
            (LINUX_DEBUG, 0xfe56_f208_f684_c47f),
        ]),
    );
}

#[test]
fn harbor_covers_are_pinned() {
    assert_pin(
        "harbor covers",
        covers_pin(MapId::Harbor),
        0x16c4_a286_0af8_becb,
    );
}

#[test]
fn quarry_covers_are_pinned() {
    assert_pin(
        "quarry covers",
        covers_pin(MapId::Quarry),
        0xd0c8_580c_2e1a_a894,
    );
}
