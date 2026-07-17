local TerritoryPresentation = {}
TerritoryPresentation.__index = TerritoryPresentation

local DEFAULT_DURATION = 0.10
local DEFAULT_MAX_CELLS_PER_FRAME = 4096
local DEFAULT_CATCH_UP_CELLS_PER_FRAME = 8192
local DEFAULT_CATCH_UP_THRESHOLD = 12000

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
			self._nextVersion += 1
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
		local total = #batch.entries
		local progress = math.min(1, batch.elapsed / batch.duration)
		local due = math.min(total, math.floor(total * progress + 0.000001))
		while batch.cursor < due and budget > 0 do
			batch.cursor += 1
			self._pendingTokens -= 1
			budget -= 1
			consumed += 1
			local entry = batch.entries[batch.cursor]
			if self._versions[entry.index] == entry.version then
				self._versions[entry.index] = nil
				if self._applyCell(entry.index, entry.ownerId) then table.insert(revealed, entry.index) end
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
