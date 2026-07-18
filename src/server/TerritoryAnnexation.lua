local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

local TerritoryAnnexation = {}
TerritoryAnnexation.__index = TerritoryAnnexation

local DIRECTIONS_4 = {
	{ -1, 0 },
	{ 1, 0 },
	{ 0, -1 },
	{ 0, 1 },
}

local function isOwnerId(value: any): boolean
	return type(value) == "number" and value % 1 == 0 and value >= 1 and value <= 255
end

local function containsBox(outer, inner): boolean
	return outer.minX <= inner.minX and outer.minY <= inner.minY
		and outer.maxX >= inner.maxX and outer.maxY >= inner.maxY
end

function TerritoryAnnexation.new(config)
	assert(type(config) == "table", "TerritoryAnnexation config must be a table")
	assert(config.World, "World is required")
	assert(config.MapData, "MapData is required")
	local width, height = config.MapData.Width, config.MapData.Height
	local self = setmetatable({}, TerritoryAnnexation)
	self._world = config.World
	self._mapData = config.MapData
	self._combatManager = config.CombatManager
	self._isFriendly = config.IsFriendly or function() return false end
	self._width = width
	self._height = height
	self._cellCount = width * height
	self._intervalTicks = config.ClusterIntervalTicks or GameConfig.AnnexClusterIntervalTicks
	self._tinyOwnerThreshold = config.TinyOwnerThreshold or GameConfig.AnnexTinyOwnerThreshold
	self._maxOwnerChecksPerTick = config.MaxOwnerChecksPerTick or GameConfig.AnnexMaxOwnerChecksPerTick
	self._timeBudgetSeconds = (config.TimeBudgetMilliseconds or GameConfig.AnnexTimeBudgetMilliseconds) / 1000
	self._slowCheckSeconds = (config.SlowCheckWarningMilliseconds or GameConfig.AnnexSlowCheckWarningMilliseconds) / 1000
	self._owners = {}
	self._ownerOrder = {}
	self._ownerCursor = 1
	-- OpenFront-style shared traversal scratch. Generation stamps avoid clearing
	-- a full-map visited buffer before every player's cluster calculation.
	self._visited = buffer.create(self._cellCount * 4)
	self._generation = 0
	self._stack = {}
	self._lastScannedOwners = 0
	self._lastVisitedBorderTiles = 0
	self._lastTransferredCells = 0
	return self
end

function TerritoryAnnexation:RegisterOwner(ownerId: number, simulation)
	assert(isOwnerId(ownerId), "Owner ID must be an integer from 1 to 255")
	assert(simulation ~= nil, "Owner simulation is required")
	if self._owners[ownerId] == nil then
		table.insert(self._ownerOrder, ownerId)
		table.sort(self._ownerOrder)
	end
	self._owners[ownerId] = {
		simulation = simulation,
		-- Numeric owner IDs provide a deterministic equivalent of OpenFront's
		-- hashed per-player phase offset.
		lastCalc = self._world:GetCurrentTick() + (ownerId % self._intervalTicks),
	}
end

function TerritoryAnnexation:_inBounds(x: number, y: number): boolean
	return x >= 0 and x < self._width and y >= 0 and y < self._height
end

function TerritoryAnnexation:_nextGeneration(): number
	if self._generation >= 0xFFFFFFFF then
		buffer.fill(self._visited, 0)
		self._generation = 1
	else
		self._generation += 1
	end
	return self._generation
end

function TerritoryAnnexation:_isVisited(index: number, generation: number): boolean
	return buffer.readu32(self._visited, index * 4) == generation
end

function TerritoryAnnexation:_markVisited(index: number, generation: number)
	buffer.writeu32(self._visited, index * 4, generation)
end

function TerritoryAnnexation:_isOnMapEdge(index: number): boolean
	local x = index % self._width
	local y = math.floor(index / self._width)
	return x == 0 or x == self._width - 1 or y == 0 or y == self._height - 1
end

-- Our runtime terrain data does not distinguish oceans from lakes. Until naval
-- mechanics exist, all static water adjacency receives OpenFront's shoreline
-- protection.
function TerritoryAnnexation:_isShore(index: number): boolean
	local x = index % self._width
	local y = math.floor(index / self._width)
	local terrain = self._mapData.GetTerrainType(x, y)
	if terrain == nil or terrain < 1 or terrain > 3 then return false end
	for _, direction in DIRECTIONS_4 do
		local nx, ny = x + direction[1], y + direction[2]
		if self:_inBounds(nx, ny) and self._mapData.GetTerrainType(nx, ny) == 0 then return true end
	end
	return false
end

function TerritoryAnnexation:_boundingBox(tiles)
	local minX, minY = math.huge, math.huge
	local maxX, maxY = -math.huge, -math.huge
	for _, index in tiles do
		local x = index % self._width
		local y = math.floor(index / self._width)
		minX, minY = math.min(minX, x), math.min(minY, y)
		maxX, maxY = math.max(maxX, x), math.max(maxY, y)
	end
	return { minX = minX, minY = minY, maxX = maxX, maxY = maxY }
end

function TerritoryAnnexation:_calculateClusters(ownerId: number)
	local borderSet = self._world:GetBorderSet(ownerId)
	if self._world:GetBorderCount(ownerId) == 0 then return {} end
	local generation = self:_nextGeneration()
	local clusters = {}
	for startIndex in borderSet do
		if self:_isVisited(startIndex, generation) then continue end
		local cluster = {}
		local minIndex = startIndex
		table.clear(self._stack)
		self:_markVisited(startIndex, generation)
		table.insert(self._stack, startIndex)
		while #self._stack > 0 do
			local index = table.remove(self._stack)
			table.insert(cluster, index)
			minIndex = math.min(minIndex, index)
			local x = index % self._width
			local y = math.floor(index / self._width)
			for dy = -1, 1 do
				for dx = -1, 1 do
					if dx == 0 and dy == 0 then continue end
					local nx, ny = x + dx, y + dy
					if self:_inBounds(nx, ny) then
						local neighborIndex = ny * self._width + nx
						if borderSet[neighborIndex] and not self:_isVisited(neighborIndex, generation) then
							self:_markVisited(neighborIndex, generation)
							table.insert(self._stack, neighborIndex)
						end
					end
				end
			end
		end
		cluster.minIndex = minIndex
		table.insert(clusters, cluster)
	end
	return clusters
end

function TerritoryAnnexation:_surroundedBySamePlayer(ownerId: number, cluster, clusterBox): number?
	local enemies = {}
	local enemyCount = 0
	local minX, minY = math.huge, math.huge
	local maxX, maxY = -math.huge, -math.huge
	for _, index in cluster do
		if self:_isShore(index) or self:_isOnMapEdge(index) then return nil end
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS_4 do
			local nx, ny = x + direction[1], y + direction[2]
			local neighborOwnerId = self._world:GetOwnerId(nx, ny)
			if neighborOwnerId == 0 then return nil end
			if neighborOwnerId ~= ownerId then
				if not enemies[neighborOwnerId] then
					enemies[neighborOwnerId] = true
					enemyCount += 1
				end
				minX, minY = math.min(minX, nx), math.min(minY, ny)
				maxX, maxY = math.max(maxX, nx), math.max(maxY, ny)
			end
		end
		if enemyCount ~= 1 then return nil end
	end
	if enemyCount ~= 1 then return nil end
	local surroundingOwnerId = next(enemies)
	local enemyBox = { minX = minX, minY = minY, maxX = maxX, maxY = maxY }
	if containsBox(enemyBox, clusterBox) then return surroundingOwnerId end
	return nil
end

function TerritoryAnnexation:_isSurrounded(ownerId: number, cluster): boolean
	local hasEnemy = false
	local minX, minY = math.huge, math.huge
	local maxX, maxY = -math.huge, -math.huge
	for _, index in cluster do
		if self:_isShore(index) or self:_isOnMapEdge(index) then return false end
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS_4 do
			local nx, ny = x + direction[1], y + direction[2]
			local neighborOwnerId = self._world:GetOwnerId(nx, ny)
			if neighborOwnerId ~= nil and neighborOwnerId ~= 0 and neighborOwnerId ~= ownerId then
				hasEnemy = true
				minX, minY = math.min(minX, nx), math.min(minY, ny)
				maxX, maxY = math.max(maxX, nx), math.max(maxY, ny)
			end
		end
	end
	if not hasEnemy then return false end
	local clusterBox = self:_boundingBox(cluster)
	local enemyBox = { minX = minX, minY = minY, maxX = maxX, maxY = maxY }
	return containsBox(enemyBox, clusterBox)
end

function TerritoryAnnexation:_getCapturingOwner(ownerId: number, cluster): number?
	local neighborCounts = {}
	for _, index in cluster do
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS_4 do
			local neighborOwnerId = self._world:GetOwnerId(x + direction[1], y + direction[2])
			if neighborOwnerId ~= nil and neighborOwnerId ~= 0 and neighborOwnerId ~= ownerId
				and self._owners[neighborOwnerId] ~= nil
				and not self._isFriendly(neighborOwnerId, ownerId) then
				neighborCounts[neighborOwnerId] = (neighborCounts[neighborOwnerId] or 0) + 1
			end
		end
	end
	if next(neighborCounts) == nil then return nil end

	if self._combatManager ~= nil then
		for _, incoming in self._combatManager:GetIncomingAttackers(ownerId) do
			if neighborCounts[incoming.ownerId] ~= nil then return incoming.ownerId end
		end
	end

	local bestOwnerId = nil
	local bestCount = -1
	for neighborOwnerId, count in neighborCounts do
		if count > bestCount or (count == bestCount and (bestOwnerId == nil or neighborOwnerId < bestOwnerId)) then
			bestOwnerId = neighborOwnerId
			bestCount = count
		end
	end
	return bestOwnerId
end

function TerritoryAnnexation:_floodOwnerComponent(ownerId: number, startIndex: number)
	if self._world:GetOwnerIdByIndex(startIndex) ~= ownerId then return {} end
	local generation = self:_nextGeneration()
	local result = {}
	table.clear(self._stack)
	self:_markVisited(startIndex, generation)
	table.insert(self._stack, startIndex)
	while #self._stack > 0 do
		local index = table.remove(self._stack)
		table.insert(result, index)
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS_4 do
			local nx, ny = x + direction[1], y + direction[2]
			if self:_inBounds(nx, ny) then
				local neighborIndex = ny * self._width + nx
				if not self:_isVisited(neighborIndex, generation)
					and self._world:GetOwnerIdByIndex(neighborIndex) == ownerId then
					self:_markVisited(neighborIndex, generation)
					table.insert(self._stack, neighborIndex)
				end
			end
		end
	end
	return result
end

local function applySimulationLoss(simulation, indices, width)
	if simulation.LoseConqueredCells then return simulation:LoseConqueredCells(indices) end
	local changed = 0
	for _, index in indices do
		if simulation:LoseConqueredCell(index % width, math.floor(index / width)) then changed += 1 end
	end
	return changed
end

local function applySimulationGain(simulation, indices, width)
	if simulation.GainConqueredCells then return simulation:GainConqueredCells(indices) end
	local changed = 0
	for _, index in indices do
		if simulation:GainConqueredCell(index % width, math.floor(index / width)) then changed += 1 end
	end
	return changed
end

function TerritoryAnnexation:_removeCluster(ownerId: number, cluster)
	for _, index in cluster do
		if self._world:GetOwnerIdByIndex(index) ~= ownerId then return {} end
	end
	local capturingOwnerId = self:_getCapturingOwner(ownerId, cluster)
	if capturingOwnerId == nil then return {} end
	local firstIndex = cluster[1]
	if firstIndex == nil then return {} end
	local component = self:_floodOwnerComponent(ownerId, firstIndex)
	if #component == 0 or not self._world:TransferComponent(ownerId, capturingOwnerId, component) then return {} end

	applySimulationLoss(self._owners[ownerId].simulation, component, self._width)
	applySimulationGain(self._owners[capturingOwnerId].simulation, component, self._width)
	if self._world:GetOwnedCount(ownerId) == 0 and self._combatManager ~= nil then
		self._combatManager:OnOwnerEliminated(ownerId)
	end
	return component
end

function TerritoryAnnexation:EvaluateOwner(ownerId: number)
	if self._owners[ownerId] == nil or self._world:GetOwnedCount(ownerId) == 0 then return {} end
	local clusters = self:_calculateClusters(ownerId)
	if #clusters == 0 then return {} end

	local largestIndex = 1
	for index = 2, #clusters do
		local candidate, current = clusters[index], clusters[largestIndex]
		if #candidate > #current or (#candidate == #current and candidate.minIndex < current.minIndex) then
			largestIndex = index
		end
	end

	local changed = {}
	local largestCluster = clusters[largestIndex]
	local surroundingOwnerId = self:_surroundedBySamePlayer(
		ownerId,
		largestCluster,
		self:_boundingBox(largestCluster)
	)
	if surroundingOwnerId ~= nil and not self._isFriendly(surroundingOwnerId, ownerId) then
		for _, index in self:_removeCluster(ownerId, largestCluster) do table.insert(changed, index) end
	end

	for index, cluster in clusters do
		if index == largestIndex then continue end
		if self:_isSurrounded(ownerId, cluster) then
			for _, changedIndex in self:_removeCluster(ownerId, cluster) do
				table.insert(changed, changedIndex)
			end
		end
	end
	table.sort(changed)
	return changed
end

function TerritoryAnnexation:Step(tick: number)
	assert(type(tick) == "number" and tick % 1 == 0 and tick >= 0, "Tick must be a non-negative integer")
	self._world:SetCurrentTick(tick)
	self._lastScannedOwners = 0
	self._lastVisitedBorderTiles = 0
	self._lastTransferredCells = 0
	local changed = {}
	local ownerCount = #self._ownerOrder
	if ownerCount == 0 then return changed end
	local startedAt = os.clock()
	local inspected = 0
	local ordinal = ((self._ownerCursor - 1) % ownerCount) + 1

	while inspected < ownerCount do
		local ownerId = self._ownerOrder[ordinal]
		local record = self._owners[ownerId]
		local tileCount = self._world:GetOwnedCount(ownerId)
		local due = tileCount > 0
			and (tick - record.lastCalc > self._intervalTicks or tileCount < self._tinyOwnerThreshold)
			and self._world:GetLastTileChangeTick(ownerId) >= record.lastCalc
		if due then
			if self._lastScannedOwners >= self._maxOwnerChecksPerTick
				or (self._lastScannedOwners > 0 and os.clock() - startedAt >= self._timeBudgetSeconds) then
				self._ownerCursor = ordinal
				break
			end
			record.lastCalc = tick
			self._lastScannedOwners += 1
			self._lastVisitedBorderTiles += self._world:GetBorderCount(ownerId)
			local checkStarted = os.clock()
			local ownerChanged = self:EvaluateOwner(ownerId)
			local elapsed = os.clock() - checkStarted
			if elapsed >= self._slowCheckSeconds then
				warn(string.format(
					"Annexation check for owner %d visited %d border cells in %.2fms",
					ownerId,
					self._world:GetBorderCount(ownerId),
					elapsed * 1000
				))
			end
			self._lastTransferredCells += #ownerChanged
			for _, index in ownerChanged do table.insert(changed, index) end
		end
		inspected += 1
		ordinal = (ordinal % ownerCount) + 1
		self._ownerCursor = ordinal
	end
	table.sort(changed)
	return changed
end

function TerritoryAnnexation:GetDiagnostics()
	return {
		scannedOwners = self._lastScannedOwners,
		visitedBorderTiles = self._lastVisitedBorderTiles,
		transferredCells = self._lastTransferredCells,
	}
end

return table.freeze(TerritoryAnnexation)
