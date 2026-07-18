local TerritoryWorld = {}
TerritoryWorld.__index = TerritoryWorld

local DIRECTIONS = {
	{ -1, 0 },
	{ 1, 0 },
	{ 0, -1 },
	{ 0, 1 },
}

local function isInteger(value: any): boolean
	return type(value) == "number" and value == value and value % 1 == 0
end

local function assertOwnerId(ownerId: number, message: string)
	assert(isInteger(ownerId) and ownerId >= 1 and ownerId <= 255, message)
end

function TerritoryWorld.new(width: number, height: number)
	assert(isInteger(width) and width > 0, "Width must be a positive integer")
	assert(isInteger(height) and height > 0, "Height must be a positive integer")

	return setmetatable({
		_width = width,
		_height = height,
		_cellCount = width * height,
		_owners = buffer.create(width * height),
		_ownedCounts = {},
		_borderSets = {},
		_borderCounts = {},
		_lastTileChanges = {},
		_currentTick = 0,
		_refreshVisited = buffer.create(width * height * 4),
		_refreshGeneration = 0,
	}, TerritoryWorld)
end

function TerritoryWorld:_inBounds(x: number, y: number): boolean
	return isInteger(x) and isInteger(y) and x >= 0 and x < self._width and y >= 0 and y < self._height
end

function TerritoryWorld:_index(x: number, y: number): number
	return y * self._width + x
end

function TerritoryWorld:_setBorder(ownerId: number, index: number, shouldBeBorder: boolean)
	local borderSet = self._borderSets[ownerId]
	if borderSet == nil then
		if not shouldBeBorder then return end
		borderSet = {}
		self._borderSets[ownerId] = borderSet
	end
	local wasBorder = borderSet[index] == true
	if wasBorder == shouldBeBorder then return end
	if shouldBeBorder then
		borderSet[index] = true
		self._borderCounts[ownerId] = (self._borderCounts[ownerId] or 0) + 1
	else
		borderSet[index] = nil
		self._borderCounts[ownerId] = math.max(0, (self._borderCounts[ownerId] or 0) - 1)
	end
end

function TerritoryWorld:_refreshBorderStatus(index: number)
	local ownerId = buffer.readu8(self._owners, index)
	if ownerId == 0 then return end
	local x = index % self._width
	local y = math.floor(index / self._width)
	local isBorder = false
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction[1], y + direction[2]
		if self:_inBounds(nx, ny) and buffer.readu8(self._owners, self:_index(nx, ny)) ~= ownerId then
			isBorder = true
			break
		end
	end
	self:_setBorder(ownerId, index, isBorder)
end

function TerritoryWorld:_refreshBordersAroundIndex(index: number)
	self:_refreshBorderStatus(index)
	local x = index % self._width
	local y = math.floor(index / self._width)
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction[1], y + direction[2]
		if self:_inBounds(nx, ny) then self:_refreshBorderStatus(self:_index(nx, ny)) end
	end
end

function TerritoryWorld:_markChanged(previousOwnerId: number, newOwnerId: number)
	if previousOwnerId > 0 then self._lastTileChanges[previousOwnerId] = self._currentTick end
	if newOwnerId > 0 then self._lastTileChanges[newOwnerId] = self._currentTick end
end

function TerritoryWorld:_nextRefreshGeneration(): number
	if self._refreshGeneration >= 0xFFFFFFFF then
		buffer.fill(self._refreshVisited, 0)
		self._refreshGeneration = 1
	else
		self._refreshGeneration += 1
	end
	return self._refreshGeneration
end

function TerritoryWorld:SetCurrentTick(tick: number)
	assert(isInteger(tick) and tick >= 0, "Current tick must be a non-negative integer")
	self._currentTick = tick
end

function TerritoryWorld:GetCurrentTick(): number return self._currentTick end

function TerritoryWorld:GetOwnerId(x: number, y: number): number?
	if not self:_inBounds(x, y) then return nil end
	return buffer.readu8(self._owners, self:_index(x, y))
end

function TerritoryWorld:GetOwnerIdByIndex(index: number): number?
	if not isInteger(index) or index < 0 or index >= self._cellCount then return nil end
	return buffer.readu8(self._owners, index)
end

-- Server replication reads this buffer but never mutates it directly.
function TerritoryWorld:GetOwnersBuffer(): buffer
	return self._owners
end

function TerritoryWorld:IsNeutral(x: number, y: number): boolean
	return self:GetOwnerId(x, y) == 0
end

function TerritoryWorld:TryClaim(ownerId: number, x: number, y: number): boolean
	assertOwnerId(ownerId, "OwnerId must be an integer from 1 to 255")
	if not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	if buffer.readu8(self._owners, index) ~= 0 then return false end
	buffer.writeu8(self._owners, index, ownerId)
	self._ownedCounts[ownerId] = (self._ownedCounts[ownerId] or 0) + 1
	self:_markChanged(0, ownerId)
	self:_refreshBordersAroundIndex(index)
	return true
end

function TerritoryWorld:TryTransfer(expectedOwnerId: number, newOwnerId: number, x: number, y: number): boolean
	assertOwnerId(expectedOwnerId, "Invalid expected owner ID")
	assertOwnerId(newOwnerId, "Invalid new owner ID")
	if expectedOwnerId == newOwnerId or not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	if buffer.readu8(self._owners, index) ~= expectedOwnerId then return false end
	self:_setBorder(expectedOwnerId, index, false)
	buffer.writeu8(self._owners, index, newOwnerId)
	self._ownedCounts[expectedOwnerId] = math.max(0, (self._ownedCounts[expectedOwnerId] or 0) - 1)
	self._ownedCounts[newOwnerId] = (self._ownedCounts[newOwnerId] or 0) + 1
	self:_markChanged(expectedOwnerId, newOwnerId)
	self:_refreshBordersAroundIndex(index)
	return true
end

-- Atomically validates and transfers one connected ownership component. Border
-- status is rebuilt only after all owner bytes have changed, avoiding repeated
-- intermediate border work during a large annexation.
function TerritoryWorld:TransferComponent(expectedOwnerId: number, newOwnerId: number, indices): boolean
	assertOwnerId(expectedOwnerId, "Invalid expected owner ID")
	assertOwnerId(newOwnerId, "Invalid new owner ID")
	if expectedOwnerId == newOwnerId or type(indices) ~= "table" or #indices == 0 then return false end
	for _, index in indices do
		if not isInteger(index) or index < 0 or index >= self._cellCount
			or buffer.readu8(self._owners, index) ~= expectedOwnerId then
			return false
		end
	end

	for _, index in indices do
		self:_setBorder(expectedOwnerId, index, false)
		buffer.writeu8(self._owners, index, newOwnerId)
	end
	self._ownedCounts[expectedOwnerId] = math.max(0, (self._ownedCounts[expectedOwnerId] or 0) - #indices)
	self._ownedCounts[newOwnerId] = (self._ownedCounts[newOwnerId] or 0) + #indices
	self:_markChanged(expectedOwnerId, newOwnerId)

	local generation = self:_nextRefreshGeneration()
	for _, changedIndex in indices do
		local x = changedIndex % self._width
		local y = math.floor(changedIndex / self._width)
		if buffer.readu32(self._refreshVisited, changedIndex * 4) ~= generation then
			buffer.writeu32(self._refreshVisited, changedIndex * 4, generation)
			self:_refreshBorderStatus(changedIndex)
		end
		for _, direction in DIRECTIONS do
			local nx, ny = x + direction[1], y + direction[2]
			if self:_inBounds(nx, ny) then
				local neighborIndex = self:_index(nx, ny)
				if buffer.readu32(self._refreshVisited, neighborIndex * 4) ~= generation then
					buffer.writeu32(self._refreshVisited, neighborIndex * 4, generation)
					self:_refreshBorderStatus(neighborIndex)
				end
			end
		end
	end
	return true
end

-- Returned border sets are authoritative read-only views for server systems.
function TerritoryWorld:GetBorderSet(ownerId: number)
	return self._borderSets[ownerId] or {}
end

function TerritoryWorld:GetBorderCount(ownerId: number): number
	return self._borderCounts[ownerId] or 0
end

function TerritoryWorld:GetLastTileChangeTick(ownerId: number): number
	return self._lastTileChanges[ownerId] or -1
end

function TerritoryWorld:GetOwnedCount(ownerId: number): number
	return self._ownedCounts[ownerId] or 0
end

function TerritoryWorld:GetWidth(): number return self._width end
function TerritoryWorld:GetHeight(): number return self._height end

return table.freeze(TerritoryWorld)
