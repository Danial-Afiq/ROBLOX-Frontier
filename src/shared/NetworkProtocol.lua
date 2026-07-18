local NetworkProtocol = {}

NetworkProtocol.RemotesFolderName = "OpenFrontRemotes"
NetworkProtocol.BootstrapFunctionName = "Bootstrap"
NetworkProtocol.CommandEventName = "Command"
NetworkProtocol.StateEventName = "State"

NetworkProtocol.Intent = table.freeze({
	ConfirmSpawn = "ConfirmSpawn",
	AttackCell = "AttackCell",
	CancelAttack = "CancelAttack",
	SetAttackFraction = "SetAttackFraction",
	SetPaused = "SetPaused",
	SetSpeed = "SetSpeed",
	DebugAddTroops = "DebugAddTroops",
	RequestSnapshot = "RequestSnapshot",
})

NetworkProtocol.State = table.freeze({
	SnapshotBegin = "SnapshotBegin",
	SnapshotChunk = "SnapshotChunk",
	SnapshotEnd = "SnapshotEnd",
	OwnershipDelta = "OwnershipDelta",
	OwnerMetadata = "OwnerMetadata",
	OwnerStatus = "OwnerStatus",
	CombatVisuals = "CombatVisuals",
	MatchState = "MatchState",
	IntentResult = "IntentResult",
})

NetworkProtocol.RunRecordBytes = 7
NetworkProtocol.TransitionRecordBytes = 5
NetworkProtocol.MaxRunLength = 65535
NetworkProtocol.MaxSnapshotChunkBytes = 42 * 1024

local function isInteger(value)
	return type(value) == "number" and value == value and value % 1 == 0
end

local MAX_U32 = 0xffffffff

local function isU32(value)
	return isInteger(value) and value >= 0 and value <= MAX_U32
end

function NetworkProtocol.IsCellCoordinate(value)
	return isInteger(value) and value >= 0
end

function NetworkProtocol.IsFraction(value)
	return type(value) == "number" and value == value and value >= 0.05 and value <= 1
end

-- Each record is: u32 row-major start index, u16 run length, u8 owner ID.
-- `indices` may contain duplicates; the final authoritative owner is read after sorting.
function NetworkProtocol.EncodeOwnershipRuns(indices, getOwnerByIndex)
	local unique = {}
	for _, index in indices do
		if isInteger(index) and index >= 0 and index <= MAX_U32 then unique[index] = true end
	end
	local sorted = {}
	for index in unique do table.insert(sorted, index) end
	table.sort(sorted)

	local runs = {}
	local startIndex, previousIndex, ownerId, length
	local function flush()
		if startIndex == nil then return end
		local remaining = length
		local offset = 0
		while remaining > 0 do
			local part = math.min(remaining, NetworkProtocol.MaxRunLength)
			table.insert(runs, { startIndex + offset, part, ownerId })
			remaining -= part
			offset += part
		end
	end

	for _, index in sorted do
		local nextOwner = getOwnerByIndex(index)
		if isInteger(nextOwner) and nextOwner >= 0 and nextOwner <= 255 then
			if startIndex ~= nil and index == previousIndex + 1 and nextOwner == ownerId then
				length += 1
			else
				flush()
				startIndex, ownerId, length = index, nextOwner, 1
			end
			previousIndex = index
		end
	end
	flush()

	local result = buffer.create(#runs * NetworkProtocol.RunRecordBytes)
	for ordinal, run in runs do
		local offset = (ordinal - 1) * NetworkProtocol.RunRecordBytes
		buffer.writeu32(result, offset, run[1])
		buffer.writeu16(result, offset + 4, run[2])
		buffer.writeu8(result, offset + 6, run[3])
	end
	return result, #runs
end

-- Presentation records preserve the server's capture order so clients can
-- reveal an authoritative tick continuously instead of scanning row-major.
-- Each record is: u32 row-major cell index, u8 final owner ID.
function NetworkProtocol.EncodeOwnershipTransitions(indices, getOwnerByIndex)
	local seen = {}
	local records = {}
	for _, index in indices do
		if isU32(index) and not seen[index] then
			seen[index] = true
			local ownerId = getOwnerByIndex(index)
			if isInteger(ownerId) and ownerId >= 0 and ownerId <= 255 then
				table.insert(records, { index, ownerId })
			end
		end
	end
	local encoded = buffer.create(#records * NetworkProtocol.TransitionRecordBytes)
	for ordinal, record in records do
		local offset = (ordinal - 1) * NetworkProtocol.TransitionRecordBytes
		buffer.writeu32(encoded, offset, record[1])
		buffer.writeu8(encoded, offset + 4, record[2])
	end
	return encoded, #records
end

function NetworkProtocol.ValidateOwnershipTransitions(encoded, cellCount)
	if typeof(encoded) ~= "buffer" then return false, "Ownership transitions must be a buffer" end
	if not isInteger(cellCount) or cellCount < 0 or cellCount > MAX_U32 then
		return false, "Cell count must be a non-negative u32 integer"
	end
	if buffer.len(encoded) % NetworkProtocol.TransitionRecordBytes ~= 0 then
		return false, "Malformed ownership transition buffer"
	end
	for offset = 0, buffer.len(encoded) - 1, NetworkProtocol.TransitionRecordBytes do
		if buffer.readu32(encoded, offset) >= cellCount then
			return false, "Ownership transition is out of bounds"
		end
	end
	return true
end

function NetworkProtocol.DecodeOwnershipTransitions(encoded, callback, cellCount)
	if type(callback) ~= "function" then return false, "Ownership transition callback must be a function" end
	local valid, validationError = NetworkProtocol.ValidateOwnershipTransitions(encoded, cellCount)
	if not valid then return false, validationError end
	for offset = 0, buffer.len(encoded) - 1, NetworkProtocol.TransitionRecordBytes do
		callback(buffer.readu32(encoded, offset), buffer.readu8(encoded, offset + 4))
	end
	return true
end

function NetworkProtocol.EncodeFullOwnershipRuns(cellCount, getOwnerByIndex)
	assert(isInteger(cellCount) and cellCount >= 0 and cellCount <= MAX_U32, "Cell count must be a non-negative u32 integer")
	if cellCount == 0 then return buffer.create(0), 0 end
	local runs = {}
	local startIndex = 0
	local ownerId = getOwnerByIndex(0) or 0
	assert(isInteger(ownerId) and ownerId >= 0 and ownerId <= 255, "Owner ID must fit in one byte")
	local length = 1
	local function flush()
		local remaining, offset = length, 0
		while remaining > 0 do
			local part = math.min(remaining, NetworkProtocol.MaxRunLength)
			table.insert(runs, { startIndex + offset, part, ownerId })
			remaining -= part
			offset += part
		end
	end
	for index = 1, cellCount - 1 do
		local nextOwner = getOwnerByIndex(index) or 0
		assert(isInteger(nextOwner) and nextOwner >= 0 and nextOwner <= 255, "Owner ID must fit in one byte")
		if nextOwner == ownerId then
			length += 1
		else
			flush()
			startIndex, ownerId, length = index, nextOwner, 1
		end
	end
	flush()
	local result = buffer.create(#runs * NetworkProtocol.RunRecordBytes)
	for ordinal, run in runs do
		local offset = (ordinal - 1) * NetworkProtocol.RunRecordBytes
		buffer.writeu32(result, offset, run[1])
		buffer.writeu16(result, offset + 4, run[2])
		buffer.writeu8(result, offset + 6, run[3])
	end
	return result, #runs
end

-- Validates every record before a caller mutates its ownership mirror. Passing
-- cellCount enables the bounds check required for untrusted network payloads.
function NetworkProtocol.ValidateOwnershipRuns(encoded, cellCount)
	if typeof(encoded) ~= "buffer" then return false, "Ownership runs must be a buffer" end
	if cellCount ~= nil and (not isInteger(cellCount) or cellCount < 0 or cellCount > MAX_U32) then
		return false, "Cell count must be a non-negative u32 integer"
	end
	local bytes = buffer.len(encoded)
	if bytes % NetworkProtocol.RunRecordBytes ~= 0 then return false, "Malformed ownership run buffer" end
	local previousEnd = -1
	for offset = 0, bytes - 1, NetworkProtocol.RunRecordBytes do
		local startIndex = buffer.readu32(encoded, offset)
		local length = buffer.readu16(encoded, offset + 4)
		if length == 0 then return false, "Ownership runs may not be empty" end
		if startIndex <= previousEnd then return false, "Ownership runs overlap or are not strictly ordered" end
		local runEnd = startIndex + length - 1
		if cellCount ~= nil and runEnd >= cellCount then return false, "Ownership run is out of bounds" end
		previousEnd = runEnd
	end
	return true
end

function NetworkProtocol.ValidateFullOwnershipRuns(encoded, cellCount)
	local valid, validationError = NetworkProtocol.ValidateOwnershipRuns(encoded, cellCount)
	if not valid then return false, validationError end
	if cellCount == 0 then
		if buffer.len(encoded) == 0 then return true end
		return false, "An empty ownership grid must have no runs"
	end
	if buffer.len(encoded) == 0 then return false, "Full ownership snapshot has no runs" end

	local expectedStart = 0
	for offset = 0, buffer.len(encoded) - 1, NetworkProtocol.RunRecordBytes do
		local startIndex = buffer.readu32(encoded, offset)
		local length = buffer.readu16(encoded, offset + 4)
		if startIndex ~= expectedStart then return false, "Full ownership snapshot contains a gap" end
		expectedStart = startIndex + length
	end
	if expectedStart ~= cellCount then return false, "Full ownership snapshot does not cover the grid" end
	return true
end

function NetworkProtocol.DecodeOwnershipRuns(encoded, callback, cellCount)
	if type(callback) ~= "function" then return false, "Ownership run callback must be a function" end
	local valid, validationError = NetworkProtocol.ValidateOwnershipRuns(encoded, cellCount)
	if not valid then return false, validationError end

	for offset = 0, buffer.len(encoded) - 1, NetworkProtocol.RunRecordBytes do
		callback(
			buffer.readu32(encoded, offset),
			buffer.readu16(encoded, offset + 4),
			buffer.readu8(encoded, offset + 6)
		)
	end
	return true
end

function NetworkProtocol.ValidateNextSequence(lastSequence, incomingSequence)
	if not isU32(incomingSequence) then return false, "Incoming sequence must be a u32 integer" end
	if lastSequence == nil then return true end
	if not isU32(lastSequence) then return false, "Last sequence must be nil or a u32 integer" end
	local expected = if lastSequence == MAX_U32 then 0 else lastSequence + 1
	if incomingSequence == expected then return true end
	if incomingSequence == lastSequence then return false, "Duplicate sequence" end
	return false, "Sequence gap or stale packet"
end

function NetworkProtocol.SplitBuffer(source, maximumBytes)
	assert(typeof(source) == "buffer", "Source must be a buffer")
	local chunkSize = maximumBytes or NetworkProtocol.MaxSnapshotChunkBytes
	assert(isInteger(chunkSize) and chunkSize > 0, "Maximum chunk bytes must be a positive integer")
	local chunks = {}
	local sourceLength = buffer.len(source)
	for offset = 0, sourceLength - 1, chunkSize do
		local length = math.min(chunkSize, sourceLength - offset)
		local chunk = buffer.create(length)
		buffer.copy(chunk, 0, source, offset, length)
		table.insert(chunks, chunk)
	end
	return chunks
end

return table.freeze(NetworkProtocol)
