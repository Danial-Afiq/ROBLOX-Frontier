import path from "node:path";
import { generateMap } from "./generateMap.js";

const mapId = process.argv[2] ?? "world";
const projectRoot = path.resolve(process.cwd());

try {
  const result = await generateMap({ projectRoot, mapId });
  const manifest = result.manifest;
  console.log(
    `Generated ${manifest.mapId}: ${manifest.width}x${manifest.height}, ` +
      `${manifest.landTiles} land, ${manifest.waterTiles} water, ` +
      `${manifest.impassableTiles} impassable`,
  );
} catch (error) {
  console.error(error instanceof Error ? error.message : error);
  process.exitCode = 1;
}

