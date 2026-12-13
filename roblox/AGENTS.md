# Working on the Roblox port

`roblox/` is a Luau port of Sloppy Tanks, kept apart from the Rust game: nothing here is
built, linted or tested by the repository's `bun run check`, and nothing outside depends
on it. The root `AGENTS.md`'s code style and camera and feel rules apply here too.

Read before changing anything:

- [README.md](README.md): what the port plays, the layout, installing the tools,
  exporting meshes, syncing Studio, the Studio slots, uploading assets and publishing.
- [docs/studio.md](docs/studio.md): driving Studio through its MCP server: play tests,
  probes, the `SloppyDebug` hook, captures, recovering a stuck Studio, publishing.
- [docs/practices.md](docs/practices.md): porting from the Rust source, comparing with the
  web game in the same scene, judging motion from video, critic rounds, and what Roblox
  taught the port.

The short version:

- The Rust game is the single source of truth. Levels, scenery, water, balance, map
  rules, bot profiles, cameras, meshes and textures are generated from it
  (`bun roblox/tools/export-levels.ts`); never edit the generated files. Add a value the
  Rust code exposes to the exporter (`tools/export-levels/src/game_data.rs`) rather than
  typing it into Luau; port only what it keeps private, and cite its source.
- `bun roblox/tools/export-levels.ts --check` (CI: `.github/workflows/roblox.yml`) fails
  while the generated modules are older than the Rust game; add `--assets` to check the
  uploaded models and images too.
- `bun roblox/tools/studio.ts sync --full` before a play test after any restart;
  `bun roblox/tools/playtest.ts <MapId>` starts one without clicks.
- Every wait on Studio is bounded and fails fast on script errors.
- Studio draws nothing while the display sleeps; never keep the Mac awake or change its
  lock settings on your own. Ask the user.
- Judge anything that moves from full-frame-rate video beside the web game, not stills.
- Lint with `selene src` and `stylua --check src tests`, test with `lune run tests/run.luau`
  (from `roblox/`).
- After testing significant Roblox game changes, publish them to the Sloppy Tanks
  **dev** place (138977177082568) with `bun roblox/tools/publish-place.ts` from
  the repository root. Verify the returned revision and report it to the user.
  This standing request covers only the dev place. Skip documentation-only changes.
- Never print, copy or commit an API key; tools read them from files in the home
  directory.
