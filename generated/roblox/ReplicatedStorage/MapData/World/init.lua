-- Generated file. Do not edit.
-- Terrain uses two row-major cells per byte: even index high nibble, odd index low nibble.
local terrainChunks: { string }? = {
	require(script.Chunks.Chunk001),
	require(script.Chunks.Chunk002),
	require(script.Chunks.Chunk003),
	require(script.Chunks.Chunk004),
	require(script.Chunks.Chunk005),
	require(script.Chunks.Chunk006),
	require(script.Chunks.Chunk007),
	require(script.Chunks.Chunk008),
	require(script.Chunks.Chunk009),
	require(script.Chunks.Chunk010),
	require(script.Chunks.Chunk011),
	require(script.Chunks.Chunk012),
	require(script.Chunks.Chunk013),
	require(script.Chunks.Chunk014),
	require(script.Chunks.Chunk015),
	require(script.Chunks.Chunk016),
	require(script.Chunks.Chunk017),
	require(script.Chunks.Chunk018),
	require(script.Chunks.Chunk019),
	require(script.Chunks.Chunk020),
	require(script.Chunks.Chunk021),
	require(script.Chunks.Chunk022),
	require(script.Chunks.Chunk023),
	require(script.Chunks.Chunk024),
}
local componentChunks: { string }? = {
	require(script.ComponentChunks.Chunk001),
	require(script.ComponentChunks.Chunk002),
	require(script.ComponentChunks.Chunk003),
	require(script.ComponentChunks.Chunk004),
	require(script.ComponentChunks.Chunk005),
	require(script.ComponentChunks.Chunk006),
	require(script.ComponentChunks.Chunk007),
	require(script.ComponentChunks.Chunk008),
	require(script.ComponentChunks.Chunk009),
	require(script.ComponentChunks.Chunk010),
	require(script.ComponentChunks.Chunk011),
	require(script.ComponentChunks.Chunk012),
	require(script.ComponentChunks.Chunk013),
	require(script.ComponentChunks.Chunk014),
	require(script.ComponentChunks.Chunk015),
	require(script.ComponentChunks.Chunk016),
	require(script.ComponentChunks.Chunk017),
	require(script.ComponentChunks.Chunk018),
	require(script.ComponentChunks.Chunk019),
	require(script.ComponentChunks.Chunk020),
	require(script.ComponentChunks.Chunk021),
	require(script.ComponentChunks.Chunk022),
	require(script.ComponentChunks.Chunk023),
	require(script.ComponentChunks.Chunk024),
	require(script.ComponentChunks.Chunk025),
	require(script.ComponentChunks.Chunk026),
	require(script.ComponentChunks.Chunk027),
	require(script.ComponentChunks.Chunk028),
	require(script.ComponentChunks.Chunk029),
	require(script.ComponentChunks.Chunk030),
	require(script.ComponentChunks.Chunk031),
	require(script.ComponentChunks.Chunk032),
	require(script.ComponentChunks.Chunk033),
	require(script.ComponentChunks.Chunk034),
	require(script.ComponentChunks.Chunk035),
	require(script.ComponentChunks.Chunk036),
	require(script.ComponentChunks.Chunk037),
	require(script.ComponentChunks.Chunk038),
	require(script.ComponentChunks.Chunk039),
	require(script.ComponentChunks.Chunk040),
	require(script.ComponentChunks.Chunk041),
	require(script.ComponentChunks.Chunk042),
	require(script.ComponentChunks.Chunk043),
	require(script.ComponentChunks.Chunk044),
	require(script.ComponentChunks.Chunk045),
	require(script.ComponentChunks.Chunk046),
	require(script.ComponentChunks.Chunk047),
	require(script.ComponentChunks.Chunk048),
}

local MapData = {}
local runtimeTerrain: buffer? = nil
local runtimeComponents: buffer? = nil

MapData.MapName = "World"
MapData.Width = 1772
MapData.Height = 884
MapData.SourceImageSha256 = "99b3832a97672ab1503945ab619ace0fc2d82826d8ad59d77b1c7239712a1c36"
MapData.ChunkByteSize = 32768
MapData.TerrainChunkCount = 24
MapData.ComponentChunkCount = 48
MapData.LandComponentCount = 160
MapData.TerrainType = table.freeze({
	Water = 0,
	Plains = 1,
	Highland = 2,
	Mountain = 3,
	Impassable = 4,
})

local function isValidCoordinate(value: unknown, limit: number): boolean
	return type(value) == "number" and value == value and value % 1 == 0 and value >= 0 and value < limit
end

local function readHexByte(chunks: { string }, byteIndex: number): number?
	local chunkIndex = math.floor(byteIndex / MapData.ChunkByteSize) + 1
	local localByteIndex = byteIndex % MapData.ChunkByteSize
	local chunk = chunks[chunkIndex]
	if chunk == nil then
		return nil
	end
	local offset = localByteIndex * 2 + 1
	return tonumber(string.sub(chunk, offset, offset + 1), 16)
end

local function decodeChunks(chunks: { string }, expectedBytes: number, label: string): buffer
	local decoded = buffer.create(expectedBytes)
	local outputOffset = 0
	for _, chunk in chunks do
		local chunkBytes = math.floor(string.len(chunk) / 2)
		for localByteIndex = 0, chunkBytes - 1 do
			local offset = localByteIndex * 2 + 1
			local byte = tonumber(string.sub(chunk, offset, offset + 1), 16)
			if byte == nil then
				error("Generated " .. label .. " data contains invalid hexadecimal")
			end
			if outputOffset >= expectedBytes then
				error("Generated " .. label .. " data exceeds expected byte count")
			end
			buffer.writeu8(decoded, outputOffset, byte)
			outputOffset += 1
		end
	end
	if outputOffset ~= expectedBytes then
		error(string.format("%s byte count mismatch: expected %d, decoded %d", label, expectedBytes, outputOffset))
	end
	return decoded
end

function MapData.ToIndex(x: unknown, y: unknown): number?
	if not isValidCoordinate(x, MapData.Width) or not isValidCoordinate(y, MapData.Height) then
		return nil
	end
	return (y :: number) * MapData.Width + (x :: number)
end

function MapData.PrepareRuntimeData()
	if runtimeTerrain ~= nil and runtimeComponents ~= nil then
		return
	end
	if terrainChunks == nil or componentChunks == nil then
		error("Generated map source data was released before preparation completed")
	end
	local cellCount = MapData.Width * MapData.Height
	runtimeTerrain = decodeChunks(terrainChunks, math.ceil(cellCount / 2), "terrain")
	runtimeComponents = decodeChunks(componentChunks, cellCount, "component")
	terrainChunks = nil
	componentChunks = nil
end

function MapData.PrepareRuntimeMask()
	return MapData.PrepareRuntimeData()
end

function MapData.GetTerrainType(x: unknown, y: unknown): number?
	local index = MapData.ToIndex(x, y)
	if index == nil then
		return nil
	end
	local byteIndex = math.floor(index / 2)
	local byte: number?
	if runtimeTerrain ~= nil then
		byte = buffer.readu8(runtimeTerrain, byteIndex)
	elseif terrainChunks ~= nil then
		byte = readHexByte(terrainChunks, byteIndex)
	end
	if byte == nil then
		return nil
	end
	return if index % 2 == 0 then bit32.rshift(byte, 4) else bit32.band(byte, 0x0F)
end

function MapData.GetLandComponentId(x: unknown, y: unknown): number?
	local index = MapData.ToIndex(x, y)
	if index == nil then
		return nil
	end
	if runtimeComponents ~= nil then
		return buffer.readu8(runtimeComponents, index)
	elseif componentChunks ~= nil then
		return readHexByte(componentChunks, index)
	end
	return nil
end

function MapData.IsSpawnable(x: unknown, y: unknown): boolean
	local terrain = MapData.GetTerrainType(x, y)
	return terrain == MapData.TerrainType.Plains
		or terrain == MapData.TerrainType.Highland
		or terrain == MapData.TerrainType.Mountain
end

return table.freeze(MapData)
