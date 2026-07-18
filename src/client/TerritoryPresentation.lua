local TerritoryPresentation = {}
TerritoryPresentation.__index = TerritoryPresentation

local DEFAULT_DURATION = 0.10
local DEFAULT_MAX_CELLS_PER_FRAME = 4096
local DEFAULT_CATCH_UP_CELLS_PER_FRAME = 8192
local DEFAULT_CATCH_UP_THRESHOLD = 12000
local TRANSITION_RECORD_BYTES = 5
local MAX_U32 = 0xffffffff

function TerritoryPresentation.new(config)
	assert(type(config) == "table", "TerritoryPresentation config is required")
	assert(type(config.ApplyCell) == "function", "ApplyCell is required")
	assert(type(config.OnReveal) == "function", "OnReveal is required")
	local self = setmetatable({}, TerritoryPresentation)
	self._applyCell = config.ApplyCell
	self._onReveal = config.OnReveal
	self._defaultDuration = config.DefaultDuration or DEFAULT_DURATION
	self._maxCellsPerFrame = config.MaxCellsPerFrame or DEFAULT_MAX_CELLS_PER_FRAME
	self._catchUpCellsPerFrame = config.CatchUpCellsPerFrame or DEFAULT_CATCH_UP_CELLS_PER_FRAME
	self._catchUpThreshold = config.CatchUpThreshold or DEFAULT_CATCH_UP_THRESHOLD
	self._batches = {}
	self._versions = {}
	self._nextVersion = 0
	self._pendingTokens = 0
	return self
end

function TerritoryPresentation:Clear()
	table.clear(self._batches)
	table.clear(self._versions)
	self._pendingTokens = 0
end

function TerritoryPresentation:Queue(changes, duration)
	if #changes == 0 then return end
	local entries = table.create(#changes)
	for _, change in changes do
		local index = change.index
		local ownerId = change.ownerId
		if type(index) == "number" and index % 1 == 0 and index >= 0
			and type(ownerId) == "number" and ownerId % 1 == 0 and ownerId >= 0 and ownerId <= 255 then
			self._nextVersion = (self._nextVersion + 1) % MAX_U32
			if self._nextVersion == 0 then self._nextVersion = 1 end
			local version = self._nextVersion
			self._versions[index] = version
			table.insert(entries, { index = index, ownerId = ownerId, version = version })
		end
	end
	if #entries == 0 then return end
	table.insert(self._batches, {
		entries = entries,
		cursor = 0,
		elapsed = 0,
		duration = math.clamp(duration or self._defaultDuration, 1 / 240, 0.25),
	})
	self._pendingTokens += #entries
end

-- Keeps packed network transitions packed until the exact frame on which they
-- are revealed. This avoids allocating one Luau table per captured cell during
-- large 100-bot battles.
function TerritoryPresentation:QueueEncodedTransitions(encoded, duration, cellCount)
	if typeof(encoded) ~= "buffer" then return false, "Transitions must be a buffer" end
	if type(cellCount) ~= "number" or cellCount % 1 ~= 0 or cellCount < 0 then
		return false, "Cell count must be a non-negative integer"
	end
	if buffer.len(encoded) % TRANSITION_RECORD_BYTES ~= 0 then
		return false, "Malformed transition buffer"
	end
	local count = buffer.len(encoded) / TRANSITION_RECORD_BYTES
	if count == 0 then return true end
	local versions = buffer.create(count * 4)
	for ordinal = 0, count - 1 do
		local offset = ordinal * TRANSITION_RECORD_BYTES
		local index = buffer.readu32(encoded, offset)
		if index >= cellCount then return false, "Transition is out of bounds" end
		self._nextVersion = (self._nextVersion + 1) % MAX_U32
		if self._nextVersion == 0 then self._nextVersion = 1 end
		self._versions[index] = self._nextVersion
		buffer.writeu32(versions, ordinal * 4, self._nextVersion)
	end
	table.insert(self._batches, {
		encoded = encoded,
		versions = versions,
		count = count,
		cursor = 0,
		elapsed = 0,
		duration = math.clamp(duration or self._defaultDuration, 1 / 240, 0.25),
	})
	self._pendingTokens += count
	return true
end

function TerritoryPresentation:Step(deltaTime)
	if #self._batches == 0 then return 0 end
	for _, batch in self._batches do batch.elapsed += math.max(0, deltaTime) end

	local budget = if self._pendingTokens >= self._catchUpThreshold
		then self._catchUpCellsPerFrame
		else self._maxCellsPerFrame
	local revealed = {}
	local consumed = 0
	local batchIndex = 1
	while batchIndex <= #self._batches and budget > 0 do
		local batch = self._batches[batchIndex]
		local total = batch.count or #batch.entries
		local progress = math.min(1, batch.elapsed / batch.duration)
		local due = math.min(total, math.floor(total * progress + 0.000001))
		while batch.cursor < due and budget > 0 do
			batch.cursor += 1
			self._pendingTokens -= 1
			budget -= 1
			consumed += 1
			local index, ownerId, version
			if batch.encoded then
				local ordinal = batch.cursor - 1
				local offset = ordinal * TRANSITION_RECORD_BYTES
				index = buffer.readu32(batch.encoded, offset)
				ownerId = buffer.readu8(batch.encoded, offset + 4)
				version = buffer.readu32(batch.versions, ordinal * 4)
			else
				local entry = batch.entries[batch.cursor]
				index, ownerId, version = entry.index, entry.ownerId, entry.version
			end
			if self._versions[index] == version then
				self._versions[index] = nil
				if self._applyCell(index, ownerId) then table.insert(revealed, index) end
			end
		end
		if batch.cursor >= total then
			table.remove(self._batches, batchIndex)
		else
			batchIndex += 1
		end
	end
	if #revealed > 0 then self._onReveal(revealed) end
	return consumed
end

function TerritoryPresentation:GetPendingCount(): number
	return self._pendingTokens
end

return table.freeze(TerritoryPresentation)
