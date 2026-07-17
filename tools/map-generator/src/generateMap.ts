import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { PNG } from "pngjs";
import { buildLandComponentIds, writeRobloxMapData } from "./robloxExport.js";
import {
  MAGNITUDE_MASK,
  MAGNITUDE_SHIFT,
  MapManifest,
  ProcessedMap,
  SHORELINE_BIT,
  SPAWNABLE_BIT,
  TERRAIN_MASK,
  TERRAIN_TYPE_NAMES,
  TerrainCell,
  TerrainOutput,
  TerrainType,
  TerrainTypeCounts,
  isLandTerrain,
  packTerrainCell,
} from "./types.js";

const FORMAT_VERSION = 1 as const;
const DIRECTIONS = [
  [-1, 0],
  [1, 0],
  [0, -1],
  [0, 1],
] as const;

const PREVIEW_COLORS: Record<string, readonly [number, number, number, number]> = {
  water: [55, 106, 145, 255],
  shorelineWater: [101, 157, 193, 255],
  plains: [190, 220, 138, 255],
  highland: [220, 203, 158, 255],
  mountain: [241, 241, 235, 255],
  shorelineLand: [204, 203, 158, 255],
  impassable: [10, 14, 18, 255],
};

export interface GenerateMapOptions {
  projectRoot: string;
  mapId: string;
}

function clamp(value: number, minimum: number, maximum: number): number {
  return Math.min(maximum, Math.max(minimum, value));
}

export function classifyPixel(red: number, green: number, blue: number, alpha: number): TerrainCell {
  const isDarkBlueOcean = red <= 16 && green <= 32 && blue >= 70 && blue <= 140;
  if (alpha < 20 || blue === 106 || isDarkBlueOcean) {
    return { terrain: TerrainType.Water, magnitude: 0, spawnable: false, shoreline: false };
  }

  if (red === 0 && green === 0 && blue === 0 && alpha >= 20) {
    return { terrain: TerrainType.Impassable, magnitude: 31, spawnable: false, shoreline: false };
  }

  const magnitude = Math.ceil((clamp(blue, 140, 200) - 140) / 2);
  const terrain =
    blue < 159
      ? TerrainType.Plains
      : blue < 179
        ? TerrainType.Highland
        : TerrainType.Mountain;

  return { terrain, magnitude, spawnable: true, shoreline: false };
}

function addShorelines(cells: TerrainCell[], width: number, height: number): void {
  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      const cell = cells[y * width + x];
      if (cell === undefined || cell.terrain === TerrainType.Impassable) {
        continue;
      }

      const cellIsLand = isLandTerrain(cell.terrain);
      const cellIsWater = cell.terrain === TerrainType.Water;

      for (const [offsetX, offsetY] of DIRECTIONS) {
        const neighborX = x + offsetX;
        const neighborY = y + offsetY;
        if (neighborX < 0 || neighborX >= width || neighborY < 0 || neighborY >= height) {
          continue;
        }

        const neighbor = cells[neighborY * width + neighborX];
        if (neighbor === undefined) {
          continue;
        }

        const neighborIsLand = isLandTerrain(neighbor.terrain);
        const neighborIsWater = neighbor.terrain === TerrainType.Water;
        if ((cellIsLand && neighborIsWater) || (cellIsWater && neighborIsLand)) {
          cell.shoreline = true;
          break;
        }
      }
    }
  }
}

function previewColor(cell: TerrainCell): readonly [number, number, number, number] {
  if (cell.shoreline) {
    return cell.terrain === TerrainType.Water
      ? PREVIEW_COLORS.shorelineWater!
      : PREVIEW_COLORS.shorelineLand!;
  }

  switch (cell.terrain) {
    case TerrainType.Water:
      return PREVIEW_COLORS.water!;
    case TerrainType.Plains:
      return PREVIEW_COLORS.plains!;
    case TerrainType.Highland:
      return PREVIEW_COLORS.highland!;
    case TerrainType.Mountain:
      return PREVIEW_COLORS.mountain!;
    case TerrainType.Impassable:
      return PREVIEW_COLORS.impassable!;
  }
}

function createDebugPreview(cells: TerrainCell[], width: number, height: number): Buffer {
  const preview = new PNG({ width, height });

  for (let index = 0; index < cells.length; index += 1) {
    const cell = cells[index];
    if (cell === undefined) {
      throw new Error(`Missing terrain cell at index ${index}`);
    }
    const color = previewColor(cell);
    const byteIndex = index * 4;
    preview.data[byteIndex] = color[0];
    preview.data[byteIndex + 1] = color[1];
    preview.data[byteIndex + 2] = color[2];
    preview.data[byteIndex + 3] = color[3];
  }

  return PNG.sync.write(preview);
}

function createNormalizedMapImage(source: PNG, width: number, height: number): Buffer {
  const normalized = new PNG({ width, height });
  const rowByteLength = width * 4;

  for (let y = 0; y < height; y += 1) {
    const sourceRowStart = y * source.width * 4;
    const outputRowStart = y * rowByteLength;
    source.data.copy(
      normalized.data,
      outputRowStart,
      sourceRowStart,
      sourceRowStart + rowByteLength,
    );
  }

  return PNG.sync.write(normalized);
}

function validateOutput(manifest: MapManifest, cells: TerrainCell[]): void {
  const expectedCells = manifest.width * manifest.height;
  const countedCells = manifest.landTiles + manifest.waterTiles + manifest.impassableTiles;
  const countedLand =
    manifest.terrainTypeCounts.plains +
    manifest.terrainTypeCounts.highland +
    manifest.terrainTypeCounts.mountain;

  if (cells.length !== expectedCells || countedCells !== expectedCells) {
    throw new Error(`Terrain count mismatch: expected ${expectedCells}, got ${cells.length}/${countedCells}`);
  }
  if (manifest.landTiles !== countedLand) {
    throw new Error(`Land count mismatch: expected ${manifest.landTiles}, got ${countedLand}`);
  }
}

export function processMapImage(mapId: string, sourcePng: Buffer): ProcessedMap {
  const decoded = PNG.sync.read(sourcePng);
  const sourceWidth = decoded.width;
  const sourceHeight = decoded.height;
  const width = sourceWidth - (sourceWidth % 4);
  const height = sourceHeight - (sourceHeight % 4);

  if (width === 0 || height === 0) {
    throw new Error(`PNG must normalize to at least 4x4 pixels; received ${sourceWidth}x${sourceHeight}`);
  }

  const cells: TerrainCell[] = new Array(width * height);
  const counts: TerrainTypeCounts = {
    water: 0,
    plains: 0,
    highland: 0,
    mountain: 0,
    impassable: 0,
  };

  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      // The decoded PNG retains its original stride even when the output is cropped.
      const sourceByteIndex = (y * sourceWidth + x) * 4;
      const cell = classifyPixel(
        decoded.data[sourceByteIndex]!,
        decoded.data[sourceByteIndex + 1]!,
        decoded.data[sourceByteIndex + 2]!,
        decoded.data[sourceByteIndex + 3]!,
      );
      cells[y * width + x] = cell;
      counts[TERRAIN_TYPE_NAMES[cell.terrain]] += 1;
    }
  }

  addShorelines(cells, width, height);

  const packedCells = cells.map(packTerrainCell);
  const landComponents = buildLandComponentIds(packedCells, width, height);
  const landTiles = counts.plains + counts.highland + counts.mountain;
  const manifest: MapManifest = {
    formatVersion: FORMAT_VERSION,
    mapId,
    sourceWidth,
    sourceHeight,
    width,
    height,
    croppedRight: sourceWidth - width,
    croppedBottom: sourceHeight - height,
    sourceImageSha256: createHash("sha256").update(sourcePng).digest("hex"),
    landTiles,
    waterTiles: counts.water,
    impassableTiles: counts.impassable,
    landComponentCount: landComponents.count,
    terrainTypeCounts: counts,
  };

  validateOutput(manifest, cells);

  const terrain: TerrainOutput = {
    formatVersion: FORMAT_VERSION,
    width,
    height,
    encoding: "terrain-v1",
    legend: {
      terrainMask: TERRAIN_MASK,
      magnitudeShift: MAGNITUDE_SHIFT,
      magnitudeMask: MAGNITUDE_MASK,
      spawnableBit: SPAWNABLE_BIT,
      shorelineBit: SHORELINE_BIT,
      terrainTypes: TERRAIN_TYPE_NAMES,
    },
    cells: packedCells,
  };

  return {
    manifest,
    terrain,
    previewPng: createDebugPreview(cells, width, height),
    mapImagePng: createNormalizedMapImage(decoded, width, height),
  };
}

export async function generateMap(options: GenerateMapOptions): Promise<ProcessedMap> {
  if (!/^[a-z0-9][a-z0-9_-]*$/i.test(options.mapId)) {
    throw new Error(`Invalid map id: ${options.mapId}`);
  }

  const sourcePath = path.join(options.projectRoot, "assets", "maps", options.mapId, "image.png");
  const outputDirectory = path.join(options.projectRoot, "generated", "maps", options.mapId);
  const sourcePng = await readFile(sourcePath);
  const result = processMapImage(options.mapId, sourcePng);

  await mkdir(outputDirectory, { recursive: true });
  await Promise.all([
    writeFile(path.join(outputDirectory, "manifest.json"), `${JSON.stringify(result.manifest, null, 2)}\n`),
    writeFile(path.join(outputDirectory, "terrain.json"), `${JSON.stringify(result.terrain)}\n`),
    writeFile(path.join(outputDirectory, "debug-preview.png"), result.previewPng),
    writeFile(path.join(outputDirectory, "map-image.png"), result.mapImagePng),
  ]);

  await writeRobloxMapData({
    projectRoot: options.projectRoot,
    mapName: options.mapId[0]!.toUpperCase() + options.mapId.slice(1),
    manifest: result.manifest,
    terrain: result.terrain,
  });

  return result;
}
