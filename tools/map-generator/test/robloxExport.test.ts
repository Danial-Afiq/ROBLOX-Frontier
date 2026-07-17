import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  GENERATED_CHUNK_FILE_PATTERN,
  ROBLOX_CHUNK_BYTE_SIZE,
  buildLandComponentIds,
  buildTerrainNibbles,
  renderMapDataModule,
  splitBytes,
  writeRobloxMapData,
} from "../src/robloxExport.js";
import { MapManifest, TerrainOutput, TerrainType, packTerrainCell } from "../src/types.js";

const tempDirectories: string[] = [];

afterEach(async () => {
  await Promise.all(tempDirectories.splice(0).map((directory) => rm(directory, { recursive: true, force: true })));
});

function cell(terrain: TerrainType): number {
  const spawnable = terrain === TerrainType.Plains || terrain === TerrainType.Highland || terrain === TerrainType.Mountain;
  return packTerrainCell({ terrain, magnitude: 0, spawnable, shoreline: false });
}

function fixture(width: number, height: number, cells: number[]): { manifest: MapManifest; terrain: TerrainOutput } {
  const components = buildLandComponentIds(cells, width, height);
  const count = (terrain: TerrainType) => cells.filter((value) => (value & 7) === terrain).length;
  const plains = count(TerrainType.Plains);
  const highland = count(TerrainType.Highland);
  const mountain = count(TerrainType.Mountain);
  const water = count(TerrainType.Water);
  const impassable = count(TerrainType.Impassable);
  return {
    manifest: {
      formatVersion: 1,
      mapId: "test",
      sourceWidth: width,
      sourceHeight: height,
      width,
      height,
      croppedRight: 0,
      croppedBottom: 0,
      sourceImageSha256: "abc123",
      landTiles: plains + highland + mountain,
      waterTiles: water,
      impassableTiles: impassable,
      landComponentCount: components.count,
      terrainTypeCounts: { water, plains, highland, mountain, impassable },
    },
    terrain: {
      formatVersion: 1,
      width,
      height,
      encoding: "terrain-v1",
      legend: {
        terrainMask: 7,
        magnitudeShift: 3,
        magnitudeMask: 31,
        spawnableBit: 256,
        shorelineBit: 512,
        terrainTypes: { 0: "water", 1: "plains", 2: "highland", 3: "mountain", 4: "impassable" },
      },
      cells,
    },
  };
}

describe("Roblox terrain-nibble packing", () => {
  it("stores the first cell high and second cell low", () => {
    expect([...buildTerrainNibbles([cell(TerrainType.Plains), cell(TerrainType.Highland)] )]).toEqual([0x12]);
  });

  it("preserves byte ordering and zeroes final low-nibble padding", () => {
    const bytes = buildTerrainNibbles([
      cell(TerrainType.Plains),
      cell(TerrainType.Highland),
      cell(TerrainType.Mountain),
      cell(TerrainType.Impassable),
      cell(TerrainType.Water),
    ]);
    expect([...bytes]).toEqual([0x12, 0x34, 0x00]);
  });

  it("splits at the deterministic byte boundary", () => {
    const chunks = splitBytes(Buffer.alloc(ROBLOX_CHUNK_BYTE_SIZE + 1, 0x12));
    expect(chunks.map((chunk) => chunk.length)).toEqual([ROBLOX_CHUNK_BYTE_SIZE, 1]);
  });

  it("preserves terrain cells across a chunk boundary", () => {
    const boundaryCell = ROBLOX_CHUNK_BYTE_SIZE * 2;
    const cells = new Array(boundaryCell + 2).fill(cell(TerrainType.Water));
    cells[boundaryCell - 1] = cell(TerrainType.Highland);
    cells[boundaryCell] = cell(TerrainType.Mountain);
    cells[boundaryCell + 1] = cell(TerrainType.Impassable);
    const chunks = splitBytes(buildTerrainNibbles(cells));
    expect(chunks[0]!.at(-1)).toBe(0x02);
    expect(chunks[1]![0]).toBe(0x34);
  });
});

describe("land-component encoding", () => {
  it("reserves zero and numbers components in row-major discovery order", () => {
    const encoded = buildLandComponentIds([
      cell(TerrainType.Plains), cell(TerrainType.Plains), cell(TerrainType.Water),
      cell(TerrainType.Impassable), cell(TerrainType.Water), cell(TerrainType.Mountain),
    ], 3, 2);
    expect(encoded.count).toBe(2);
    expect([...encoded.bytes]).toEqual([1, 1, 0, 0, 0, 2]);
  });

  it("allows 255 components and rejects the 256th", () => {
    const makeIslands = (count: number) => Array.from({ length: count * 2 - 1 }, (_, index) =>
      cell(index % 2 === 0 ? TerrainType.Plains : TerrainType.Water));
    expect(buildLandComponentIds(makeIslands(255), 509, 1).count).toBe(255);
    expect(() => buildLandComponentIds(makeIslands(256), 511, 1)).toThrow(/at most 255/);
  });

  it("uses the same deterministic chunk size and ordering", () => {
    const bytes = Buffer.alloc(ROBLOX_CHUNK_BYTE_SIZE + 2, 1);
    const chunks = splitBytes(bytes);
    expect(chunks.map((chunk) => chunk.length)).toEqual([ROBLOX_CHUNK_BYTE_SIZE, 2]);
    expect(Buffer.concat(chunks)).toEqual(bytes);
  });
});

describe("Roblox Luau generation", () => {
  it("emits terrain lookup, spawn derivation, preparation alias, and ordered requires", () => {
    const data = fixture(2, 2, new Array(4).fill(cell(TerrainType.Water)));
    const source = renderMapDataModule("World", data.manifest, 2, 2);
    expect(source).toContain("even index high nibble, odd index low nibble");
    expect(source).toContain("function MapData.GetTerrainType");
    expect(source).toContain("function MapData.GetLandComponentId");
    expect(source).toContain("function MapData.PrepareRuntimeMask()\n\treturn MapData.PrepareRuntimeData()");
    expect(source).toContain("terrain == MapData.TerrainType.Plains");
    expect(source.indexOf("Chunks.Chunk001")).toBeLessThan(source.indexOf("Chunks.Chunk002"));
    expect(source.indexOf("ComponentChunks.Chunk001")).toBeLessThan(source.indexOf("ComponentChunks.Chunk002"));
  });

  it("matches only the exact generated three-digit convention", () => {
    expect(GENERATED_CHUNK_FILE_PATTERN.test("Chunk001.lua")).toBe(true);
    expect(GENERATED_CHUNK_FILE_PATTERN.test("Chunk999.lua")).toBe(true);
    expect(GENERATED_CHUNK_FILE_PATTERN.test("Chunk01.lua")).toBe(false);
    expect(GENERATED_CHUNK_FILE_PATTERN.test("Notes.lua")).toBe(false);
  });

  it("removes obsolete generated chunks in both sets and preserves arbitrary files", async () => {
    const projectRoot = await mkdtemp(path.join(tmpdir(), "roblox-export-"));
    tempDirectories.push(projectRoot);
    const world = path.join(projectRoot, "generated", "roblox", "ReplicatedStorage", "MapData", "World");
    for (const folder of ["Chunks", "ComponentChunks"]) {
      const directory = path.join(world, folder);
      await mkdir(directory, { recursive: true });
      await writeFile(path.join(directory, "Chunk999.lua"), "obsolete");
      await writeFile(path.join(directory, "Notes.lua"), "keep");
    }
    const data = fixture(3, 1, [cell(TerrainType.Plains), cell(TerrainType.Water), cell(TerrainType.Mountain)]);
    await writeRobloxMapData({ projectRoot, mapName: "World", ...data });
    for (const folder of ["Chunks", "ComponentChunks"]) {
      const files = (await readdir(path.join(world, folder))).sort();
      expect(files).toEqual(["Chunk001.lua", "Notes.lua"]);
      expect(await readFile(path.join(world, folder, "Notes.lua"), "utf8")).toBe("keep");
    }
  });
});
