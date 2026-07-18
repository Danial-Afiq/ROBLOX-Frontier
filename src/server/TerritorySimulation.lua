local TerritorySimulation = {}
TerritorySimulation.__index = TerritorySimulation

local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

TerritorySimulation.PrototypeConfig = table.freeze({
	SpawnRadius = 4,
	TickIntervalSeconds = 0.10,
	StartingTroops = GameConfig.StartingTroops,
	NeutralAttackDivisor = 5,
	MinimumAttackFraction = 0.05,
	MaximumAttackFraction = 1.00,
	FrontierCaptureChance = 0.80,
	CaptureNeighborBonus = 0.12,
	FrontierResistanceScale = 0.25,
	ExpansionBudgetMultiplier = 0.65 * GameConfig.LandExpansionRateScale,
	TerrainPriority = GameConfig.TerrainPriority,
	TerrainDefenseMagnitude = table.freeze({ [1] = 80, [2] = 100, [3] = 120 }),
	TerrainSpeed = GameConfig.TerrainSpeed,
	TerrainTroopCost = GameConfig.TerrainTroopCost,
	TerrainMinimumTileBudgetCost = GameConfig.TerrainMinimumTileBudgetCost,
	CityTroopBonusPerLevel = 250000,
	TotalCompletedCityLevels = 0,
})

local STATE_NEUTRAL = 0
local STATE_QUEUED = 1
local STATE_OWNED = 2
local DIRECTIONS = {
	Vector2.new(-1, 0),
	Vector2.new(1, 0),
	Vector2.new(0, -1),
	Vector2.new(0, 1),
}

local function isInteger(value: any): boolean
	return type(value) == "number" and value == value and value % 1 == 0
end

local function nodeIsLess(left, right): boolean
	if left.priority == right.priority then
		return left.index < right.index
	end
	return left.priority < right.priority
end

local function heapPush(heap, node)
	table.insert(heap, node)
	local index = #heap
	while index > 1 do
		local parent = math.floor(index / 2)
		if not nodeIsLess(heap[index], heap[parent]) then break end
		heap[index], heap[parent] = heap[parent], heap[index]
		index = parent
	end
end

local function heapPop(heap)
	if #heap == 0 then return nil end
	local root = heap[1]
	local last = table.remove(heap)
	if #heap > 0 then
		heap[1] = last
		local index = 1
		while true do
			local left = index * 2
			local right = left + 1
			local smallest = index
			if left <= #heap and nodeIsLess(heap[left], heap[smallest]) then smallest = left end
			if right <= #heap and nodeIsLess(heap[right], heap[smallest]) then smallest = right end
			if smallest == index then break end
			heap[index], heap[smallest] = heap[smallest], heap[index]
			index = smallest
		end
	end
	return root
end

function TerritorySimulation.new(config)
	assert(type(config) == "table", "TerritorySimulation config must be a table")
	assert(isInteger(config.Width) and config.Width > 0, "Width must be a positive integer")
	assert(isInteger(config.Height) and config.Height > 0, "Height must be a positive integer")
	assert(isInteger(config.SpawnX) and config.SpawnX >= 0 and config.SpawnX < config.Width, "Invalid SpawnX")
	assert(isInteger(config.SpawnY) and config.SpawnY >= 0 and config.SpawnY < config.Height, "Invalid SpawnY")
	assert(type(config.GetTerrainType) == "function", "GetTerrainType must be a function")
	assert(type(config.GetLandComponentId) == "function", "GetLandComponentId must be a function")

	local terrain = config.GetTerrainType(config.SpawnX, config.SpawnY)
	local component = config.GetLandComponentId(config.SpawnX, config.SpawnY)
	assert(terrain ~= nil and terrain >= 1 and terrain <= 3, "Spawn cell must be valid land")
	assert(component ~= nil and component > 0, "Spawn cell must have a land component")

	local prototype = TerritorySimulation.PrototypeConfig
	local self = setmetatable({}, TerritorySimulation)
	self._width = config.Width
	self._height = config.Height
	self._spawnX = config.SpawnX
	self._spawnY = config.SpawnY
	self._spawnIndex = config.SpawnY * config.Width + config.SpawnX
	self._capitalComponent = component
	self._getTerrainType = config.GetTerrainType
	self._getLandComponentId = config.GetLandComponentId
	self._canClaimCell = config.CanClaimCell or function() return true end
	self._claimCell = config.ClaimCell or function() return true end
	self._ownerId = config.OwnerId
	self._getCellOwnerId = config.GetCellOwnerId
	self._seed = config.Seed or self._spawnIndex
	self._config = config.PrototypeConfig or prototype
	self._states = buffer.create(config.Width * config.Height)
	self._frontier = {}
	self._queuedVersions = {}
	self._nextVersion = 0
	self._liveFrontierCount = 0
	self._ownedBorder = {}
	self._ownedBorderCount = 0
	self._combatBorder = {}
	self._ownedCount = 0
	self._ownedSumX = 0
	self._ownedSumY = 0
	self._spawnClaimed = false
	self._attackActive = false
	self._attackGeneration = 0
	self._simulationTick = 0
	self._randomState = 1
	self._attackFraction = 1 / self._config.NeutralAttackDivisor
	self._availableTroops = self._config.StartingTroops
	self._activeAttackTroops = 0
	self._lastRegenerationAmount = 0
	self._maxTroops = 0
	self._capacityDirty = true
	self._diagnosticClaims = if config.EnableDiagnostics then {} else nil
	self:_recalculateMaxTroops()
	return self
end

function TerritorySimulation:_resetAttackRandom()
	local seed = bit32.band(self._seed + self._attackGeneration * 2654435761, 0xFFFFFFFF)
	self._randomState = if seed == 0 then 0x6D2B79F5 else seed
end

function TerritorySimulation:_nextRandomInteger(maximumInclusive: number): number
	local state = self._randomState
	state = bit32.bxor(state, bit32.lshift(state, 13))
	state = bit32.bxor(state, bit32.rshift(state, 17))
	state = bit32.bxor(state, bit32.lshift(state, 5))
	state = bit32.band(state, 0xFFFFFFFF)
	if state == 0 then state = 0x6D2B79F5 end
	self._randomState = state
	return bit32.band(state, 0x7FFFFFFF) % (maximumInclusive + 1)
end

function TerritorySimulation:_recalculateMaxTroops()
	local cityBonus = self._config.TotalCompletedCityLevels * self._config.CityTroopBonusPerLevel
	self._maxTroops = 2 * (math.pow(self._ownedCount, 0.6) * 1000 + 50000) + cityBonus
	self._availableTroops = math.clamp(self._availableTroops, 0, self._maxTroops)
	self._capacityDirty = false
end

function TerritorySimulation:_regenerateAvailableTroops()
	if self._capacityDirty then self:_recalculateMaxTroops() end
	local available = math.clamp(self._availableTroops, 0, self._maxTroops)
	local capacityRatio = math.max(0, 1 - available / self._maxTroops)
	local growthThisTick = (
		GameConfig.TroopGrowthBasePerTick
			+ math.pow(available, GameConfig.TroopGrowthReserveExponent) / GameConfig.TroopGrowthReserveDivisor
	) * capacityRatio
	self._availableTroops = math.clamp(available + growthThisTick, 0, self._maxTroops)
	self._lastRegenerationAmount = self._availableTroops - available
end

function TerritorySimulation:_recordClaim(index: number)
	if self._diagnosticClaims ~= nil then table.insert(self._diagnosticClaims, index) end
end

function TerritorySimulation:_inBounds(x: number, y: number): boolean
	return x >= 0 and x < self._width and y >= 0 and y < self._height
end

function TerritorySimulation:_index(x: number, y: number): number
	return y * self._width + x
end

function TerritorySimulation:_isNeutralLand(x: number, y: number): boolean
	if not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	local state = buffer.readu8(self._states, index)
	if state == STATE_OWNED then return false end
	if not self._canClaimCell(x, y) then return false end
	local terrain = self._getTerrainType(x, y)
	return terrain ~= nil and terrain >= 1 and terrain <= 3
		and self._getLandComponentId(x, y) == self._capitalComponent
end

function TerritorySimulation:_ownedNeighborCount(x: number, y: number): number
	local count = 0
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		if self:_inBounds(nx, ny) and buffer.readu8(self._states, self:_index(nx, ny)) == STATE_OWNED then
			count += 1
		end
	end
	return count
end

function TerritorySimulation:_setOwnedBorder(index: number, shouldBeBorder: boolean)
	local wasBorder = self._ownedBorder[index] == true
	if wasBorder == shouldBeBorder then return end
	if shouldBeBorder then
		self._ownedBorder[index] = true
		self._ownedBorderCount += 1
	else
		self._ownedBorder[index] = nil
		self._ownedBorderCount -= 1
	end
end

function TerritorySimulation:_refreshOwnedBorder(x: number, y: number)
	if not self:_inBounds(x, y) then return end
	local index = self:_index(x, y)
	if buffer.readu8(self._states, index) ~= STATE_OWNED then
		self:_setOwnedBorder(index, false)
		return
	end
	local hasNeutralNeighbor = false
	for _, direction in DIRECTIONS do
		if self:_isNeutralLand(x + direction.X, y + direction.Y) then
			hasNeutralNeighbor = true
			break
		end
	end
	self:_setOwnedBorder(index, hasNeutralNeighbor)
end

function TerritorySimulation:_refreshCombatBorder(x: number, y: number)
	if self._ownerId == nil or self._getCellOwnerId == nil or not self:_inBounds(x, y) then return end
	local index = self:_index(x, y)
	if buffer.readu8(self._states, index) ~= STATE_OWNED then
		self._combatBorder[index] = nil
		return
	end
	local bordersEnemy = false
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		if self:_inBounds(nx, ny) then
			local ownerId = self._getCellOwnerId(nx, ny)
			if ownerId ~= nil and ownerId > 0 and ownerId ~= self._ownerId then
				bordersEnemy = true
				break
			end
		end
	end
	self._combatBorder[index] = if bordersEnemy then true else nil
end

function TerritorySimulation:_refreshBordersAround(x: number, y: number)
	self:_refreshOwnedBorder(x, y)
	self:_refreshCombatBorder(x, y)
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		self:_refreshOwnedBorder(nx, ny)
		self:_refreshCombatBorder(nx, ny)
	end
end

function TerritorySimulation:_cellResistance(index: number): number
	local x = index % self._width
	local y = math.floor(index / self._width)
	local coarseX = math.floor(x / 7)
	local coarseY = math.floor(y / 7)
	local coarseHash = bit32.bxor(
		bit32.band(coarseX * 73856093, 0xFFFFFFFF),
		bit32.band(coarseY * 19349663, 0xFFFFFFFF),
		bit32.band(self._seed * 83492791, 0xFFFFFFFF)
	)
	local fineHash = bit32.bxor(
		bit32.band(x * 374761393, 0xFFFFFFFF),
		bit32.band(y * 668265263, 0xFFFFFFFF),
		bit32.band(self._seed * 2246822519, 0xFFFFFFFF)
	)
	local coarse = bit32.band(coarseHash, 0x7FFFFFFF) % 17
	local fine = bit32.band(fineHash, 0x7FFFFFFF) % 7
	return (coarse + fine * 0.45) * self._config.FrontierResistanceScale
end

function TerritorySimulation:_priority(index: number, ownedNeighbors: number, terrain: number): number
	local randomFactor = self:_nextRandomInteger(6)
	local terrainPriority = self._config.TerrainPriority[terrain]
	return (randomFactor + 10) * (1 - ownedNeighbors * 0.5 + terrainPriority / 2)
		+ self._simulationTick
		+ self:_cellResistance(index)
end

function TerritorySimulation:_enqueueOrRefresh(x: number, y: number)
	if not self:_isNeutralLand(x, y) then return end
	local index = self:_index(x, y)
	if self._deferredThisTick ~= nil and self._deferredThisTick[index] then return end
	local state = buffer.readu8(self._states, index)
	local ownedNeighbors = self:_ownedNeighborCount(x, y)
	if ownedNeighbors == 0 then return end
	local terrain = self._getTerrainType(x, y)
	if terrain == nil or self._config.TerrainPriority[terrain] == nil then return end

	if state == STATE_NEUTRAL then
		buffer.writeu8(self._states, index, STATE_QUEUED)
		self._liveFrontierCount += 1
	elseif state ~= STATE_QUEUED then
		return
	end

	self._nextVersion += 1
	local version = self._nextVersion
	self._queuedVersions[index] = version
	heapPush(self._frontier, {
		index = index,
		x = x,
		y = y,
		version = version,
		priority = self:_priority(index, ownedNeighbors, terrain),
	})
end

function TerritorySimulation:_clearFrontier()
	for index in self._queuedVersions do
		if buffer.readu8(self._states, index) == STATE_QUEUED then
			buffer.writeu8(self._states, index, STATE_NEUTRAL)
		end
	end
	table.clear(self._queuedVersions)
	table.clear(self._frontier)
	self._liveFrontierCount = 0
end

function TerritorySimulation:_seedFrontier()
	self:_clearFrontier()
	local borderIndices = {}
	for index in self._ownedBorder do table.insert(borderIndices, index) end
	table.sort(borderIndices)
	for _, index in borderIndices do
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS do
			self:_enqueueOrRefresh(x + direction.X, y + direction.Y)
		end
	end
end

function TerritorySimulation:_rebuildHeap()
	table.clear(self._frontier)
	local queued = {}
	for index in self._queuedVersions do table.insert(queued, index) end
	table.sort(queued)
	for _, index in queued do
		local x = index % self._width
		local y = math.floor(index / self._width)
		self:_enqueueOrRefresh(x, y)
	end
end

function TerritorySimulation:_popValidFrontier()
	local rebuilt = false
	while true do
		local node = heapPop(self._frontier)
		if node == nil then
			if self._liveFrontierCount > 0 and not rebuilt then
				rebuilt = true
				self:_rebuildHeap()
				continue
			end
			return nil
		end
		if self._queuedVersions[node.index] ~= node.version then continue end
		if buffer.readu8(self._states, node.index) ~= STATE_QUEUED then continue end
		if not self:_isNeutralLand(node.x, node.y) or self:_ownedNeighborCount(node.x, node.y) == 0 then
			self._queuedVersions[node.index] = nil
			buffer.writeu8(self._states, node.index, STATE_NEUTRAL)
			self._liveFrontierCount -= 1
			continue
		end
		return node
	end
end

function TerritorySimulation:_finishAttack(returnSurvivors: boolean)
	if returnSurvivors and self._activeAttackTroops > 0 then
		self._availableTroops = math.min(self._maxTroops, self._availableTroops + self._activeAttackTroops)
	end
	self._activeAttackTroops = 0
	self._attackActive = false
	self:_clearFrontier()
end

function TerritorySimulation:ClaimSpawn(): { number }
	if self._spawnClaimed then return {} end
	self._spawnClaimed = true
	local radius = self._config.SpawnRadius
	local radiusSquared = radius * radius
	local queue = { self._spawnIndex }
	local seen = { [self._spawnIndex] = true }
	local head = 1
	local claimed = {}
	while head <= #queue do
		local index = queue[head]
		head += 1
		local x = index % self._width
		local y = math.floor(index / self._width)
		local dx, dy = x - self._spawnX, y - self._spawnY
		if dx * dx + dy * dy <= radiusSquared and self:_isNeutralLand(x, y) and self._claimCell(x, y) then
			buffer.writeu8(self._states, index, STATE_OWNED)
			self._ownedCount += 1
			self._ownedSumX += x
			self._ownedSumY += y
			self:_recordClaim(index)
			table.insert(claimed, index)
			for _, direction in DIRECTIONS do
				local nx, ny = x + direction.X, y + direction.Y
				if self:_inBounds(nx, ny) then
					local neighborIndex = self:_index(nx, ny)
					local ndx, ndy = nx - self._spawnX, ny - self._spawnY
					if not seen[neighborIndex] and ndx * ndx + ndy * ndy <= radiusSquared then
						seen[neighborIndex] = true
						table.insert(queue, neighborIndex)
					end
				end
			end
		end
	end
	for _, index in claimed do
		self:_refreshBordersAround(index % self._width, math.floor(index / self._width))
	end
	self._capacityDirty = true
	self:_recalculateMaxTroops()
	return claimed
end

function TerritorySimulation:CanAttackNeutral(x: number, y: number): boolean
	if not self._spawnClaimed or not isInteger(x) or not isInteger(y) then return false end
	if not self:_isNeutralLand(x, y) then return false end
	return self._ownedBorderCount > 0
end

function TerritorySimulation:GetNeutralFrontierCell(): Vector2?
	if not self._spawnClaimed then return nil end
	local borderIndices = {}
	for index in self._ownedBorder do table.insert(borderIndices, index) end
	table.sort(borderIndices)
	for _, index in borderIndices do
		local x = index % self._width
		local y = math.floor(index / self._width)
		for _, direction in DIRECTIONS do
			local nx, ny = x + direction.X, y + direction.Y
			if self:_isNeutralLand(nx, ny) then return Vector2.new(nx, ny) end
		end
	end
	return nil
end

function TerritorySimulation:StartOrReinforceAttack(x: number, y: number): (boolean, string?)
	if not self:CanAttackNeutral(x, y) then return false, "Invalid neutral target" end
	local committed = math.floor(self._availableTroops * self._attackFraction)
	if committed < 1 then return false, "No available troops" end

	if not self._attackActive then
		self._attackGeneration += 1
		self:_resetAttackRandom()
		self:_seedFrontier()
		if self._liveFrontierCount == 0 then return false, "No reachable neutral frontier" end
		self._attackActive = true
	end
	self._availableTroops -= committed
	self._activeAttackTroops += committed
	return true
end

-- `maxClaims` is supplied by the authoritative scheduler. Regeneration still
-- runs when the budget is zero, so owners that are waiting for their fair
-- round-robin expansion slice never lose population growth.
function TerritorySimulation:Step(maxClaims: number?): { number }
	local claimLimit = if maxClaims == nil then math.huge else math.max(0, math.floor(maxClaims))
	if self._capacityDirty then self:_recalculateMaxTroops() end
	self:_regenerateAvailableTroops()
	if not self._attackActive or claimLimit == 0 then return {} end
	if self._activeAttackTroops < 1 then
		self._activeAttackTroops = 0
		self:_finishAttack(false)
		return {}
	end

	self._simulationTick += 1
	local randomBorder = self:_nextRandomInteger(4)
	local availableTileBudget = (self._liveFrontierCount + randomBorder) * self._config.ExpansionBudgetMultiplier
	local claimed = {}
	local deferred = {}
	self._deferredThisTick = {}
	while availableTileBudget > 0 and self._activeAttackTroops >= 1 and #claimed < claimLimit do
		local node = self:_popValidFrontier()
		if node == nil then break end
		local ownedNeighbors = self:_ownedNeighborCount(node.x, node.y)
		local captureChance = math.min(
			1,
			self._config.FrontierCaptureChance + (ownedNeighbors - 1) * self._config.CaptureNeighborBonus
		)
		if self:_nextRandomInteger(9999) >= math.floor(captureChance * 10000) then
			self._queuedVersions[node.index] = nil
			self._deferredThisTick[node.index] = true
			table.insert(deferred, node)
			availableTileBudget -= 1
			continue
		end
		local terrain = self._getTerrainType(node.x, node.y)
		local speed = self._config.TerrainSpeed[terrain]
		local troopCost = self._config.TerrainTroopCost[terrain]
		if speed == nil or troopCost == nil then
			self._queuedVersions[node.index] = nil
			buffer.writeu8(self._states, node.index, STATE_NEUTRAL)
			self._liveFrontierCount -= 1
			continue
		end

		if not self._claimCell(node.x, node.y) then
			self._queuedVersions[node.index] = nil
			buffer.writeu8(self._states, node.index, STATE_NEUTRAL)
			self._liveFrontierCount -= 1
			self:_refreshOwnedBorder(node.x, node.y)
			continue
		end

		local tileBudgetCost = math.clamp(
			(2000 * speed) / self._activeAttackTroops,
			self._config.TerrainMinimumTileBudgetCost,
			100
		)
		self._queuedVersions[node.index] = nil
		self._liveFrontierCount -= 1
		buffer.writeu8(self._states, node.index, STATE_OWNED)
		self._ownedCount += 1
		self._ownedSumX += node.x
		self._ownedSumY += node.y
		self._capacityDirty = true
		self:_recordClaim(node.index)
		table.insert(claimed, node.index)
		availableTileBudget -= tileBudgetCost
		self._activeAttackTroops = math.max(0, self._activeAttackTroops - troopCost)

		self:_refreshCombatBorder(node.x, node.y)
		self:_refreshOwnedBorder(node.x, node.y)
		for _, direction in DIRECTIONS do
			local nx, ny = node.x + direction.X, node.y + direction.Y
			self:_refreshOwnedBorder(nx, ny)
			self:_refreshCombatBorder(nx, ny)
			self:_enqueueOrRefresh(nx, ny)
		end
	end
	for _, node in deferred do
		self._deferredThisTick[node.index] = nil
		self:_enqueueOrRefresh(node.x, node.y)
	end
	self._deferredThisTick = nil
	if self._capacityDirty then self:_recalculateMaxTroops() end

	if self._activeAttackTroops < 1 then
		self._activeAttackTroops = 0
		self:_finishAttack(false)
	elseif self._liveFrontierCount == 0 then
		self:_finishAttack(true)
	end
	return claimed
end

function TerritorySimulation:CancelAttack(): boolean
	if not self._attackActive then return false end
	self:_finishAttack(true)
	return true
end

function TerritorySimulation:GainConqueredCell(x: number, y: number): boolean
	if not isInteger(x) or not isInteger(y) or not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	local state = buffer.readu8(self._states, index)
	if state == STATE_OWNED then return false end
	if state == STATE_QUEUED then
		self._queuedVersions[index] = nil
		self._liveFrontierCount = math.max(0, self._liveFrontierCount - 1)
	end
	buffer.writeu8(self._states, index, STATE_OWNED)
	self._ownedCount += 1
	self._ownedSumX += x
	self._ownedSumY += y
	self._capacityDirty = true
	self:_recordClaim(index)
	self:_refreshBordersAround(x, y)
	return true
end

function TerritorySimulation:LoseConqueredCell(x: number, y: number): boolean
	if not isInteger(x) or not isInteger(y) or not self:_inBounds(x, y) then return false end
	local index = self:_index(x, y)
	if buffer.readu8(self._states, index) ~= STATE_OWNED then return false end
	buffer.writeu8(self._states, index, STATE_NEUTRAL)
	self._ownedCount = math.max(0, self._ownedCount - 1)
	self._ownedSumX -= x
	self._ownedSumY -= y
	self._capacityDirty = true
	self:_setOwnedBorder(index, false)
	self._combatBorder[index] = nil
	self:_refreshBordersAround(x, y)
	return true
end

-- Annexation transfers complete ownership components. Applying the state in
-- bulk avoids recalculating capacity and rebuilding the same neighbouring
-- borders after every individual cell.
function TerritorySimulation:GainConqueredCells(indices): number
	if type(indices) ~= "table" then return 0 end
	local gained = 0
	for _, index in indices do
		if not isInteger(index) or index < 0 or index >= self._width * self._height then continue end
		local state = buffer.readu8(self._states, index)
		if state == STATE_OWNED then continue end
		if state == STATE_QUEUED then
			self._queuedVersions[index] = nil
			self._liveFrontierCount = math.max(0, self._liveFrontierCount - 1)
		end
		local x = index % self._width
		local y = math.floor(index / self._width)
		buffer.writeu8(self._states, index, STATE_OWNED)
		self._ownedCount += 1
		self._ownedSumX += x
		self._ownedSumY += y
		self:_recordClaim(index)
		gained += 1
	end
	if gained == 0 then return 0 end
	self._capacityDirty = true
	for _, index in indices do
		if buffer.readu8(self._states, index) == STATE_OWNED then
			self:_refreshBordersAround(index % self._width, math.floor(index / self._width))
		end
	end
	return gained
end

function TerritorySimulation:LoseConqueredCells(indices): number
	if type(indices) ~= "table" then return 0 end
	local lost = 0
	for _, index in indices do
		if not isInteger(index) or index < 0 or index >= self._width * self._height
			or buffer.readu8(self._states, index) ~= STATE_OWNED then
			continue
		end
		local x = index % self._width
		local y = math.floor(index / self._width)
		buffer.writeu8(self._states, index, STATE_NEUTRAL)
		self._ownedCount = math.max(0, self._ownedCount - 1)
		self._ownedSumX -= x
		self._ownedSumY -= y
		self:_setOwnedBorder(index, false)
		self._combatBorder[index] = nil
		lost += 1
	end
	if lost > 0 then self._capacityDirty = true end
	return lost
end

function TerritorySimulation:GetCombatFrontier(targetOwnerId: number): { number }
	if self._getCellOwnerId == nil then return {} end
	local frontier = {}
	local seen = {}
	local candidateBorders = {}
	for index in self._ownedBorder do candidateBorders[index] = true end
	for index in self._combatBorder do candidateBorders[index] = true end
	for index in candidateBorders do
		local x, y = index % self._width, math.floor(index / self._width)
		for _, direction in DIRECTIONS do
			local nx, ny = x + direction.X, y + direction.Y
			if self:_inBounds(nx, ny) and self._getCellOwnerId(nx, ny) == targetOwnerId then
				local targetIndex = self:_index(nx, ny)
				if not seen[targetIndex] then
					seen[targetIndex] = true
					table.insert(frontier, targetIndex)
				end
			end
		end
	end
	table.sort(frontier)
	return frontier
end

function TerritorySimulation:GetAdjacentEnemyOwnerIds(): { number }
	if self._getCellOwnerId == nil then return {} end
	local owners = {}
	local candidateBorders = {}
	for index in self._ownedBorder do candidateBorders[index] = true end
	for index in self._combatBorder do candidateBorders[index] = true end
	for index in candidateBorders do
		local x, y = index % self._width, math.floor(index / self._width)
		for _, direction in DIRECTIONS do
			local ownerId = self._getCellOwnerId(x + direction.X, y + direction.Y)
			if ownerId ~= nil and ownerId > 0 and ownerId ~= self._ownerId then owners[ownerId] = true end
		end
	end
	local result = {}
	for ownerId in owners do table.insert(result, ownerId) end
	table.sort(result)
	return result
end

function TerritorySimulation:CommitAvailableTroops(fraction: number?): number
	local commitFraction = math.clamp(fraction or self._attackFraction, 0, 1)
	return self:CommitAvailableTroopsAmount(math.floor(self._availableTroops * commitFraction))
end

function TerritorySimulation:CommitAvailableTroopsAmount(amount: number): number
	if type(amount) ~= "number" or amount ~= amount then return 0 end
	local committed = math.min(math.floor(math.max(0, amount)), math.floor(self._availableTroops))
	if committed < 1 then return 0 end
	self._availableTroops -= committed
	return committed
end

function TerritorySimulation:ReturnAvailableTroops(amount: number): number
	if type(amount) ~= "number" or amount <= 0 then return 0 end
	if self._capacityDirty then self:_recalculateMaxTroops() end
	local before = self._availableTroops
	self._availableTroops = math.min(self._maxTroops, before + amount)
	return self._availableTroops - before
end

-- Intentionally bypasses the normal land-based troop cap. This is called only
-- by MatchServer's Studio-gated developer command.
function TerritorySimulation:DebugGrantAvailableTroops(amount: number): number
	if type(amount) ~= "number" or amount ~= amount then return 0 end
	local granted = math.floor(math.max(0, amount))
	if granted < 1 then return 0 end
	self._availableTroops += granted
	return granted
end

function TerritorySimulation:RemoveDefendingTroops(amount: number): number
	if type(amount) ~= "number" or amount <= 0 then return 0 end
	local removed = math.min(self._availableTroops, amount)
	self._availableTroops -= removed
	return removed
end

function TerritorySimulation:GetState(x: number, y: number): number?
	if not isInteger(x) or not isInteger(y) or not self:_inBounds(x, y) then return nil end
	return buffer.readu8(self._states, self:_index(x, y))
end

function TerritorySimulation:SetAttackFraction(fraction: number): number
	assert(type(fraction) == "number" and fraction == fraction, "Attack fraction must be a number")
	self._attackFraction = math.clamp(
		fraction,
		self._config.MinimumAttackFraction,
		self._config.MaximumAttackFraction
	)
	return self._attackFraction
end

function TerritorySimulation:GetOwnedCount(): number return self._ownedCount end
function TerritorySimulation:GetOwnedCentroid(): Vector2?
	if self._ownedCount <= 0 then return nil end
	return Vector2.new(self._ownedSumX / self._ownedCount, self._ownedSumY / self._ownedCount)
end
function TerritorySimulation:GetAvailableTroops(): number return self._availableTroops end
function TerritorySimulation:GetMaxTroops(): number return self._maxTroops end
function TerritorySimulation:GetActiveAttackTroops(): number return self._activeAttackTroops end
function TerritorySimulation:GetAttackFraction(): number return self._attackFraction end
function TerritorySimulation:GetTroopReplenishPerSecond(): number
	return self._lastRegenerationAmount / self._config.TickIntervalSeconds
end
function TerritorySimulation:GetLiveFrontierCount(): number return self._liveFrontierCount end
function TerritorySimulation:IsAttackActive(): boolean return self._attackActive end

function TerritorySimulation:GetDiagnostics()
	if self._diagnosticClaims == nil then return nil end
	local minX, minY = self._width, self._height
	local maxX, maxY = -1, -1
	for y = 0, self._height - 1 do
		for x = 0, self._width - 1 do
			if buffer.readu8(self._states, self:_index(x, y)) == STATE_OWNED then
				minX, maxX = math.min(minX, x), math.max(maxX, x)
				minY, maxY = math.min(minY, y), math.max(maxY, y)
			end
		end
	end
	local area = if maxX >= minX then (maxX - minX + 1) * (maxY - minY + 1) else 0
	local corners = {}
	if area > 0 then
		for _, point in {
			Vector2.new(minX, minY), Vector2.new(maxX, minY),
			Vector2.new(minX, maxY), Vector2.new(maxX, maxY),
		} do
			table.insert(corners, {
				x = point.X,
				y = point.Y,
				owned = buffer.readu8(self._states, self:_index(point.X, point.Y)) == STATE_OWNED,
			})
		end
	end
	return {
		claimedIndices = table.clone(self._diagnosticClaims),
		ownedCount = self._ownedCount,
		boundingBox = { minX = minX, minY = minY, maxX = maxX, maxY = maxY },
		boundingBoxArea = area,
		boundingBoxDensity = if area > 0 then self._ownedCount / area else 0,
		corners = corners,
	}
end

return table.freeze(TerritorySimulation)
