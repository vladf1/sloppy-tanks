// Records the web game for a side-by-side with the Roblox port: headless Chrome on the
// live site's automation hook, Pine Village, the player's tank parked in front of the
// cottage at (-45, -39) firing rockets at it, every frame Chrome draws (about 60 fps)
// saved as a JPEG with its timestamp.
//
//   bun roblox/tools/video/web-record.mjs <outDir> [rockets=6] [seconds=14] [aimX=350] [aimY=170]
//
// Writes <outDir>/fNNNNN.jpg, frames.txt ("<epoch seconds> <file>" per frame) and
// meta.json ({ t0, shots }: shots are seconds after t0 when each rocket was fired). The
// aim point is in CSS pixels of the 1000x680 page: (350, 170) brings the cottage down;
// its middle (437, 165) left it standing. Line the clip up with a Roblox one on the
// first rocket's hit, t0 + shots[0] + 0.25 (its flight).
import { mkdirSync, writeFileSync } from "node:fs";
import { launchChrome } from "../../../scripts/browser-helpers.mjs";

const [out, rocketsArg, secondsArg, aimXArg, aimYArg] = process.argv.slice(2);
if (!out) {
  console.error("usage: web-record.mjs <outDir> [rockets] [seconds] [aimX] [aimY]");
  process.exit(2);
}
const rockets = Number(rocketsArg ?? 6);
const seconds = Number(secondsArg ?? 14);
const aim = { x: Number(aimXArg ?? 350), y: Number(aimYArg ?? 170) };
const ROCKET_GAP_MS = 1100;
mkdirSync(out, { recursive: true });
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const deadline = setTimeout(() => {
  console.error("FAILED: no recording within 4 minutes");
  process.exit(3);
}, 240_000);

const browser = await launchChrome({ args: ["--enable-unsafe-webgpu"] });
const context = await browser.newContext({ viewport: { width: 1000, height: 680 } });
const page = await context.newPage();
page.on("pageerror", (error) => console.log("pageerror", error.message));
await page.goto("https://sloppytanks.com/?automation&seed=7");
const until = async (what, test, ms = 60_000) => {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    if (await page.evaluate(test).catch(() => false)) return;
    await sleep(400);
  }
  throw new Error(`no ${what}`);
};
await until("automation hook", () => !!window.sloppyShell?.widgets);
await until("Pine Village", () => sloppyShell.widgets().some((w) => w.label === "Pine Village"));
const card = await page.evaluate(() => sloppyShell.widgets().find((w) => w.label === "Pine Village"));
await page.mouse.click(card.x + card.width / 2, card.y + card.height / 2);
await until("GO", () => sloppyShell.widgets().some((w) => w.label === "GO!" && w.enabled));
await page.evaluate(() => sloppyShell.debug("start"));
await sleep(4000);
await page.evaluate(async () => {
  // Calm holds the bots still; giveAmmo stocks the rockets.
  await sloppyShell.debug("calm", true);
  await sloppyShell.debug("place", -42, -30, 180);
  await sloppyShell.debug("giveAmmo", 20);
});
await sleep(1500);
await page.mouse.move(aim.x, aim.y);
await page.keyboard.press("3");
await sleep(500);
// With calm on, shells do not hurt cover.
await page.evaluate(() => sloppyShell.debug("calm", false));

const cdp = await context.newCDPSession(page);
const frames = [];
cdp.on("Page.screencastFrame", async ({ data, metadata, sessionId }) => {
  const name = `f${String(frames.length).padStart(5, "0")}.jpg`;
  writeFileSync(`${out}/${name}`, Buffer.from(data, "base64"));
  frames.push(`${metadata.timestamp} ${name}`);
  await cdp.send("Page.screencastFrameAck", { sessionId }).catch(() => {});
});
await cdp.send("Page.startScreencast", { format: "jpeg", quality: 88, everyNthFrame: 1 });
const t0 = Date.now() / 1000;
await sleep(1000);
const shots = [];
for (let i = 0; i < rockets; i++) {
  shots.push(Date.now() / 1000 - t0);
  await page.mouse.down();
  await sleep(80);
  await page.mouse.up();
  await sleep(ROCKET_GAP_MS);
}
await sleep(Math.max(0, seconds * 1000 - (Date.now() / 1000 - t0) * 1000));
await cdp.send("Page.stopScreencast");
writeFileSync(`${out}/frames.txt`, frames.join("\n") + "\n");
writeFileSync(`${out}/meta.json`, JSON.stringify({ t0, shots }));
console.log(`frames ${frames.length}, first hit at ${(t0 + shots[0] + 0.25).toFixed(3)}`);
clearTimeout(deadline);
await browser.close();
