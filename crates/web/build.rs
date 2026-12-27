//! Gives the engine's own Wasm (`bun run wasm:engine`, `wasm:labs`) the stack the shell's
//! has (`crates/desktop/build.rs`): its start-up overflows the 1 MB Wasm gets by default.

fn main() {
    println!("cargo:rerun-if-changed=build.rs");
    if std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("wasm32") {
        println!("cargo:rustc-link-arg-cdylib=-zstack-size=0x800000");
    }
}
