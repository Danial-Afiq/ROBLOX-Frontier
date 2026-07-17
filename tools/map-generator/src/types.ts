export enum TerrainType {
  Water = 0,
  Plains = 1,
  Highland = 2,
  Mountain = 3,
  Impassable = 4,
}

export const TERRAIN_MASK = 0b0000000111;
export const MAGNITUDE_SHIFT = 3;
export const MAGNITUDE_MASK = 0b0000011111;
export const SPAWNABLE_BIT = 0b0100000000;
export const SHORELINE_BIT = 0b1000000000;

export const TERRAIN_TYPE_NAMES = {
  [TerrainType.Water]: "water",
  [TerrainType.Plains]: "plains",
  [TerrainType.Highland]: "highland",
  [TerrainType.Mountain]: "mountain",
  [TerrainType.Impassable]: "impassable",
} as const;

export interface TerrainCell {
  terrain: TerrainType;
  magnitude: number;
  spawnable: boolean;
  shoreline: boolean;
}

export interface TerrainTypeCounts {
  water: number;
  plains: number;
  highland: number;
  mountain: number;
  impassable: number;
}

export interface MapManifest {
  formatVersion: 1;
  mapId: string;
  sourceWidth: number;
  sourceHeight: number;
  width: number;
  height: number;
  croppedRight: number;
  croppedBottom: number;
  sourceImageSha256: string;
  landTiles: number;
  waterTiles: number;
  impassableTiles: number;
  landComponentCount: number;
  terrainTypeCounts: TerrainTypeCounts;
}

export interface TerrainLegend {
  terrainMask: number;
  magnitudeShift: number;
  magnitudeMask: number;
  spawnableBit: number;
  shorelineBit: number;
  terrainTypes: typeof TERRAIN_TYPE_NAMES;
}

export interface TerrainOutput {
  formatVersion: 1;
  width: number;
  height: number;
  encoding: "terrain-v1";
  legend: TerrainLegend;
  cells: number[];
}

export interface ProcessedMap {
  manifest: MapManifest;
  terrain: TerrainOutput;
  previewPng: Buffer;
  mapImagePng: Buffer;
}

export function packTerrainCell(cell: TerrainCell): number {
  if (!Number.isInteger(cell.magnitude) || cell.magnitude < 0 || cell.magnitude > 31) {
    throw new RangeError(`Terrain magnitude must be an integer from 0 to 31; received ${cell.magnitude}`);
  }

  let packed = cell.terrain & TERRAIN_MASK;
  packed |= (cell.magnitude & MAGNITUDE_MASK) << MAGNITUDE_SHIFT;

  if (cell.spawnable) {
    packed |= SPAWNABLE_BIT;
  }
  if (cell.shoreline) {
    packed |= SHORELINE_BIT;
  }

  return packed;
}

export function unpackTerrainCell(packed: number): TerrainCell {
  return {
    terrain: packed & TERRAIN_MASK,
    magnitude: (packed >> MAGNITUDE_SHIFT) & MAGNITUDE_MASK,
    spawnable: (packed & SPAWNABLE_BIT) !== 0,
    shoreline: (packed & SHORELINE_BIT) !== 0,
  };
}

export function isLandTerrain(terrain: TerrainType): boolean {
  return (
    terrain === TerrainType.Plains ||
    terrain === TerrainType.Highland ||
    terrain === TerrainType.Mountain
  );
}
