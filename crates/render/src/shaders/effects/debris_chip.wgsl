// Lit debris chips: shards, clods and splinters shaded like the scene.
// The vertex colour's red shades every piece's faces.
// instance_data.w 0: a chip, with a per-instance glow for clods still hot from a
// fireball, instance_data.xyz the linear HDR glow added to the emissive light.
// instance_data.w 1: a piece of two colours, whose vertex colour's green marks the faces
// that show instance_data.xyz where the others show the tint: sawn wood's bare wood
// (`wood_chips.rs`: a splinter's end grain and split sides, a board's back, edges and
// ends) and a clod's grass or dry crust (`particles.rs`).
fn effect_surface(s: ptr<function, Surface>, f: EffectFragment) {
    if f.instance_data.w > 0.5 {
        (*s).color = mix(f.tint.rgb, f.instance_data.xyz, f.vertex_color.g) * f.vertex_color.r;
    } else {
        (*s).color = f.tint.rgb * f.vertex_color.r;
        (*s).emissive += f.instance_data.xyz;
    }
}
