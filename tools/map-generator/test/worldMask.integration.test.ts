import { readFile, readdir } from "node:fs/promises";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { ROBLOX_CHUNK_BYTE_SIZE } from "../src/robloxExport.js";
import { TERRAIN_MASK, TerrainOutput, TerrainType } from "../src/types.js";

interface Manifest {
  width: number;
  height: number;
  landComponentCount: number;
}

function parseChunkModule(source: string): Buffer {
  const match = source.match(/return "([0-9a-f]*)"/);
  if (match?.[1] === undefined) throw new Error("Generated chunk is not lowercase hexadecimal");
  return Buffer.from(match[1], "hex");
}

async function readChunkSet(projectRoot: string, folder: string): Promise<{ bytes: Buffer; chunks: Buffer[] }> {
  const directory = path.join(projectRoot, "generated", "roblox", "ReplicatedStorage", "MapData", "World", folder);
  const files = (await readdir(directory)).filter((name) => /^Chunk[0-9]{3}\.lua$/.test(name)).sort();
  const chunks = await Promise.all(files.map(async (name) => parseChunkModule(await readFile(path.join(directory, name), "utf8"))));
  return { bytes: Buffer.concat(chunks), chunks };
}

describe("generated world Roblox runtime data", () => {
  it("matches every terrain cell and every deterministic land component", async () => {
    const root = process.cwd();
    const manifest = JSON.parse(await readFile(path.join(root, "generated", "maps", "world", "manifest.json"), "utf8")) as Manifest;
    const terrain = JSON.parse(await readFile(path.join(root, "generated", "maps", "world", "terrain.json"), "utf8")) as TerrainOutput;
    const terrainSet = await readChunkSet(root, "Chunks");
    const componentSet = await readChunkSet(root, "ComponentChunks");
    const cellCount = manifest.width * manifest.height;

    expect(terrainSet.bytes).toHaveLength(Math.ceil(cellCount / 2));
    expect(componentSet.bytes).toHaveLength(cellCount);
    expect(terrainSet.chunks.slice(0, -1).every((chunk) => chunk.length === ROBLOX_CHUNK_BYTE_SIZE)).toBe(true);
    expect(componentSet.chunks.slice(0, -1).every((chunk) => chunk.length === ROBLOX_CHUNK_BYTE_SIZE)).toBe(true);

    const componentHasCell = new Array<boolean>(manifest.landComponentCount + 1).fill(false);
    for (let index = 0; index < cellCount; index += 1) {
      const byte = terrainSet.bytes[Math.floor(index / 2)]!;
      const exportedType = index % 2 === 0 ? byte >> 4 : byte & 0x0f;
      const expectedType = terrain.cells[index]! & TERRAIN_MASK;
      if (exportedType !== expectedType) throw new Error(`Terrain mismatch at row-major index ${index}`);
      const component = componentSet.bytes[index]!;
      const isLand = expectedType >= TerrainType.Plains && expectedType <= TerrainType.Mountain;
      if ((component !== 0) !== isLand) throw new Error(`Component land mismatch at row-major index ${index}`);
      if (component > manifest.landComponentCount) throw new Error(`Invalid component ${component} at ${index}`);
      if (component > 0) componentHasCell[component] = true;
    }
    expect(componentHasCell.slice(1).every(Boolean)).toBe(true);

    const seen = new Uint8Array(cellCount);
    const queue = new Int32Array(cellCount);
    let discovered = 0;
    for (let start = 0; start < cellCount; start += 1) {
      const component = componentSet.bytes[start]!;
      if (component === 0 || seen[start]) continue;
      discovered += 1;
      let head = 0, tail = 0;
      queue[tail++] = start;
      seen[start] = 1;
      while (head < tail) {
        const index = queue[head++]!;
        const x = index % manifest.width;
        const y = Math.floor(index / manifest.width);
        const neighbors = [x > 0 ? index - 1 : -1, x + 1 < manifest.width ? index + 1 : -1, y > 0 ? index - manifest.width : -1, y + 1 < manifest.height ? index + manifest.width : -1];
        for (const neighbor of neighbors) {
          if (neighbor >= 0 && !seen[neighbor] && componentSet.bytes[neighbor] === component) {
            seen[neighbor] = 1;
            queue[tail++] = neighbor;
          }
        }
      }
    }
    expect(discovered).toBe(manifest.landComponentCount);
  });
});
