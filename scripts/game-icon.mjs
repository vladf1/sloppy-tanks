import { createCanvas, loadImage } from "@napi-rs/canvas";
import { fileURLToPath } from "node:url";

const master = loadImage(fileURLToPath(new URL("../assets/game-icon.png", import.meta.url)));

// Gradual reductions preserve fine detail on the small icons.
export async function gameIcon(size) {
  let image = await master;
  if (image.width !== image.height || image.width < size)
    throw new Error("Invalid game icon master");
  let canvas;
  do {
    const side = Math.max(size, Math.ceil(image.width / 2));
    canvas = createCanvas(side, side);
    const context = canvas.getContext("2d");
    context.imageSmoothingQuality = "high";
    context.drawImage(image, 0, 0, side, side);
    image = canvas;
  } while (image.width > size);
  return canvas;
}
