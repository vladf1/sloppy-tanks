# Timber

`bun scripts/generate-wood-texture.ts` draws the timber atlas straight into the runtime
copy, `public/textures/wood/timber.webp` (1024 px, quality 82): three rows of flat-sawn
pine plank faces (rings, cathedral arches, fibres and knots, weathered along the grain),
each tileable left to right, over a row of end-grain cells (rings around an off-centre
pith, drying checks, saw marks), three stencilled crate lids and a strip of rusted steel
strap. `crates/core/src/models/timber_model.rs` maps the plank rows along each member at
2.4 m per atlas width and the cells onto its ends, and `crate_model.rs` the lids and
straps; the image also serves as the members' bump map.
