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

- Port values and rules from `crates/core` and cite their source; regenerate exported
  data (`bun roblox/tools/export-levels.ts`), never edit it.
- `bun roblox/tools/studio.ts sync --full` before a play test after any restart;
  `bun roblox/tools/playtest.ts <MapId>` starts one without clicks.
- Every wait on Studio is bounded and fails fast on script errors.
- Studio draws nothing while the display sleeps; never keep the Mac awake or change its
  lock settings on your own. Ask the user.
- Judge anything that moves from full-frame-rate video beside the web game, not stills.
- Lint with `selene src` and `stylua --check src tests`, test with `lune run tests/run.luau`
  (from `roblox/`).
- Never print, copy or commit an API key; tools read them from files in the home
  directory.
