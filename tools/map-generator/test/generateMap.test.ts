import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { PNG } from "pngjs";
import { afterEach, describe, expect, it } from "vitest";
import { classifyPixel, generateMap, processMapImage } from "../src/generateMap.js";
import {
  SHORELINE_BIT,
  SPAWNABLE_BIT,
  TerrainCell,
  TerrainType,
  packTerrainCell,
  unpackTerrainCell,
} from "../src/types.js";

type Rgba = readonly [number, number, number, number];

const tempDirectories: string[] = [];

afterEach(async () => {
  await Promise.all(tempDirectories.splice(0).map((directory) => rm(directory, { recursive: true, force: true })));
});

function makePng(
  width: number,
  height: number,
  pixelAt: (x: number, y: number) => Rgba = () => [20, 20, 140, 255],
): Buffer {
  const png = new PNG({ width, height });

  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      const [red, green, blue, alpha] = pixelAt(x, y);
      const byteIndex = (y * width + x) * 4;
      png.data[byteIndex] = red;
      png.data[byteIndex + 1] = green;
      png.data[byteIndex + 2] = blue;
      png.data[byteIndex + 3] = alpha;
    }
  }

  return PNG.sync.write(png);
}

function terrainTypes(packedCells: number[]): TerrainType[] {
  return packedCells.map((packed) => unpackTerrainCell(packed).terrain);
}

describe("pixel classification", () => {
  it("uses the alpha 20 boundary and gives transparent water precedence over black", () => {
    expect(classifyPixel(20, 20, 140, 19)).toMatchObject({ terrain: TerrainType.Water, spawnable: false });
    expect(classifyPixel(20, 20, 140, 20)).toMatchObject({ terrain: TerrainType.Plains, spawnable: true });
    expect(classifyPixel(0, 0, 0, 19)).toMatchObject({ terrain: TerrainType.Water, magnitude: 0 });
    expect(classifyPixel(0, 0, 0, 20)).toMatchObject({
      terrain: TerrainType.Impassable,
      magnitude: 31,
      spawnable: false,
    });
  });

  it("treats only blue 106 as keyed water", () => {
    expect(classifyPixel(20, 20, 105, 255).terrain).toBe(TerrainType.Plains);
    expect(classifyPixel(20, 20, 106, 255).terrain).toBe(TerrainType.Water);
    expect(classifyPixel(20, 20, 107, 255).terrain).toBe(TerrainType.Plains);
  });

  it("recognizes the current map's dark-blue ocean gradient without consuming land colors", () => {
    expect(classifyPixel(1, 7, 100, 255)).toMatchObject({ terrain: TerrainType.Water, spawnable: false });
    expect(classifyPixel(1, 8, 111, 255)).toMatchObject({ terrain: TerrainType.Water, spawnable: false });
    expect(classifyPixel(17, 7, 100, 255).terrain).toBe(TerrainType.Plains);
    expect(classifyPixel(1, 33, 100, 255).terrain).toBe(TerrainType.Plains);
    expect(classifyPixel(178, 200, 135, 255).terrain).toBe(TerrainType.Plains);
  });

  it.each([
    [0, TerrainType.Plains, 0],
    [139, TerrainType.Plains, 0],
    [140, TerrainType.Plains, 0],
    [158, TerrainType.Plains, 9],
    [159, TerrainType.Highland, 10],
    [178, TerrainType.Highland, 19],
    [179, TerrainType.Mountain, 20],
    [200, TerrainType.Mountain, 30],
    [201, TerrainType.Mountain, 30],
    [255, TerrainType.Mountain, 30],
  ])("classifies blue %i as terrain %i with final magnitude %i", (blue, terrain, magnitude) => {
    const cell = classifyPixel(20, 20, blue, 255);
    expect(cell).toMatchObject({ terrain, magnitude, spawnable: true });
    expect(Number.isInteger(cell.magnitude)).toBe(true);
    expect(cell.magnitude).toBeGreaterThanOrEqual(0);
    expect(cell.magnitude).toBeLessThanOrEqual(31);
  });
});

describe("terrain processing", () => {
  it("writes cells in exact row-major order", () => {
    const pixels: Rgba[] = [
      [20, 20, 106, 255],
      [20, 20, 140, 255],
      [20, 20, 159, 255],
      [20, 20, 179, 255],
    ];
    const source = makePng(4, 4, (x, y) => (y === 0 ? pixels[x]! : [0, 0, 0, 20]));
    const result = processMapImage("ordering", source);

    expect(terrainTypes(result.terrain.cells).slice(0, 8)).toEqual([
      TerrainType.Water,
      TerrainType.Plains,
      TerrainType.Highland,
      TerrainType.Mountain,
      TerrainType.Impassable,
      TerrainType.Impassable,
      TerrainType.Impassable,
      TerrainType.Impassable,
    ]);
  });

  it("crops dimensions while preserving the original source stride", () => {
    const rowPixels: Rgba[] = [
      [20, 20, 140, 255],
      [20, 20, 159, 255],
      [20, 20, 179, 255],
      [0, 0, 0, 20],
      [20, 20, 140, 255],
      [20, 20, 140, 255],
    ];
    const source = makePng(5, 6, (x, y) => (x === 4 ? [20, 20, 106, 255] : rowPixels[y]!));
    const result = processMapImage("stride", source);
    const types = terrainTypes(result.terrain.cells);

    expect(result.manifest).toMatchObject({
      sourceWidth: 5,
      sourceHeight: 6,
      width: 4,
      height: 4,
      croppedRight: 1,
      croppedBottom: 2,
    });
    expect([types[0], types[4], types[8], types[12]]).toEqual([
      TerrainType.Plains,
      TerrainType.Highland,
      TerrainType.Mountain,
      TerrainType.Impassable,
    ]);
    expect(types).not.toContain(TerrainType.Water);
  });

  it("marks only orthogonal land-water neighbors as shorelines", () => {
    const source = makePng(4, 4, (x, y) => {
      if (x === 1 && y === 1) return [20, 20, 140, 255];
      if (x === 2 && y === 1) return [20, 20, 106, 255];
      if (x === 0 && y === 0) return [20, 20, 106, 255];
      return [0, 0, 0, 20];
    });
    const cells = processMapImage("shorelines", source).terrain.cells.map(unpackTerrainCell);

    expect(cells[1 * 4 + 1]?.shoreline).toBe(true);
    expect(cells[1 * 4 + 2]?.shoreline).toBe(true);
    expect(cells[0]?.shoreline).toBe(false);
    expect(cells[1]?.terrain).toBe(TerrainType.Impassable);
    expect(cells[1]?.shoreline).toBe(false);
  });

  it("produces consistent manifest counts and a deterministic source hash", () => {
    const source = makePng(4, 4, (x) => {
      if (x === 0) return [20, 20, 106, 255];
      if (x === 1) return [20, 20, 140, 255];
      if (x === 2) return [20, 20, 159, 255];
      return [0, 0, 0, 20];
    });
    const result = processMapImage("counts", source);

    expect(result.manifest.terrainTypeCounts).toEqual({
      water: 4,
      plains: 4,
      highland: 4,
      mountain: 0,
      impassable: 4,
    });
    expect(result.manifest.landTiles).toBe(8);
    expect(result.manifest.waterTiles).toBe(4);
    expect(result.manifest.impassableTiles).toBe(4);
    expect(result.manifest.landTiles + result.manifest.waterTiles + result.manifest.impassableTiles).toBe(16);
    expect(result.manifest.sourceImageSha256).toBe(createHash("sha256").update(source).digest("hex"));
  });
});

describe("packed terrain format", () => {
  it.each<TerrainCell>([
    { terrain: TerrainType.Water, magnitude: 0, spawnable: false, shoreline: true },
    { terrain: TerrainType.Plains, magnitude: 9, spawnable: true, shoreline: false },
    { terrain: TerrainType.Highland, magnitude: 10, spawnable: true, shoreline: true },
    { terrain: TerrainType.Mountain, magnitude: 30, spawnable: true, shoreline: false },
    { terrain: TerrainType.Impassable, magnitude: 31, spawnable: false, shoreline: false },
  ])("round-trips $terrain", (cell) => {
    expect(unpackTerrainCell(packTerrainCell(cell))).toEqual(cell);
  });

  it("places spawnable and shoreline in their documented bits", () => {
    const packed = packTerrainCell({
      terrain: TerrainType.Plains,
      magnitude: 0,
      spawnable: true,
      shoreline: true,
    });
    expect(packed & SPAWNABLE_BIT).toBe(SPAWNABLE_BIT);
    expect(packed & SHORELINE_BIT).toBe(SHORELINE_BIT);
  });
});

describe("file generation", () => {
  it("writes deterministic JSON and a normalized preview", async () => {
    const projectRoot = await mkdtemp(path.join(tmpdir(), "roblox-map-generator-"));
    tempDirectories.push(projectRoot);
    const sourceDirectory = path.join(projectRoot, "assets", "maps", "world");
    await mkdir(sourceDirectory, { recursive: true });
    await writeFile(path.join(sourceDirectory, "image.png"), makePng(5, 6));

    await generateMap({ projectRoot, mapId: "world" });
    const outputDirectory = path.join(projectRoot, "generated", "maps", "world");
    const firstManifest = await readFile(path.join(outputDirectory, "manifest.json"));
    const firstTerrain = await readFile(path.join(outputDirectory, "terrain.json"));
    const firstPreview = PNG.sync.read(await readFile(path.join(outputDirectory, "debug-preview.png")));
    const firstMapImageBytes = await readFile(path.join(outputDirectory, "map-image.png"));
    const firstMapImage = PNG.sync.read(firstMapImageBytes);

    await generateMap({ projectRoot, mapId: "world" });
    const secondManifest = await readFile(path.join(outputDirectory, "manifest.json"));
    const secondTerrain = await readFile(path.join(outputDirectory, "terrain.json"));
    const secondMapImageBytes = await readFile(path.join(outputDirectory, "map-image.png"));

    expect(secondManifest.equals(firstManifest)).toBe(true);
    expect(secondTerrain.equals(firstTerrain)).toBe(true);
    expect(secondMapImageBytes.equals(firstMapImageBytes)).toBe(true);
    expect(firstPreview.width).toBe(4);
    expect(firstPreview.height).toBe(4);
    expect(firstMapImage.width).toBe(4);
    expect(firstMapImage.height).toBe(4);
  });
});
