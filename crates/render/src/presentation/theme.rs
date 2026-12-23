//! Each map theme's light, sky and fog, from `presentation.ts` `reset()` and
//! `scenery.ts` (`createLighting`, `defaultSunShadow`, `fitSunShadow`). Dusty Dig
//! bakes low and warm: a raking sun, cool sky fill with warm sand bounce from
//! below, and a warm dusty haze that softens the far cuts and red buttes. Every value is set on
//! each reset, so switching maps restores the other themes. Extra levels use
//! the village look with plain pads and floors.

use glam::Vec3;
use sloppy_core::sim::data::ARENA;
use sloppy_core::sim::maps::MapTheme;
use sloppy_core::sim::senda_layout::SENDA_SCALE;

use crate::camera::ShadowCamera;

/// `SHADOW_DEPTH` in scenery.ts: the sun box's depth span the bias was tuned for.
pub const SHADOW_DEPTH: f32 = 219.5;
pub const SHADOW_MAP_SIZE: u32 = 2048;
pub const SHADOW_BIAS: f32 = -0.0002;
pub const SHADOW_NORMAL_BIAS: f32 = 0.05;
/// Spread of the sun shadow's filter taps in shadow-map texels. At 1 the taps sit
/// where the bilinear compares complete the filter's tent exactly; any other spread
/// steps the penumbra as shadows move. The 3×3 tent gives penumbrae about 20 cm
/// wide across the sun's direction, longer along it as the sun lowers.
pub const SHADOW_FILTER_RADIUS: f32 = 1.0;
/// No map shows a surface that receives the sun's shadow below this height (the
/// deepest, the village creek bed, is under 5 m down), so the renderer skips
/// casters whose shadows could only land outside the views.
pub const SHADOW_RECEIVER_FLOOR: f32 = -10.0;
/// The quarry's fitted shadow box: the arena square and the apron props beside
/// its wall, heights from its floor cuts to its machinery.
const QUARRY_SHADOW_HALF: f32 = 68.0;
const QUARRY_SHADOW_LOW: f32 = -2.0;
const QUARRY_SHADOW_HIGH: f32 = 9.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Theme {
    Village,
    Harbor,
    Quarry,
    /// Senda's stucco streets, under the village's sky.
    Senda,
    /// An extra level's plain yard.
    Custom,
}

impl Theme {
    pub fn from_name(name: &str) -> Theme {
        match name {
            "village" => Theme::Village,
            "harbor" => Theme::Harbor,
            "quarry" => Theme::Quarry,
            "neighborhood" => Theme::Senda,
            _ => Theme::Custom,
        }
    }

    /// The core's theme, which an extra level's yard has none of.
    pub fn map_theme(self) -> Option<MapTheme> {
        match self {
            Theme::Village => Some(MapTheme::Village),
            Theme::Harbor => Some(MapTheme::Harbor),
            Theme::Quarry => Some(MapTheme::Quarry),
            Theme::Senda => Some(MapTheme::Neighborhood),
            Theme::Custom => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Theme::Village => "village",
            Theme::Harbor => "harbor",
            Theme::Quarry => "quarry",
            Theme::Senda => "neighborhood",
            Theme::Custom => "custom",
        }
    }
}

/// The frame-wide look beyond Three's lights (`gpu::Renderer::set_atmosphere`): a
/// drawn sky with sun and clouds, aerial-perspective haze, cloud shadows, a sky rim
/// light, bloom, ambient occlusion and a color grade. Colors are sRGB hex. The
/// default is off: a flat background, Three's linear fog and plain ACES output,
/// which the labs' reference frames use.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Atmosphere {
    pub enabled: bool,
    /// Sky overhead and at the horizon, times `sky_intensity` (linear).
    pub zenith: u32,
    pub horizon: u32,
    pub sky_intensity: f32,
    /// The sun's halo and disc, times `sun_glow_intensity`.
    pub sun_glow: u32,
    pub sun_glow_intensity: f32,
    /// Angular radius of the sun disc, radians.
    pub sun_radius: f32,
    pub clouds: Clouds,
    pub haze: Haze,
    pub ridges: Ridges,
    pub ground: Ground,
    /// Strength of the sky rim on grazing walls and hulls.
    pub rim: f32,
    pub bloom: Bloom,
    /// Multiplies the theme's exposure.
    pub exposure: f32,
    /// Ambient occlusion strength 0..1.
    pub occlusion: f32,
    /// The tone curve; `Tone::ACES` keeps Three's per-channel ACES.
    pub tone: Tone,
    pub grade: Grade,
}

/// The output's filmic curve (`output.wgsl` `filmic`), applied to each colour's
/// brightest channel so hues and saturation pass through untouched: a toe power, a
/// shoulder, where scene mid grey lands on the display and the exposed level that
/// reaches white (Lottes, "Advanced Techniques and Optimization of HDR Color
/// Pipelines", 2016).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tone {
    /// Toe power: 1 is linear shade, higher presses shade toward black.
    pub contrast: f32,
    /// How gently highlights roll into white (1 = the curve's own shoulder).
    pub shoulder: f32,
    /// Display level (linear) a scene mid grey of 0.18 lands on.
    pub mid: f32,
    /// Exposed scene level that reaches white.
    pub white: f32,
}

impl Tone {
    /// No filmic curve: the output uses Three's ACES.
    pub const ACES: Tone = Tone {
        contrast: 0.0,
        shoulder: 1.0,
        mid: 0.18,
        white: 1.0,
    };
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Clouds {
    /// Share of the sky they cover, 0..1.
    pub coverage: f32,
    /// Sunlit tops and shaded undersides.
    pub lit: u32,
    pub shade: u32,
    /// Sunlight their shadows take from the ground, 0..1.
    pub shadow: f32,
}

/// Exponential height haze tinted by the sky behind it (aerial perspective).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Haze {
    /// Extinction per metre at height 0.
    pub density: f32,
    /// How fast it thins with height, per metre.
    pub falloff: f32,
    /// Metres from the eye before it begins: the play area stays clear.
    pub start: f32,
    /// The most of a surface it hides, 0..1.
    pub max: f32,
    /// Half-size in metres of the square around the arena centre it leaves mostly
    /// clear, and the width over which it fades in beyond that square.
    pub clear_half_size: f32,
    pub clear_fade: f32,
    /// The share of the haze that still settles inside that square: a hint of depth
    /// toward the far side of the overview.
    pub arena_share: f32,
    /// The color thin haze shifts distant surfaces toward (aerial perspective),
    /// times the sky intensity; thick haze becomes the sky itself.
    pub aerial: u32,
    /// Haze per metre that does not thin with height, from `far_start` metres out:
    /// far peaks fade whole into the horizon rather than only at their feet.
    pub far_density: f32,
    pub far_start: f32,
    /// How warmly haze looking toward the sun glows with the sun's halo color.
    pub sun_scatter: f32,
    /// The most a low mist lying beyond the arena hides at ground level, 0..1: far
    /// slopes rise out of it with clear crests.
    pub mist: f32,
}

/// Macro variation across large rough ground (`ground_macro` in common.wgsl) and the
/// sunlight its sunlit stretches bounce into the shade beside them.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Ground {
    /// Slope of the rolling relief painted into the ground's shading, 0 for flat.
    pub relief: f32,
    /// How much the ground's albedo swings between hollows and crests, 0..1.
    pub tone: f32,
    /// How far the drier crests bleach toward a pale straw, 0..1.
    pub dry_bleach: f32,
    /// Share of the sun's brightness that reaches shade as warm bounce light.
    pub bounce: f32,
}

impl Ground {
    pub const NONE: Ground = Ground {
        relief: 0.0,
        tone: 0.0,
        dry_bleach: 0.0,
        bounce: 0.0,
    };
}

/// Distant ranges drawn into the sky along the horizon, behind the scenery.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Ridges {
    /// Their color before the haze, times the sky intensity.
    pub color: u32,
    /// Ray slope of the tallest peaks (0 = none).
    pub height: f32,
    /// Features around the horizon.
    pub features: f32,
    /// Flat mesa tops, 0..1.
    pub mesa: f32,
    /// Share of the horizon left open between them, 0..1: 0 a continuous range,
    /// higher values scattered headlands and islands.
    pub gaps: f32,
    /// Three ranges instead of two, stepping back from this colour (the nearest, before
    /// the haze, times the sky intensity) to `color` (the farthest).
    pub near: Option<u32>,
    /// A massif standing over the far range.
    pub summit: Option<Summit>,
}

impl Ridges {
    pub const NONE: Ridges = Ridges {
        color: 0,
        height: 0.0,
        features: 0.0,
        mesa: 0.0,
        gaps: 0.0,
        near: None,
        summit: None,
    };
}

/// A lone massif's two summits over the far range, the saddle between them toward
/// `toward` (world x and z, from the arena's middle).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Summit {
    pub toward: [f32; 2],
    /// The higher summit's height in ray slope.
    pub height: f32,
    /// The angle between the summits, radians.
    pub separation: f32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Bloom {
    /// Share of the blurred highlights added back.
    pub strength: f32,
    /// Linear brightness where highlights start to bloom, and the soft knee below it.
    pub threshold: f32,
    pub knee: f32,
}

/// The color grade on the tone-mapped image.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Grade {
    /// Blacks raised toward this color (0 = none).
    pub lift: [f32; 3],
    /// Midtone power per channel (1 = none; above 1 brightens).
    pub gamma: [f32; 3],
    /// Whites scaled per channel (1 = none).
    pub gain: [f32; 3],
    pub saturation: f32,
    /// Extra saturation for muted colors only (0 = none).
    pub vibrance: f32,
    pub contrast: f32,
    /// Corner darkening, 0..1.
    pub vignette: f32,
    /// Display level mapped to black: holds the black point down.
    pub black: f32,
    /// Split toning: the shadows' and highlights' tints (sRGB hex, applied at unit
    /// luminance) and their strengths 0..1.
    pub shadow_tint: u32,
    pub shadow_toning: f32,
    pub highlight_tint: u32,
    pub highlight_toning: f32,
    /// Lime foliage pulled toward a deeper green, and orange earth calmed, 0..1.
    pub foliage: f32,
    pub earth: f32,
    /// How much red hulls shed the pink cast the blue sky fill gives them, 0..1.
    pub red_hold: f32,
    /// Edge sharpening against the multisample resolve's softness, 0..1.
    pub sharpen: f32,
}

impl Grade {
    pub const NEUTRAL: Grade = Grade {
        lift: [0.0; 3],
        gamma: [1.0; 3],
        gain: [1.0; 3],
        saturation: 1.0,
        vibrance: 0.0,
        contrast: 1.0,
        vignette: 0.0,
        black: 0.0,
        shadow_tint: 0xffffff,
        shadow_toning: 0.0,
        highlight_tint: 0xffffff,
        highlight_toning: 0.0,
        foliage: 0.0,
        earth: 0.0,
        red_hold: 0.0,
        sharpen: 0.0,
    };
}

impl Default for Atmosphere {
    fn default() -> Self {
        Self {
            enabled: false,
            zenith: 0,
            horizon: 0,
            sky_intensity: 0.0,
            sun_glow: 0,
            sun_glow_intensity: 0.0,
            sun_radius: 0.0,
            clouds: Clouds {
                coverage: 0.52,
                lit: 0,
                shade: 0,
                shadow: 0.0,
            },
            haze: Haze {
                density: 0.0,
                falloff: 0.0,
                start: 0.0,
                max: 0.0,
                clear_half_size: 0.0,
                clear_fade: 0.0,
                arena_share: 0.0,
                aerial: 0,
                far_density: 0.0,
                far_start: 0.0,
                sun_scatter: 0.0,
                mist: 0.0,
            },
            ridges: Ridges::NONE,
            ground: Ground::NONE,
            rim: 0.0,
            bloom: Bloom {
                strength: 0.15,
                threshold: 1.0,
                knee: 0.5,
            },
            exposure: 1.0,
            occlusion: 0.0,
            tone: Tone::ACES,
            grade: Grade::NEUTRAL,
        }
    }
}

/// Renderer-independent environment values (converted to `gpu::Environment`).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ThemeLook {
    pub sky: u32,
    pub fog_near: f32,
    pub fog_far: f32,
    pub sun_color: u32,
    pub sun_intensity: f32,
    pub sun_position: Vec3,
    pub fill_color: u32,
    pub fill_ground: u32,
    pub fill_intensity: f32,
    pub shadow: ShadowCamera,
    pub atmosphere: Atmosphere,
}

/// Senda's ground bounce ([`ThemeLook::fill_ground`]).
const SENDA_FILL_GROUND: u32 = 0x9a968e;
/// Senda's late-afternoon sun, about 34 degrees up in the south-west. It reaches past the
/// camera's side onto the house fronts, so the stucco glows warm, every roof keeps a lit
/// and a shaded slope, and shadows fall away up the picture, half as long again as what
/// casts them is high. Warm, but no further: a more golden sun turned the tile roofs, the
/// stucco and the lawns into one brown. Its sky fill is only a cool grey, as the harbor's
/// is: a blue one, which the grade widens on neutral concrete and asphalt, turned the
/// driveways in shade to the colour of water and of the blue team.
const SENDA_SUN: (Vec3, u32, f32) = (Vec3::new(-50.0, 40.0, 32.0), 0xffe2c0, 6.9);
const SENDA_FILL: (u32, f32) = (0xa4b1c7, 3.7);

pub fn theme_look(theme: Theme) -> ThemeLook {
    /// The theme's value; extra levels take the village look.
    fn pick<T>(theme: Theme, quarry: T, harbor: T, village: T) -> T {
        match theme {
            Theme::Quarry => quarry,
            Theme::Harbor => harbor,
            Theme::Village | Theme::Senda | Theme::Custom => village,
        }
    }
    let quarry = theme == Theme::Quarry;
    // A morning sun from the village's side that just rakes its house fronts, so houses
    // and fences show a lit and a shaded face, a low golden late-afternoon one over the
    // harbor and a raking one across the quarry's layered rock.
    let senda = theme == Theme::Senda;
    let sun_position = if senda {
        SENDA_SUN.0
    } else {
        pick(
            theme,
            Vec3::new(-50.0, 34.0, 29.0),
            Vec3::new(-50.0, 30.0, 38.0),
            Vec3::new(-52.0, 45.0, 20.0),
        )
    };
    let shadow = if quarry {
        ShadowCamera::fit_square(
            sun_position,
            Vec3::ZERO,
            QUARRY_SHADOW_HALF,
            QUARRY_SHADOW_LOW,
            QUARRY_SHADOW_HIGH,
            SHADOW_DEPTH,
        )
    } else {
        // Senda stands SENDA_SCALE times its design, its wall's margin too: the box grows
        // with it, and stands as much further toward the sun so its corner toward the sun
        // stays inside the box's near face. Its texels grow with it (about 8.5 cm across
        // a 2048 map rather than 6.8), as fine against its houses as before.
        let grow = if senda { SENDA_SCALE as f32 } else { 1.0 };
        ShadowCamera::square(
            sun_position * grow,
            Vec3::ZERO,
            (ARENA as f32 + 10.0) * grow,
            0.5,
            SHADOW_DEPTH,
        )
    };
    // A strong warm key against a dimmer sky fill, and a bounce tinted by each map's
    // ground (grass, concrete, sand), so sunlight reads as sunlight and shade is lit
    // rather than graded. The village's fill is only just cool: the grade widens a blue
    // one, which turned its shaded dirt to slate and its grass and roofs toward teal.
    ThemeLook {
        sky: pick(theme, 0xd6c9b0, 0xa7bdc5, 0xaacbc2),
        fog_near: pick(theme, 110.0, 150.0, 210.0),
        fog_far: pick(theme, 380.0, 260.0, 380.0),
        sun_color: if senda {
            SENDA_SUN.1
        } else {
            pick(theme, 0xfff0d2, 0xffc88c, 0xffe9c5)
        },
        sun_intensity: if senda {
            SENDA_SUN.2
        } else {
            pick(theme, 5.4, 6.2, 5.6)
        },
        sun_position,
        fill_color: if senda {
            SENDA_FILL.0
        } else {
            pick(theme, 0x9cb8dc, 0xb8bac0, 0xaeb7be)
        },
        // Near-neutral bounces: the grade lifts saturation, so an olive one turned the
        // village's cream trim yellow-green in shade, and a warm one ran Senda's shaded
        // stucco into its sunlit tiles. Senda's is a grey with a touch of warmth, for the
        // stucco's bounce onto the paving beside it.
        fill_ground: if senda {
            SENDA_FILL_GROUND
        } else {
            pick(theme, 0xdcc2a2, 0x8e8a82, 0xb0a498)
        },
        fill_intensity: if senda {
            SENDA_FILL.1
        } else {
            pick(theme, 2.65, 2.3, 3.2)
        },
        shadow,
        atmosphere: theme_atmosphere(theme),
    }
}

/// Each map's sky, haze and light, a distinct time of day: a crisp, clear
/// morning over the pine village under a deep blue sky and white fair-weather
/// cumulus; a golden late afternoon over the harbor, its horizon peach toward the sun
/// and blue away from it over a cool sea; and a bright, hot desert day over the
/// quarry, a deep blue sky paling to dust at the horizon over red desert sand. Haze
/// lies thick low down and thins with height, a capped far layer steps distant ranges
/// back into solid bands of value, and cameras looking steeply down see through it.
/// The light carries the mood, not a grade: a warm key, a soft blue-grey sky fill that
/// is the only light in shade, and a bounce tinted by the ground around. The output
/// is a hue-keeping filmic curve with a firm toe (`Tone`), so blacks stay black,
/// shade stays readable and team colours keep their saturation; the grade adds no
/// colour cast, no shadow toning and no vignette, only calmer lime grass and orange
/// earth and sharpened edges.
fn theme_atmosphere(theme: Theme) -> Atmosphere {
    /// Mostly clear of haze: the arena and its walls, then a fade over the near backdrop.
    const HAZE_CLEAR_HALF_SIZE: f32 = ARENA as f32 + 8.0;
    const HAZE_CLEAR_FADE: f32 = 60.0;
    /// Bloom only what is hotter than sunlit white: emissives, fire and the sun.
    const BLOOM: Bloom = Bloom {
        strength: 0.12,
        threshold: 3.0,
        knee: 0.6,
    };
    /// A soft toe, which with the fill puts ground in shade at about a third of its
    /// sunlit luminance: a firmer one sank mines and tanks in shade into black. A long
    /// shoulder keeps sunlit paint from flattening into one colour.
    const TONE: Tone = Tone {
        contrast: 1.35,
        shoulder: 0.98,
        mid: 0.3,
        white: 3.6,
    };
    /// The share of the haze a noon map keeps inside its walls. More laid a pale veil over
    /// the whole playfield in the overview.
    const CLEAR_ARENA_SHARE: f32 = 0.05;
    /// The grade every map shares: no cast, no lift, no toning, no vignette.
    const GRADE: Grade = Grade {
        lift: [0.0; 3],
        gamma: [1.0; 3],
        gain: [1.0; 3],
        saturation: 1.15,
        vibrance: 0.4,
        contrast: 1.1,
        vignette: 0.0,
        black: 0.0,
        shadow_tint: 0xffffff,
        shadow_toning: 0.0,
        highlight_tint: 0xfff2dc,
        highlight_toning: 0.08,
        foliage: 1.0,
        earth: 0.45,
        red_hold: 0.7,
        sharpen: 0.6,
    };
    match theme {
        Theme::Senda => senda_atmosphere(theme_atmosphere(Theme::Village)),
        Theme::Village | Theme::Custom => Atmosphere {
            enabled: true,
            zenith: 0x2e6cc6,
            horizon: 0xc6dcee,
            sky_intensity: 1.15,
            sun_glow: 0xffeccc,
            sun_glow_intensity: 1.2,
            sun_radius: 0.022,
            clouds: Clouds {
                coverage: 0.52,
                lit: 0xffffff,
                shade: 0x95a4b8,
                shadow: 0.28,
            },
            haze: Haze {
                density: 0.0026,
                falloff: 0.045,
                start: 55.0,
                max: 0.8,
                clear_half_size: HAZE_CLEAR_HALF_SIZE,
                clear_fade: HAZE_CLEAR_FADE,
                arena_share: CLEAR_ARENA_SHARE,
                aerial: 0x86a4c8,
                far_density: 0.009,
                far_start: 135.0,
                sun_scatter: 0.3,
                mist: 0.4,
            },
            ridges: Ridges {
                color: 0x56739a,
                height: 0.055,
                features: 5.0,
                mesa: 0.0,
                gaps: 0.0,
                ..Ridges::NONE
            },
            ground: Ground {
                relief: 1.0,
                tone: 0.16,
                dry_bleach: 0.14,
                bounce: 0.14,
            },
            rim: 0.3,
            bloom: BLOOM,
            exposure: 0.84,
            occlusion: 0.7,
            tone: TONE,
            grade: Grade {
                // The dirt streets keep their red-brown: less green and an earth hardly
                // calmed, or a white sun bleaches them to straw.
                gain: [1.0, 0.97, 1.0],
                saturation: 1.18,
                vibrance: 0.45,
                // Contacts and the deepest shade reach near black.
                black: 0.011,
                earth: 0.1,
                ..GRADE
            },
        },
        Theme::Harbor => Atmosphere {
            enabled: true,
            zenith: 0x2e68c0,
            horizon: 0xe2dcd4,
            sky_intensity: 1.15,
            sun_glow: 0xffd4a8,
            sun_glow_intensity: 1.05,
            sun_radius: 0.022,
            clouds: Clouds {
                coverage: 0.5,
                lit: 0xfff0dc,
                shade: 0x8c9cb0,
                shadow: 0.28,
            },
            haze: Haze {
                density: 0.002,
                falloff: 0.04,
                start: 55.0,
                max: 0.8,
                clear_half_size: HAZE_CLEAR_HALF_SIZE,
                clear_fade: HAZE_CLEAR_FADE,
                arena_share: 0.5,
                aerial: 0x7c9cc4,
                far_density: 0.009,
                far_start: 125.0,
                sun_scatter: 0.3,
                mist: 0.35,
            },
            ridges: Ridges {
                color: 0x8aa2b4,
                height: 0.026,
                features: 4.0,
                mesa: 0.0,
                gaps: 0.42,
                ..Ridges::NONE
            },
            ground: Ground {
                relief: 0.35,
                tone: 0.1,
                dry_bleach: 0.0,
                bounce: 0.08,
            },
            rim: 0.3,
            bloom: BLOOM,
            exposure: 1.25,
            occlusion: 0.7,
            tone: TONE,
            grade: Grade {
                saturation: 1.21,
                highlight_tint: 0xffecd4,
                highlight_toning: 0.12,
                foliage: 0.6,
                earth: 0.3,
                ..GRADE
            },
        },
        Theme::Quarry => Atmosphere {
            enabled: true,
            zenith: 0x2a68c8,
            horizon: 0xd6dde4,
            sky_intensity: 1.1,
            sun_glow: 0xfff0d4,
            sun_glow_intensity: 1.1,
            sun_radius: 0.024,
            clouds: Clouds {
                coverage: 0.36,
                lit: 0xfffaf0,
                shade: 0xa8b0bc,
                shadow: 0.28,
            },
            haze: Haze {
                density: 0.0022,
                falloff: 0.035,
                start: 55.0,
                max: 0.78,
                clear_half_size: HAZE_CLEAR_HALF_SIZE,
                clear_fade: HAZE_CLEAR_FADE,
                arena_share: CLEAR_ARENA_SHARE,
                // Warm desert dust rather than a cool blue-grey, which turned the far
                // red buttes mauve.
                aerial: 0xb69c86,
                far_density: 0.0026,
                far_start: 110.0,
                sun_scatter: 0.45,
                mist: 0.3,
            },
            ridges: Ridges {
                color: 0xb8845f,
                height: 0.035,
                features: 4.0,
                mesa: 1.0,
                gaps: 0.0,
                ..Ridges::NONE
            },
            ground: Ground {
                relief: 1.3,
                tone: 0.14,
                dry_bleach: 0.1,
                // Strong: the red rock is dark, and its faces turned from the sun went black
                // at eye level.
                bounce: 0.3,
            },
            rim: 0.28,
            bloom: BLOOM,
            exposure: 0.59,
            occlusion: 0.7,
            tone: TONE,
            grade: Grade {
                saturation: 1.2,
                vibrance: 0.35,
                black: 0.012,
                foliage: 0.5,
                // Dusty Dig's red rock and sand are the point, so its orange calms only a
                // little. The soil itself is red enough: the grade casts nothing on top.
                gain: [1.0; 3],
                earth: 0.2,
                ..GRADE
            },
        },
    }
}

/// Senda's late afternoon in the foothills: the village's sky and light, a clear sky
/// with a few fair-weather clouds over a warm haze along the horizon, and behind the
/// scenery's hills three ranges stepping back from olive-brown to a pale blue-violet, a
/// broad, rounded twin-summited massif over the far one to the east-north-east.
fn senda_atmosphere(village: Atmosphere) -> Atmosphere {
    Atmosphere {
        zenith: 0x3270c4,
        horizon: 0xe6d8c4,
        sun_glow: 0xffdcb0,
        sun_glow_intensity: 1.15,
        clouds: Clouds {
            coverage: 0.4,
            lit: 0xfff6ea,
            shade: 0x9ea6b6,
            shadow: 0.28,
        },
        haze: Haze {
            // Warm dust: a blue one laid a grey veil on the dry hills round the walls.
            aerial: 0xa8a4a8,
            density: 0.0016,
            mist: 0.2,
            far_density: 0.007,
            sun_scatter: 0.4,
            // Clear over the level and its wall as it stands, SENDA_SCALE times its design.
            clear_half_size: village.haze.clear_half_size * SENDA_SCALE as f32,
            clear_fade: village.haze.clear_fade * SENDA_SCALE as f32,
            ..village.haze
        },
        ridges: Ridges {
            color: 0x8c96b4,
            height: 0.085,
            features: 4.0,
            mesa: 0.0,
            gaps: 0.0,
            near: Some(0x6c6448),
            summit: Some(Summit {
                toward: [0.924, -0.383],
                height: 0.07,
                separation: 0.22,
            }),
        },
        ground: Ground {
            // The warm sun already yellows the lawns' drier patches.
            dry_bleach: 0.06,
            bounce: 0.1,
            ..village.ground
        },
        exposure: 0.93,
        // A softer toe than the other maps': the dark lawns in the narrow yards sank to
        // black under theirs.
        tone: Tone {
            contrast: 1.24,
            ..village.tone
        },
        // Its concrete and stucco are neutral, so it takes none of the village's warmer earth.
        grade: Grade {
            gain: [1.0; 3],
            saturation: 1.17,
            vibrance: 0.32,
            contrast: 1.18,
            black: 0.008,
            earth: 0.5,
            ..village.grade
        },
        ..village
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn themes_restore_their_own_light() {
        let village = theme_look(Theme::Village);
        assert_eq!(theme_look(Theme::Custom), village);
        assert_ne!(theme_look(Theme::Harbor), village);
        let quarry = theme_look(Theme::Quarry);
        assert_ne!(quarry, village);
        assert!(quarry.shadow.right - quarry.shadow.left > 136.0);
        assert_eq!(Theme::from_name("superstress"), Theme::Custom);
    }
}
