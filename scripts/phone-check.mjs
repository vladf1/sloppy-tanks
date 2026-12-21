// The phone edition in headless Chrome as a phone (a 393×852 screen, a coarse pointer,
// three device pixels a point), held upright and sideways: Battle Setup offers only the
// tank, the map, the format, the difficulty (Easy until stepped) and the tabs, every
// choice on screen and taken by a tap; GO plays with the overhead camera out at 40 m (52
// upright), the top row's zoom keys, the ammo key loading the next round under a driving
// thumb and the mine button beside it, the drive stick and a finger on the arena firing
// at once; the top row's pause, END BATTLE, the battle report and BATTLE SETUP. `?phone`
// asks for the edition on a desktop page too. Real multi-touch through CDP touch events
// (`fingers`).
import assert from "node:assert/strict";
import { mkdirSync } from "node:fs";
import {
  clickWidget,
  collectErrors,
  fingers,
  findWidget,
  launchChrome,
  nextFrame,
  openShell,
  tapWidget,
  untilState,
  untilWidget,
} from "./browser-helpers.mjs";

const out = "artifacts/performance/phone-check";
mkdirSync(out, { recursive: true });
const browser = await launchChrome();
const errors = [];
const SCREEN = { width: 393, height: 852 };
/** Everything the phone's Battle Setup offers, besides its difficulty key. */
const SETUP = [
  "SINGLE PLAYER",
  "MULTIPLAYER",
  "SKIPPER",
  "BRUISER",
  "BIG RIG",
  "Pine Village",
  "Harbor Havoc",
  "Dusty Dig",
  "Neighborhood",
  "Team Battle",
  "Solo Assault",
  "GO!",
];
/** The phone's own camera distance (`PHONE_ZOOM`; upright the farthest, 52) and the
 * zoom keys' step. */
const PHONE_ZOOM = 40;
const PHONE_UPRIGHT_ZOOM = 52;
const ZOOM_STEP = 2;
const middle = (area) => [area.x + area.width / 2, area.y + area.height / 2];
const shots = (debug) => debug.combatRecord.shots;
const distance = (a, b) => Math.hypot(a.human.x - b.human.x, a.human.z - b.human.z);
const debug = async (page) => (await nextFrame(page, ["debug"])).extras.debug;
const settled = async (page, ms) => {
  await page.waitForTimeout(ms);
  return debug(page);
};
const widgets = (page) => page.evaluate(() => window.sloppyShell.widgets());

async function checkPhoneButtons(page, viewport, labels) {
  for (const label of labels) {
    const button = await untilWidget(page, label);
    assert.ok(Math.min(button.width, button.height) >= 44, `${label} has a thumb-sized target`);
    assert.ok(
      button.x >= 0 &&
        button.y >= 0 &&
        button.x + button.width <= viewport.width + 0.5 &&
        button.y + button.height <= viewport.height + 0.5,
      `${label} fits the phone`,
    );
  }
}

/** Battle Setup shows exactly the phone's choices, each inside `viewport`. */
async function phoneSetup(page, viewport, what, difficulty = "Easy") {
  const offered = [...SETUP, `Difficulty: ${difficulty}`];
  await untilState(page, (state) => state.ready, { what: `${what}: the arena ready` });
  // A sheet that has just opened lists its widgets a frame later.
  let shown = await widgets(page);
  for (let frame = 0; frame < 30 && shown.length < offered.length; frame += 1) {
    await nextFrame(page);
    shown = await widgets(page);
  }
  assert.deepEqual(
    shown.map((widget) => widget.label).sort(),
    offered.sort(),
    `${what}: Battle Setup's choices`,
  );
  for (const widget of shown) {
    const inside =
      widget.x >= 0 &&
      widget.y >= 0 &&
      widget.x + widget.width <= viewport.width + 0.5 &&
      widget.y + widget.height <= viewport.height + 0.5;
    assert.ok(inside, `${what}: ${widget.label} on screen: ${JSON.stringify(widget)}`);
  }
}

/** One phone held `viewport`'s way up, from Battle Setup to the report and back. */
async function playPhone(name, viewport, [tank, tankKind], [map, mapId]) {
  const context = await browser.newContext({
    viewport,
    screen: SCREEN,
    deviceScaleFactor: 3,
    hasTouch: true,
    isMobile: true,
  });
  const page = await context.newPage();
  collectErrors(page, errors, { consoleErrors: true, prefix: `[${name}] ` });
  const shot = (step) => page.screenshot({ path: `${out}/${name}-${step}.png` });
  const zoom = viewport.height > viewport.width ? PHONE_UPRIGHT_ZOOM : PHONE_ZOOM;
  await openShell(page);
  const touch = await fingers(page);
  await phoneSetup(page, viewport, name);
  let state = await nextFrame(page, ["debug"]);
  assert.equal(state.touchScreen, true, `${name}: a phone plays by touch`);
  assert.equal(state.extras.debug.difficulty, "easy", `${name}: a phone's bots start Easy`);
  await shot("setup");

  // Every choice takes a tap.
  await tapWidget(page, touch, tank);
  await tapWidget(page, touch, map);
  await tapWidget(page, touch, "Solo Assault");
  await untilState(
    page,
    (state) =>
      state.prefs.tank === tankKind && state.prefs.map === mapId && state.prefs.gameMode === "solo",
    { what: `${name}: the tapped choices` },
  );
  await tapWidget(page, touch, "Team Battle");
  // The difficulty key steps Easy to Normal.
  await tapWidget(page, touch, "Difficulty: Easy");
  await untilState(
    page,
    (state) =>
      state.prefs.gameMode === "team" && state.prefs.phoneDifficulty === "normal" && state.ready,
    { timeout: 60000, what: `${name}: Team Battle on the chosen arena with Normal bots` },
  );
  await phoneSetup(page, viewport, `${name} after the choices`, "Normal");

  // GO: the phone's camera, the top row's keys and the right thumb's two.
  await tapWidget(page, touch, "GO!");
  state = await untilState(page, (state) => state.inRound && state.touchControls, {
    extras: ["debug"],
    what: `${name}: the round's touch controls`,
  });
  assert.equal(state.extras.debug.mapMode, mapId, `${name}: the chosen arena`);
  assert.equal(state.extras.debug.human.kind, tankKind, `${name}: the chosen tank`);
  assert.equal(state.extras.debug.difficulty, "normal", `${name}: the chosen difficulty`);
  assert.equal(state.extras.debug.view.zoom, zoom, `${name}: the phone's camera`);
  const layout = state.touchLayout;
  assert.ok(layout.mine, `${name}: a phone's mine button`);
  // An egui area lists its widgets from its second frame on.
  await page.waitForTimeout(500);
  const labels = (await widgets(page)).map((widget) => widget.label).sort();
  assert.deepEqual(
    labels,
    ["Next ammo", "Pause", "Switch view"],
    `${name}: the top row's buttons and the ammo key`,
  );
  await shot("round");

  // Even with Standard alone the key explains how to get more rounds, without firing.
  assert.ok(layout.ammo, `${name}: a phone's ammo key`);
  const loaded = async () =>
    (await nextFrame(page, ["hud"])).extras.hud.human.ammo.find((slot) => slot.selected).weapon;
  const shotsBefore = shots(await debug(page));
  await tapWidget(page, touch, "Next ammo");
  assert.equal(await loaded(), "standard", `${name}: the hint leaves Standard loaded`);
  assert.equal(shots(await debug(page)), shotsBefore, `${name}: the ammo tap stays off the field`);
  await shot("ammo-hint");

  // With crates' rounds aboard a tap loads the next one, while a thumb drives.
  await page.evaluate(() => window.sloppyShell.debug("giveAmmo", 3));
  const first = await loaded();
  const drive = middle(layout.stick);
  await touch.start(5, ...drive);
  await touch.move(5, drive[0] + 40, drive[1]);
  await touch.tap(6, ...layout.ammo);
  await untilState(
    page,
    (state) =>
      state.extras.hud.human.ammo.find((slot) => slot.selected).weapon !== first &&
      state.stickPush !== null,
    { extras: ["hud"], what: `${name}: the ammo key loads the next round under a driving thumb` },
  );
  await shot("ammo");
  await touch.end(5);

  // The mine button beside it drops a mine and shows its cooldown.
  await touch.tap(7, ...layout.mine);
  await untilState(page, (state) => state.extras.debug.human.mineCooldown > 0, {
    extras: ["debug"],
    what: `${name}: the mine button drops a mine`,
  });
  await page.waitForTimeout(300);
  await shot("mine");

  // The top row's zoom keys step the camera in and out again.
  await touch.tap(1, ...middle(layout.zoomIn));
  await untilState(page, (state) => state.extras.debug.view.zoom === zoom - ZOOM_STEP, {
    extras: ["debug"],
    what: `${name}: the zoom-in key`,
  });
  await touch.tap(2, ...middle(layout.zoomOut));
  await untilState(page, (state) => state.extras.debug.view.zoom === zoom, {
    extras: ["debug"],
    what: `${name}: the zoom-out key`,
  });

  // A thumb drives; a finger on the arena fires while the thumb drives back.
  const stick = middle(layout.stick);
  let before = await debug(page);
  await touch.start(3, ...stick);
  await touch.move(3, stick[0], stick[1] - 50);
  let now = await settled(page, 800);
  assert.ok(distance(before, now) > 1, `${name}: the stick drives`);
  before = now;
  const arena = [viewport.width * 0.7, viewport.height * 0.4];
  await touch.start(4, ...arena);
  await touch.move(3, stick[0], stick[1] + 50);
  now = await settled(page, 1000);
  assert.ok(shots(now) > shots(before), `${name}: the arena finger fires`);
  assert.ok(distance(before, now) > 1, `${name}: the stick drives under a second finger`);
  await shot("drive-and-fire");
  await touch.end(4);
  await touch.end(3);
  state = await nextFrame(page);
  assert.deepEqual([state.stickPush, state.arenaFinger], [null, false], `${name}: both lifted`);

  // The top row's pause, END BATTLE, the battle report and BATTLE SETUP.
  await tapWidget(page, touch, "Pause");
  await untilState(page, (state) => state.phase === "paused", { what: `${name}: the pause` });
  const actions = ["Close", "END BATTLE", "RESUME", "SETTINGS"];
  await checkPhoneButtons(page, viewport, actions);
  await shot("pause");
  if (viewport.width < viewport.height) {
    const wideClose = await untilWidget(page, "Close");
    const narrow = { width: 320, height: 568 };
    await page.setViewportSize(narrow);
    await untilState(
      page,
      async (s) =>
        s.phase === "paused" &&
        (await widgets(page)).some((w) => w.label === "Close" && w.x + w.width <= narrow.width),
      { what: "Team pause on a 320-point phone" },
    );
    await nextFrame(page);
    await checkPhoneButtons(page, narrow, [...actions, "Controls"]);
    await shot("team-pause-narrow");
    await page.setViewportSize(viewport);
    await untilState(
      page,
      async () => {
        const close = await findWidget(page, "Close");
        return close && Math.abs(close.x - wideClose.x) < 1;
      },
      { what: "the Team pause returns to its original width" },
    );
    await nextFrame(page);
  }
  await tapWidget(page, touch, "Controls");
  await checkPhoneButtons(page, viewport, [...actions, "Battle stats"]);
  await shot("controls");
  await tapWidget(page, touch, "Battle stats");
  await tapWidget(page, touch, "END BATTLE");
  await untilState(page, (state) => state.phase === "results", { what: `${name}: the report` });
  await page.waitForTimeout(800);
  await checkPhoneButtons(page, viewport, ["PLAY AGAIN", "BATTLE SETUP"]);
  await shot("report");
  await tapWidget(page, touch, "BATTLE SETUP");
  await untilState(page, (state) => !state.inRound, { what: `${name}: Battle Setup again` });
  await phoneSetup(page, viewport, `${name} back from the report`, "Normal");
  // A short or narrow Solo pause still fits all actions. Ending requires
  // a separate tap away from END BATTLE, and Resume preserves the run.
  await tapWidget(page, touch, "Solo Assault");
  await untilState(page, (s) => s.prefs.gameMode === "solo" && s.ready, { what: "Solo ready" });
  await page.evaluate((mapName) => {
    localStorage.setItem(
      `sloppy-records-v1:solo:${mapName.toUpperCase()}:normal`,
      JSON.stringify({ longestLife: 94, kills: 8 }),
    );
  }, map);
  await tapWidget(page, touch, "GO!");
  await untilState(page, (s) => s.inRound && s.touchControls, { what: "Solo controls" });
  await tapWidget(page, touch, "Pause");
  await untilWidget(page, "END BATTLE");
  const small =
    viewport.width < viewport.height ? { width: 320, height: 568 } : { width: 568, height: 320 };
  await page.setViewportSize(small);
  await untilState(
    page,
    async (s) =>
      s.phase === "paused" &&
      (await widgets(page)).some(
        (w) => w.label === "Close" && w.x + w.width <= small.width && w.y < small.height / 4,
      ),
    { what: "paused after resize" },
  );
  await nextFrame(page);
  await checkPhoneButtons(page, small, actions);
  await shot("solo-pause");
  const end = await untilWidget(page, "END BATTLE");
  await tapWidget(page, touch, "END BATTLE");
  await checkPhoneButtons(page, small, ["RESUME", "END RUN"]);
  const confirm = await untilWidget(page, "END RUN");
  assert.ok(end.x + end.width / 2 < confirm.x, "a repeat tap cannot end the run");
  await shot("confirm");
  await tapWidget(page, touch, "RESUME");
  await untilState(page, (s) => s.phase === "playing", { what: "same run resumed" });
  await tapWidget(page, touch, "Pause");
  await tapWidget(page, touch, "END BATTLE");
  await tapWidget(page, touch, "END RUN");
  await untilState(page, (s) => s.phase === "results", { what: "Solo ended with confirmation" });
  await page.waitForTimeout(800);
  await checkPhoneButtons(page, small, ["PLAY AGAIN", "BATTLE SETUP"]);
  const tiles = (await nextFrame(page, ["hud"])).extras.hud.recap.report.tiles;
  assert.equal(tiles.find((t) => t.label === "Longest life").footer, "BEST 1:34");
  assert.equal(tiles.find((t) => t.label === "Kills").footer, "BEST 8");
  await shot("solo-report");
  await tapWidget(page, touch, "PLAY AGAIN");
  await untilState(page, (s) => s.phase === "playing" && s.touchControls, { what: "Solo replay" });
  await untilWidget(page, "Switch view");
  await tapWidget(page, touch, "Switch view");
  await untilState(page, (s) => s.firstPerson && s.extras.debug.view.inFirstPerson, {
    extras: ["debug"],
    what: `${name}: Cockpit on replay`,
  });
  await shot("cockpit");
  const cockpit = await nextFrame(page, ["debug"]);
  const [x, y] = middle(cockpit.touchLayout.fire);
  const yaw = cockpit.extras.debug.view.firstPerson.yaw;
  await touch.start(8, x, y);
  await touch.move(8, x + 48, y);
  await untilState(
    page,
    (s) => {
      const delta = s.extras.debug.view.firstPerson.yaw - yaw;
      return Math.atan2(Math.sin(delta), Math.cos(delta)) < -0.08;
    },
    { extras: ["debug"], what: `${name}: steering right while firing in Cockpit` },
  );
  await touch.end(8);
  await tapWidget(page, touch, "Pause");
  await tapWidget(page, touch, "Controls");
  await checkPhoneButtons(page, small, [...actions, "Battle stats"]);
  await shot("cockpit-help");
  await tapWidget(page, touch, "RESUME");
  await untilState(page, (s) => s.phase === "playing" && s.firstPerson, {
    what: "resume in Cockpit",
  });
  assert.equal((await nextFrame(page)).error, null, `${name}: renderer errors`);
  await context.close();
}

try {
  await playPhone("upright", SCREEN, ["BIG RIG", "heavy"], ["Harbor Havoc", "harbor"]);
  await playPhone(
    "sideways",
    { width: SCREEN.height, height: SCREEN.width },
    ["SKIPPER", "scout"],
    ["Dusty Dig", "quarry"],
  );

  // `?phone` gives a desktop page the phone edition.
  {
    const viewport = { width: 1280, height: 800 };
    const context = await browser.newContext({ viewport, screen: viewport, deviceScaleFactor: 1 });
    const page = await context.newPage();
    collectErrors(page, errors, { consoleErrors: true, prefix: "[?phone] " });
    await openShell(page, "phone");
    await phoneSetup(page, viewport, "?phone");
    assert.equal((await nextFrame(page)).touchScreen, true, "?phone plays by touch");
    await page.screenshot({ path: `${out}/forced-setup.png` });
    await clickWidget(page, "GO!");
    const state = await untilState(page, (state) => state.inRound && state.touchControls, {
      what: "?phone: the round",
    });
    assert.ok(state.touchLayout.ammo && state.touchLayout.mine, "?phone: the phone's controls");
    await page.screenshot({ path: `${out}/forced-round.png` });
    await context.close();
  }

  assert.deepEqual(errors, []);
  console.log(
    "phone-check: upright, sideways and ?phone Battle Setup, play, pause and report passed",
  );
} finally {
  await browser.close();
}
