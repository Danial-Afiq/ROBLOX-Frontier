# Map Generator

This tool converts a PNG into deterministic terrain-grid build artifacts for the Roblox project. It is an independent TypeScript implementation inspired by the general map-preprocessing approach used by OpenFront; no OpenFront generator code is copied.

## Usage

Put a source image at `assets/maps/<map-id>/image.png`, then run from the repository root:

```sh
npm run map:generate -- world
```

The map ID defaults to `world`. Output is written to `generated/maps/<map-id>/` as `manifest.json`, `terrain.json`, `debug-preview.png`, and `map-image.png`.

`map-image.png` is the source image cropped on its right and bottom edges to the exact normalized terrain dimensions. Use this file as the Roblox map texture so visible pixels and terrain coordinates share the same projection and crop.

## Pixel rules

Rules are applied in this order:

1. Alpha below 20, blue exactly 106, or the current map's dark-blue ocean palette is water. The palette test is red at most 16, green at most 32, and blue from 70 through 140.
2. RGB `(0, 0, 0)` with alpha at least 20 is impassable.
3. Every other pixel is regular land.

The final exported integer magnitude for regular land is:

```text
ceil((clamp(blue, 140, 200) - 140) / 2)
```

Blue below 159 is plains, blue 159–178 is highland, and blue 179 or above is mountain. All three regular-land types are spawnable. Water has magnitude 0 and impassable has magnitude 31.

OpenFront retains an intermediate fractional land magnitude before packing its runtime representation. This project intentionally stores only the final integer magnitude in its development format.

## Cropping and coordinates

Width and height are cropped down to multiples of four. Pixels are never resized or interpolated; up to three columns on the right and three rows on the bottom are discarded. Source pixels are always read using the original PNG width as their row stride.

Terrain cells are written in row-major order:

```text
index = y * width + x
```

Shorelines use only orthogonal neighbors. Regular land next to water and water next to regular land receive the shoreline flag. Impassable terrain, diagonal contact, and the outer map boundary do not create shorelines.

## Packed terrain cells

`terrain.json` stores one integer per cell:

```text
Bits 0–2: terrain type (0 water, 1 plains, 2 highland, 3 mountain, 4 impassable)
Bits 3–7: final integer magnitude (0–31)
Bit 8:    spawnable
Bit 9:    shoreline
```

The JSON file is a readable development/build artifact. It is not downloaded or decoded directly by a live Roblox client.

The generator also writes `generated/roblox/ReplicatedStorage/MapData/<MapName>/`. Terrain types replace the former one-bit spawn mask and are packed two cells per byte: an even row-major index occupies the high nibble and the following odd index occupies the low nibble. An unused final low nibble is zero. Generated source uses deterministic 32,768-byte lowercase-hexadecimal chunks; Roblox decodes those chunks once into buffers before simulation. Spawnability is derived from terrain type.

Orthogonally connected land components are numbered deterministically from 1 through 255 in row-major discovery order and stored as one byte per cell. Component ID 0 is reserved for water and impassable terrain. The current capital-component click restriction is a singleplayer prototype rule; overseas territory support must later accept neutral components bordering any player-owned territory.

`debug-preview.png` uses diagnostic colors and is not the in-game map texture. Water-distance BFS, compression, Roblox importing, and territory simulation are intentionally outside this milestone.
