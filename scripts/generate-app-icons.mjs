// The web bookmark keeps its gold ribbon so it reads apart from the installed game.
import { writeFile } from "node:fs/promises";
import { gameIcon } from "./game-icon.mjs";
import { generateDesktopIcon } from "./generate-desktop-icon.mjs";
import "./generate-favicon.ts";

const ICONS = [
  { file: "apple-touch-icon.png", size: 180, bookmark: true },
  { file: "web-icon-192.png", size: 192, bookmark: true },
  { file: "web-icon-512.png", size: 512, bookmark: true },
  { file: "icon-192.png", size: 192, bookmark: false },
  { file: "icon-512.png", size: 512, bookmark: false },
];

for (const { file, size, bookmark } of ICONS) {
  const icon = await gameIcon(size);
  if (bookmark) {
    const context = icon.getContext("2d");
    context.scale(size / 100, size / 100);
    const gradient = context.createLinearGradient(0, 0, 0, 27);
    gradient.addColorStop(0, "#ffe58a");
    gradient.addColorStop(0.35, "#ffcf38");
    gradient.addColorStop(1, "#ff9d1c");
    context.fillStyle = gradient;
    context.strokeStyle = "#0d1b2a";
    context.lineWidth = 2.2;
    context.lineJoin = "round";
    context.beginPath();
    context.moveTo(69, -3);
    context.lineTo(86, -3);
    context.lineTo(86, 27);
    context.lineTo(77.5, 21);
    context.lineTo(69, 27);
    context.closePath();
    context.fill();
    context.stroke();
  }
  await writeFile(new URL(`../public/icons/${file}`, import.meta.url), icon.toBuffer("image/png"));
}
await generateDesktopIcon();
