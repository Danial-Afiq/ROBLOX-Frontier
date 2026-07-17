local TerritoryWorld = {}
TerritoryWorld.__index = TerritoryWorld

local function isInteger(value: any): boolean
	return type(value) == "number" and value == value and value % 1 == 0
end

function TerritoryWorld.new(width: number, height: number)
	assert(isInteger(width) and width > 0, "Width must be a positive integer")
	assert(isInteger(height) and height > 0, "Height must be a positive integer")

	return setmetatable({
		_width = width,
		_height = height,
		_owners = buffer.create(width * height),
		_ownedCounts = {},
	}, TerritoryWorld)
end

function TerritoryWorld:_inBounds(x: number, y: number): boolean
	return isInteger(x) and isInteger(y) and x >= 0 and x < self._width and y >= 0 and y < self._height
end

function TerritoryWorld:_index(x: number, y: number): number
	return y * self._width + x
end

function TerritoryWorld:GetOwnerId(x: number, y: number): number?
	if not self:_inBounds(x, y) then return nil end
	return buffer.readu8(self._owners, self:_index(x, y))
end

function TerritoryWorld:GetOwnerIdByIndex(index: number): number?
	if not isInteger(index) or index < 0 or index >= self._width * self._height then return nil end
	return buffer.readu8(self._owners, index)
end

function TerritoryWorld:SetOwnerIdByIndex(index: number, ownerId: number): boolean
	if not isInteger(index) or index < 0 or index >= self._width * self._height then return false end
	if not isInteger(ownerId) or ownerId < 0 or ownerId > 255 then return false end
	local previousOwnerId = buffer.readu8(self._owners, index)
	if previousOwnerId == ownerId then return false end
	buffer.writeu8(self._owners, index, ownerId)
	if previousOwnerId > 0 then
		self._ownedCounts[previousOwnerId] = math.max(0, (self._ownedCounts[previousOwnerId] or 0) - 1)
	end
	if ownerId > 0 then self._ownedCounts[ownerId] = (self._ownedCounts[ownerId] or 0) + 1 end
	return true
end

function TerritoryWorld:LoadSnapshot(source: buffer)
	assert(typeof(source) == "buffer", "Snapshot must be a buffer")
	local cellCount = self._width * self._height
	assert(buffer.len(source) == cellCount, "Snapshot size does not match this world")
	buffer.copy(self._owners, 0, source, 0, cellCount)
	table.clear(self._ownedCounts)
	for index = 0, cellCount - 1 do
		local ownerId = buffer.readu8(self._owners, index)
		if ownerId > 0 then self._ownedCounts[ownerId] = (self._ownedCounts[ownerId] or 0) + 1 end
	end
end

function TerritoryWorld:GetOwnersBuffer(): buffer
	return self._owners
end

function TerritoryWorld:IsNeutral(x: number, y: number): boolean
	return self:GetOwnerId(x, y) == 0
end

function TerritoryWorld:TryClaim(ownerId: number, x: number, y: number): boolean
	assert(isInteger(ownerId) and ownerId >= 1 and ownerId <= 255, "OwnerId must be an integer from 1 to 255")
	if not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	if buffer.readu8(self._owners, index) ~= 0 then return false end
	buffer.writeu8(self._owners, index, ownerId)
	self._ownedCounts[ownerId] = (self._ownedCounts[ownerId] or 0) + 1
	return true
end

function TerritoryWorld:TryTransfer(expectedOwnerId: number, newOwnerId: number, x: number, y: number): boolean
	assert(isInteger(expectedOwnerId) and expectedOwnerId >= 1 and expectedOwnerId <= 255, "Invalid expected owner ID")
	assert(isInteger(newOwnerId) and newOwnerId >= 1 and newOwnerId <= 255, "Invalid new owner ID")
	if expectedOwnerId == newOwnerId or not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	if buffer.readu8(self._owners, index) ~= expectedOwnerId then return false end
	buffer.writeu8(self._owners, index, newOwnerId)
	self._ownedCounts[expectedOwnerId] = math.max(0, (self._ownedCounts[expectedOwnerId] or 0) - 1)
	self._ownedCounts[newOwnerId] = (self._ownedCounts[newOwnerId] or 0) + 1
	return true
end

function TerritoryWorld:GetOwnedCount(ownerId: number): number
	return self._ownedCounts[ownerId] or 0
end

function TerritoryWorld:GetWidth(): number return self._width end
function TerritoryWorld:GetHeight(): number return self._height end

return table.freeze(TerritoryWorld)
