// A self-contained icon keeps the existing hashed favicon URL on every page.
import { writeFile } from "node:fs/promises";
import { gameIcon } from "./game-icon.mjs";

const icon = await gameIcon(64);
const pixels = icon.toBuffer("image/png").toString("base64");
const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
<title>Sloppy Tanks — blue Bruiser</title>
<image width="64" height="64" href="data:image/png;base64,${pixels}"/>
</svg>
`;
await writeFile(new URL("../public/favicon.svg", import.meta.url), svg);
