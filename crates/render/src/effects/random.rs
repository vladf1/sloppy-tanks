//! Cosmetic randomness, the former `Math.random`. It is deliberately separate from
//! the seeded simulation stream (`simulation.rng`): effects may draw from it in any
//! order without changing bot decisions, trajectories or outcomes.

/// SplitMix64 in [0, 1). Tests can pin it to a constant, like mocking `Math.random`.
#[derive(Clone, Debug)]
pub struct CosmeticRandom {
    state: u64,
    fixed: Option<f64>,
}

impl Default for CosmeticRandom {
    fn default() -> Self {
        Self::seeded(0x5eed_7a4c_u64)
    }
}

impl CosmeticRandom {
    pub fn seeded(seed: u64) -> Self {
        Self {
            state: seed,
            fixed: None,
        }
    }

    /// Always returns `value` (the tests' `Math.random = () => 0.5`).
    pub fn constant(value: f64) -> Self {
        Self {
            state: 0,
            fixed: Some(value),
        }
    }

    // Called, not inlined: the effects draw from it at over a hundred places.
    #[inline(never)]
    pub fn next_f64(&mut self) -> f64 {
        if let Some(value) = self.fixed {
            return value;
        }
        self.state = self.state.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^= z >> 31;
        (z >> 11) as f64 / (1u64 << 53) as f64
    }
}
