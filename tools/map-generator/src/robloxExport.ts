import { mkdir, readdir, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import { MapManifest, TERRAIN_MASK, TerrainOutput, TerrainType } from "./types.js";

export const ROBLOX_CHUNK_BYTE_SIZE = 32_768;
export const GENERATED_CHUNK_FILE_PATTERN = /^Chunk[0-9]{3}\.lua$/;

export interface LandComponentData {
  bytes: Buffer;
  count: number;
}

export interface RobloxMapData {
  terrainBytes: Buffer;
  terrainChunks: Buffer[];
  componentBytes: Buffer;
  componentChunks: Buffer[];
  componentCount: number;
}

export interface WriteRobloxExportOptions {
  projectRoot: string;
  mapName: string;
  manifest: MapManifest;
  terrain: TerrainOutput;
}

function isLandType(terrain: number): boolean {
  return terrain === TerrainType.Plains || terrain === TerrainType.Highland || terrain === TerrainType.Mountain;
}

export function buildTerrainNibbles(packedCells: readonly number[]): Buffer {
  const bytes = Buffer.alloc(Math.ceil(packedCells.length / 2));
  for (let index = 0; index < packedCells.length; index += 1) {
    const terrain = packedCells[index]! & TERRAIN_MASK;
    if (terrain < TerrainType.Water || terrain > TerrainType.Impassable) {
      throw new Error(`Unsupported terrain type ${terrain} at row-major index ${index}`);
    }
    const byteIndex = Math.floor(index / 2);
    if (index % 2 === 0) {
      bytes[byteIndex] = terrain << 4;
    } else {
      bytes[byteIndex] = bytes[byteIndex]! | terrain;
    }
  }
  return bytes;
}

export function buildLandComponentIds(
  packedCells: readonly number[],
  width: number,
  height: number,
): LandComponentData {
  if (!Number.isInteger(width) || !Number.isInteger(height) || width <= 0 || height <= 0) {
    throw new RangeError("Component dimensions must be positive integers");
  }
  if (packedCells.length !== width * height) {
    throw new Error(`Component cell count mismatch: expected ${width * height}, got ${packedCells.length}`);
  }

  const components = Buffer.alloc(packedCells.length);
  const queue = new Int32Array(packedCells.length);
  let componentCount = 0;

  for (let start = 0; start < packedCells.length; start += 1) {
    if (components[start] !== 0 || !isLandType(packedCells[start]! & TERRAIN_MASK)) {
      continue;
    }
    componentCount += 1;
    if (componentCount > 255) {
      throw new Error("Roblox land-component encoding supports at most 255 components");
    }

    let head = 0;
    let tail = 0;
    queue[tail++] = start;
    components[start] = componentCount;
    while (head < tail) {
      const index = queue[head++]!;
      const x = index % width;
      const y = Math.floor(index / width);
      const neighbors = [
        x > 0 ? index - 1 : -1,
        x + 1 < width ? index + 1 : -1,
        y > 0 ? index - width : -1,
        y + 1 < height ? index + width : -1,
      ];
      for (const neighbor of neighbors) {
        if (
          neighbor >= 0 &&
          components[neighbor] === 0 &&
          isLandType(packedCells[neighbor]! & TERRAIN_MASK)
        ) {
          components[neighbor] = componentCount;
          queue[tail++] = neighbor;
        }
      }
    }
  }

  return { bytes: components, count: componentCount };
}

export function splitBytes(bytes: Buffer, chunkByteSize = ROBLOX_CHUNK_BYTE_SIZE): Buffer[] {
  if (!Number.isInteger(chunkByteSize) || chunkByteSize <= 0) {
    throw new RangeError(`Chunk size must be a positive integer; received ${chunkByteSize}`);
  }
  const chunks: Buffer[] = [];
  for (let offset = 0; offset < bytes.length; offset += chunkByteSize) {
    chunks.push(bytes.subarray(offset, Math.min(offset + chunkByteSize, bytes.length)));
  }
  return chunks;
}

export function createRobloxMapData(terrain: TerrainOutput): RobloxMapData {
  const terrainBytes = buildTerrainNibbles(terrain.cells);
  const components = buildLandComponentIds(terrain.cells, terrain.width, terrain.height);
  return {
    terrainBytes,
    terrainChunks: splitBytes(terrainBytes),
    componentBytes: components.bytes,
    componentChunks: splitBytes(components.bytes),
    componentCount: components.count,
  };
}

export function renderChunkModule(chunk: Buffer): string {
  return `-- Generated file. Do not edit.\nreturn "${chunk.toString("hex")}"\n`;
}

function renderRequires(folder: string, count: number): string {
  return Array.from({ length: count }, (_, index) => {
    const name = `Chunk${String(index + 1).padStart(3, "0")}`;
    return `\trequire(script.${folder}.${name}),`;
  }).join("\n");
}

export function renderMapDataModule(
  mapName: string,
  manifest: MapManifest,
  terrainChunkCount: number,
  componentChunkCount: number,
): string {
  return `-- Generated file. Do not edit.
-- Terrain uses two row-major cells per byte: even index high nibble, odd index low nibble.
local terrainChunks: { string }? = {
${renderRequires("Chunks", terrainChunkCount)}
}
local componentChunks: { string }? = {
${renderRequires("ComponentChunks", componentChunkCount)}
}

local MapData = {}
local runtimeTerrain: buffer? = nil
local runtimeComponents: buffer? = nil

MapData.MapName = ${JSON.stringify(mapName)}
MapData.Width = ${manifest.width}
MapData.Height = ${manifest.height}
MapData.SourceImageSha256 = ${JSON.stringify(manifest.sourceImageSha256)}
MapData.ChunkByteSize = ${ROBLOX_CHUNK_BYTE_SIZE}
MapData.TerrainChunkCount = ${terrainChunkCount}
MapData.ComponentChunkCount = ${componentChunkCount}
MapData.LandComponentCount = ${manifest.landComponentCount}
MapData.TerrainType = table.freeze({
\tWater = 0,
\tPlains = 1,
\tHighland = 2,
\tMountain = 3,
\tImpassable = 4,
})

local function isValidCoordinate(value: unknown, limit: number): boolean
\treturn type(value) == "number" and value == value and value % 1 == 0 and value >= 0 and value < limit
end

local function readHexByte(chunks: { string }, byteIndex: number): number?
\tlocal chunkIndex = math.floor(byteIndex / MapData.ChunkByteSize) + 1
\tlocal localByteIndex = byteIndex % MapData.ChunkByteSize
\tlocal chunk = chunks[chunkIndex]
\tif chunk == nil then
\t\treturn nil
\tend
\tlocal offset = localByteIndex * 2 + 1
\treturn tonumber(string.sub(chunk, offset, offset + 1), 16)
end

local function decodeChunks(chunks: { string }, expectedBytes: number, label: string): buffer
\tlocal decoded = buffer.create(expectedBytes)
\tlocal outputOffset = 0
\tfor _, chunk in chunks do
\t\tlocal chunkBytes = math.floor(string.len(chunk) / 2)
\t\tfor localByteIndex = 0, chunkBytes - 1 do
\t\t\tlocal offset = localByteIndex * 2 + 1
\t\t\tlocal byte = tonumber(string.sub(chunk, offset, offset + 1), 16)
\t\t\tif byte == nil then
\t\t\t\terror("Generated " .. label .. " data contains invalid hexadecimal")
\t\t\tend
\t\t\tif outputOffset >= expectedBytes then
\t\t\t\terror("Generated " .. label .. " data exceeds expected byte count")
\t\t\tend
\t\t\tbuffer.writeu8(decoded, outputOffset, byte)
\t\t\toutputOffset += 1
\t\tend
\tend
\tif outputOffset ~= expectedBytes then
\t\terror(string.format("%s byte count mismatch: expected %d, decoded %d", label, expectedBytes, outputOffset))
\tend
\treturn decoded
end

function MapData.ToIndex(x: unknown, y: unknown): number?
\tif not isValidCoordinate(x, MapData.Width) or not isValidCoordinate(y, MapData.Height) then
\t\treturn nil
\tend
\treturn (y :: number) * MapData.Width + (x :: number)
end

function MapData.PrepareRuntimeData()
\tif runtimeTerrain ~= nil and runtimeComponents ~= nil then
\t\treturn
\tend
\tif terrainChunks == nil or componentChunks == nil then
\t\terror("Generated map source data was released before preparation completed")
\tend
\tlocal cellCount = MapData.Width * MapData.Height
\truntimeTerrain = decodeChunks(terrainChunks, math.ceil(cellCount / 2), "terrain")
\truntimeComponents = decodeChunks(componentChunks, cellCount, "component")
\tterrainChunks = nil
\tcomponentChunks = nil
end

function MapData.PrepareRuntimeMask()
\treturn MapData.PrepareRuntimeData()
end

function MapData.GetTerrainType(x: unknown, y: unknown): number?
\tlocal index = MapData.ToIndex(x, y)
\tif index == nil then
\t\treturn nil
\tend
\tlocal byteIndex = math.floor(index / 2)
\tlocal byte: number?
\tif runtimeTerrain ~= nil then
\t\tbyte = buffer.readu8(runtimeTerrain, byteIndex)
\telseif terrainChunks ~= nil then
\t\tbyte = readHexByte(terrainChunks, byteIndex)
\tend
\tif byte == nil then
\t\treturn nil
\tend
\treturn if index % 2 == 0 then bit32.rshift(byte, 4) else bit32.band(byte, 0x0F)
end

function MapData.GetLandComponentId(x: unknown, y: unknown): number?
\tlocal index = MapData.ToIndex(x, y)
\tif index == nil then
\t\treturn nil
\tend
\tif runtimeComponents ~= nil then
\t\treturn buffer.readu8(runtimeComponents, index)
\telseif componentChunks ~= nil then
\t\treturn readHexByte(componentChunks, index)
\tend
\treturn nil
end

function MapData.IsSpawnable(x: unknown, y: unknown): boolean
\tlocal terrain = MapData.GetTerrainType(x, y)
\treturn terrain == MapData.TerrainType.Plains
\t\tor terrain == MapData.TerrainType.Highland
\t\tor terrain == MapData.TerrainType.Mountain
end

return table.freeze(MapData)
`;
}

async function removeStaleGeneratedChunks(directory: string): Promise<void> {
  let entries;
  try {
    entries = await readdir(directory, { withFileTypes: true });
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return;
    throw error;
  }
  await Promise.all(
    entries
      .filter((entry) => entry.isFile() && GENERATED_CHUNK_FILE_PATTERN.test(entry.name))
      .map((entry) => unlink(path.join(directory, entry.name))),
  );
}

async function writeChunkSet(directory: string, chunks: readonly Buffer[]): Promise<void> {
  if (chunks.length > 999) {
    throw new Error(`Roblox map data needs ${chunks.length} chunks; three-digit naming supports at most 999`);
  }
  await mkdir(directory, { recursive: true });
  await removeStaleGeneratedChunks(directory);
  await Promise.all(chunks.map((chunk, index) => {
    const fileName = `Chunk${String(index + 1).padStart(3, "0")}.lua`;
    return writeFile(path.join(directory, fileName), renderChunkModule(chunk));
  }));
}

export async function writeRobloxMapData(options: WriteRobloxExportOptions): Promise<RobloxMapData> {
  const outputDirectory = path.join(
    options.projectRoot,
    "generated",
    "roblox",
    "ReplicatedStorage",
    "MapData",
    options.mapName,
  );
  const generated = createRobloxMapData(options.terrain);
  if (generated.componentCount !== options.manifest.landComponentCount) {
    throw new Error(
      `Land-component count mismatch: manifest ${options.manifest.landComponentCount}, export ${generated.componentCount}`,
    );
  }

  await Promise.all([
    writeChunkSet(path.join(outputDirectory, "Chunks"), generated.terrainChunks),
    writeChunkSet(path.join(outputDirectory, "ComponentChunks"), generated.componentChunks),
  ]);
  await writeFile(
    path.join(outputDirectory, "init.lua"),
    renderMapDataModule(
      options.mapName,
      options.manifest,
      generated.terrainChunks.length,
      generated.componentChunks.length,
    ),
  );
  return generated;
}
