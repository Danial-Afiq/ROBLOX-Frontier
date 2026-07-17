--!strict

-- Compact, deterministic ownership replication packets.
--
-- All coordinates are represented as zero-based row-major cell indices. A
-- snapshot stores one owner byte per cell. A delta stores sorted horizontal or
-- cross-row runs as (startIndex: u32, length: u16, ownerId: u8).

local TerritoryCodec = {}

local MAGIC = 0x31434654 -- "TFC1" when read as little-endian bytes
local FORMAT_VERSION = 1
local SNAPSHOT_KIND = 1
local DELTA_KIND = 2
local HEADER_SIZE = 24
local RUN_SIZE = 7
local MAX_U16 = 0xffff
local MAX_U32 = 0xffffffff

export type OwnershipChange = {
	index: number,
	ownerId: number,
}

export type OwnershipRun = {
	startIndex: number,
	length: number,
	ownerId: number,
}

export type Snapshot = {
	sequence: number,
	width: number,
	height: number,
	owners: buffer,
}

export type Delta = {
	sequence: number,
	width: number,
	height: number,
	runs: { OwnershipRun },
	changeCount: number,
}

local function isInteger(value: any): boolean
	return type(value) == "number" and value == value and value % 1 == 0
end

local function isU32(value: any): boolean
	return isInteger(value) and value >= 0 and value <= MAX_U32
end

local function validateDimensions(width: any, height: any): (boolean, string?)
	if not isInteger(width) or width <= 0 or width > MAX_U32 then
		return false, "width must be a positive u32 integer"
	end
	if not isInteger(height) or height <= 0 or height > MAX_U32 then
		return false, "height must be a positive u32 integer"
	end
	if width * height > MAX_U32 then
		return false, "the ownership grid exceeds the u32 index space"
	end
	return true, nil
end

local function validateOwnerId(ownerId: any): boolean
	return isInteger(ownerId) and ownerId >= 0 and ownerId <= 255
end

local function writeHeader(packet: buffer, kind: number, sequence: number, width: number, height: number, itemCount: number)
	buffer.writeu32(packet, 0, MAGIC)
	buffer.writeu8(packet, 4, FORMAT_VERSION)
	buffer.writeu8(packet, 5, kind)
	buffer.writeu16(packet, 6, 0)
	buffer.writeu32(packet, 8, sequence)
	buffer.writeu32(packet, 12, width)
	buffer.writeu32(packet, 16, height)
	buffer.writeu32(packet, 20, itemCount)
end

local function readHeader(packet: any, expectedKind: number): ({
	sequence: number,
	width: number,
	height: number,
	itemCount: number,
}?, string?)
	if typeof(packet) ~= "buffer" then
		return nil, "packet must be a buffer"
	end
	if buffer.len(packet) < HEADER_SIZE then
		return nil, "packet is shorter than the header"
	end
	if buffer.readu32(packet, 0) ~= MAGIC then
		return nil, "packet magic is invalid"
	end
	if buffer.readu8(packet, 4) ~= FORMAT_VERSION then
		return nil, "packet format version is unsupported"
	end
	if buffer.readu8(packet, 5) ~= expectedKind then
		return nil, "packet kind is invalid"
	end
	if buffer.readu16(packet, 6) ~= 0 then
		return nil, "packet reserved flags are non-zero"
	end

	local sequence = buffer.readu32(packet, 8)
	local width = buffer.readu32(packet, 12)
	local height = buffer.readu32(packet, 16)
	local dimensionsValid, dimensionsError = validateDimensions(width, height)
	if not dimensionsValid then
		return nil, dimensionsError
	end

	return {
		sequence = sequence,
		width = width,
		height = height,
		itemCount = buffer.readu32(packet, 20),
	}, nil
end

function TerritoryCodec.EncodeSnapshot(width: number, height: number, sequence: number, owners: buffer): buffer
	local dimensionsValid, dimensionsError = validateDimensions(width, height)
	assert(dimensionsValid, dimensionsError)
	assert(isU32(sequence), "sequence must be a u32 integer")
	assert(typeof(owners) == "buffer", "owners must be a buffer")

	local cellCount = width * height
	assert(buffer.len(owners) == cellCount, "owners buffer length must equal width * height")

	local packet = buffer.create(HEADER_SIZE + cellCount)
	writeHeader(packet, SNAPSHOT_KIND, sequence, width, height, cellCount)
	buffer.copy(packet, HEADER_SIZE, owners, 0, cellCount)
	return packet
end

function TerritoryCodec.DecodeSnapshot(packet: any): (Snapshot?, string?)
	local header, headerError = readHeader(packet, SNAPSHOT_KIND)
	if not header then
		return nil, headerError
	end

	local cellCount = header.width * header.height
	if header.itemCount ~= cellCount then
		return nil, "snapshot cell count does not match its dimensions"
	end
	if buffer.len(packet) ~= HEADER_SIZE + cellCount then
		return nil, "snapshot payload length is invalid"
	end

	local owners = buffer.create(cellCount)
	buffer.copy(owners, 0, packet, HEADER_SIZE, cellCount)
	return {
		sequence = header.sequence,
		width = header.width,
		height = header.height,
		owners = owners,
	}, nil
end

local function normalizeChanges(cellCount: number, changes: { OwnershipChange }): { OwnershipChange }
	assert(type(changes) == "table", "changes must be an array")
	local ownersByIndex = {}
	for arrayIndex, change in changes do
		assert(type(change) == "table", (`change #{arrayIndex} must be a table`))
		assert(isInteger(change.index) and change.index >= 0 and change.index < cellCount, (`change #{arrayIndex} index is out of bounds`))
		assert(validateOwnerId(change.ownerId), (`change #{arrayIndex} ownerId must be an integer from 0 to 255`))
		-- Last write wins when callers submit the same changed cell more than once
		-- during a server tick.
		ownersByIndex[change.index] = change.ownerId
	end

	local indices = {}
	for index in ownersByIndex do
		table.insert(indices, index)
	end
	table.sort(indices)

	local normalized = table.create(#indices)
	for _, index in indices do
		table.insert(normalized, {
			index = index,
			ownerId = ownersByIndex[index],
		})
	end
	return normalized
end

local function buildRuns(changes: { OwnershipChange }): { OwnershipRun }
	local runs = {}
	for _, change in changes do
		local previous = runs[#runs]
		if previous
			and previous.ownerId == change.ownerId
			and previous.startIndex + previous.length == change.index
			and previous.length < MAX_U16 then
			previous.length += 1
		else
			table.insert(runs, {
				startIndex = change.index,
				length = 1,
				ownerId = change.ownerId,
			})
		end
	end
	return runs
end

function TerritoryCodec.EncodeDelta(width: number, height: number, sequence: number, changes: { OwnershipChange }): buffer
	local dimensionsValid, dimensionsError = validateDimensions(width, height)
	assert(dimensionsValid, dimensionsError)
	assert(isU32(sequence), "sequence must be a u32 integer")

	local normalized = normalizeChanges(width * height, changes)
	local runs = buildRuns(normalized)
	local packet = buffer.create(HEADER_SIZE + #runs * RUN_SIZE)
	writeHeader(packet, DELTA_KIND, sequence, width, height, #runs)

	local offset = HEADER_SIZE
	for _, run in runs do
		buffer.writeu32(packet, offset, run.startIndex)
		buffer.writeu16(packet, offset + 4, run.length)
		buffer.writeu8(packet, offset + 6, run.ownerId)
		offset += RUN_SIZE
	end
	return packet
end

function TerritoryCodec.DecodeDelta(packet: any): (Delta?, string?)
	local header, headerError = readHeader(packet, DELTA_KIND)
	if not header then
		return nil, headerError
	end
	if header.itemCount > math.floor((buffer.len(packet) - HEADER_SIZE) / RUN_SIZE) then
		return nil, "delta run count exceeds its payload"
	end
	if buffer.len(packet) ~= HEADER_SIZE + header.itemCount * RUN_SIZE then
		return nil, "delta payload length is invalid"
	end

	local cellCount = header.width * header.height
	local runs = table.create(header.itemCount)
	local previousEnd = -1
	local changeCount = 0
	for runIndex = 1, header.itemCount do
		local offset = HEADER_SIZE + (runIndex - 1) * RUN_SIZE
		local startIndex = buffer.readu32(packet, offset)
		local length = buffer.readu16(packet, offset + 4)
		local ownerId = buffer.readu8(packet, offset + 6)
		if length == 0 then
			return nil, "delta contains an empty run"
		end
		if startIndex <= previousEnd then
			return nil, "delta runs overlap or are not strictly ordered"
		end
		if startIndex + length > cellCount then
			return nil, "delta run is out of bounds"
		end
		previousEnd = startIndex + length - 1
		changeCount += length
		table.insert(runs, {
			startIndex = startIndex,
			length = length,
			ownerId = ownerId,
		})
	end

	return {
		sequence = header.sequence,
		width = header.width,
		height = header.height,
		runs = runs,
		changeCount = changeCount,
	}, nil
end

function TerritoryCodec.ValidateNextSequence(lastSequence: number?, incomingSequence: number): (boolean, string?)
	if not isU32(incomingSequence) then
		return false, "incoming sequence must be a u32 integer"
	end
	if lastSequence == nil then
		return true, nil
	end
	if not isU32(lastSequence) then
		return false, "last sequence must be nil or a u32 integer"
	end

	local expected = if lastSequence == MAX_U32 then 0 else lastSequence + 1
	if incomingSequence ~= expected then
		if incomingSequence == lastSequence then
			return false, "duplicate sequence"
		end
		return false, "sequence gap or stale packet"
	end
	return true, nil
end

function TerritoryCodec.ApplyDelta(
	owners: buffer,
	expectedWidth: number,
	expectedHeight: number,
	lastSequence: number?,
	packet: any
): (number?, string?)
	if typeof(owners) ~= "buffer" then
		return nil, "owners must be a buffer"
	end
	local dimensionsValid, dimensionsError = validateDimensions(expectedWidth, expectedHeight)
	if not dimensionsValid then
		return nil, dimensionsError
	end
	if buffer.len(owners) ~= expectedWidth * expectedHeight then
		return nil, "owners buffer length does not match the expected dimensions"
	end
	if lastSequence == nil then
		return nil, "a delta cannot be applied before a snapshot establishes the sequence"
	end

	-- Decode and validate the complete packet before applying any writes. This
	-- prevents a malformed network packet from partially corrupting the mirror.
	local delta, decodeError = TerritoryCodec.DecodeDelta(packet)
	if not delta then
		return nil, decodeError
	end
	if delta.width ~= expectedWidth or delta.height ~= expectedHeight then
		return nil, "delta dimensions do not match the ownership mirror"
	end
	local sequenceValid, sequenceError = TerritoryCodec.ValidateNextSequence(lastSequence, delta.sequence)
	if not sequenceValid then
		return nil, sequenceError
	end

	for _, run in delta.runs do
		buffer.fill(owners, run.startIndex, run.ownerId, run.length)
	end
	return delta.sequence, nil
end

return table.freeze(TerritoryCodec)
