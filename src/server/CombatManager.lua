local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

local CombatManager = {}
CombatManager.__index = CombatManager

local DIRECTIONS = {
	Vector2.new(-1, 0),
	Vector2.new(1, 0),
	Vector2.new(0, -1),
	Vector2.new(0, 1),
}

local function nodeIsLess(left, right): boolean
	if left.priority == right.priority then return left.index < right.index end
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
			local left, right = index * 2, index * 2 + 1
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

local function isPositiveOwnerId(value: any): boolean
	return type(value) == "number" and value % 1 == 0 and value >= 1 and value <= 255
end

function CombatManager.new(config)
	assert(type(config) == "table", "CombatManager config must be a table")
	assert(config.World, "World is required")
	assert(config.MapData, "MapData is required")
	local self = setmetatable({}, CombatManager)
	self._world = config.World
	self._mapData = config.MapData
	self._width = config.MapData.Width
	self._height = config.MapData.Height
	self._owners = {}
	self._attacks = {}
	self._tick = 0
	self._seed = config.Seed or 1
	self._roundRobinCursor = 1
	self._visualRevision = 0
	return self
end

function CombatManager:RegisterOwner(ownerId: number, simulation, metadata)
	assert(isPositiveOwnerId(ownerId), "Owner ID must be an integer from 1 to 255")
	assert(simulation ~= nil, "Owner simulation is required")
	self._owners[ownerId] = {
		simulation = simulation,
		name = if metadata and metadata.name then metadata.name else "Owner " .. tostring(ownerId),
		isBot = if metadata and metadata.isBot ~= nil then metadata.isBot else true,
	}
end

function CombatManager:_nextRandomInteger(attack, maximumInclusive: number): number
	local state = attack.randomState
	state = bit32.bxor(state, bit32.lshift(state, 13))
	state = bit32.bxor(state, bit32.rshift(state, 17))
	state = bit32.bxor(state, bit32.lshift(state, 5))
	state = bit32.band(state, 0xFFFFFFFF)
	if state == 0 then state = 0x6D2B79F5 end
	attack.randomState = state
	return bit32.band(state, 0x7FFFFFFF) % (maximumInclusive + 1)
end

function CombatManager:_ownedNeighborCount(attackerId: number, x: number, y: number): number
	local count = 0
	for _, direction in DIRECTIONS do
		if self._world:GetOwnerId(x + direction.X, y + direction.Y) == attackerId then count += 1 end
	end
	return count
end

function CombatManager:_cellNoise(attack, x: number, y: number): number
	local coarseX, coarseY = math.floor(x / 6), math.floor(y / 6)
	local coarse = bit32.band(bit32.bxor(
		bit32.band(coarseX * 73856093, 0xFFFFFFFF),
		bit32.band(coarseY * 19349663, 0xFFFFFFFF),
		bit32.band(attack.noiseSeed * 83492791, 0xFFFFFFFF)
	), 0x7FFFFFFF) % 1009
	local fine = bit32.band(bit32.bxor(
		bit32.band(x * 374761393, 0xFFFFFFFF),
		bit32.band(y * 668265263, 0xFFFFFFFF),
		bit32.band(attack.noiseSeed * 2246822519, 0xFFFFFFFF)
	), 0x7FFFFFFF) % 1013
	return (coarse / 1008) * 0.68 + (fine / 1012) * 0.32
end

function CombatManager:_priority(attack, index: number, x: number, y: number): number
	local terrain = self._mapData.GetTerrainType(x, y)
	local terrainPriority = GameConfig.CombatTerrainPriority[terrain] or 1
	local compactness = self:_ownedNeighborCount(attack.attackerId, x, y)
	return (self:_nextRandomInteger(attack, 6) + 10)
		* (1 - compactness * GameConfig.CombatCompactnessWeight + terrainPriority / 2)
		+ self:_cellNoise(attack, x, y) * GameConfig.CombatFrontNoisePriority
		+ self._tick
		+ index * 1e-9
end

function CombatManager:_isLiveCandidate(attack, index: number): boolean
	if self._world:GetOwnerIdByIndex(index) ~= attack.targetId then return false end
	local x, y = index % self._width, math.floor(index / self._width)
	return self:_ownedNeighborCount(attack.attackerId, x, y) > 0
end

function CombatManager:_enqueue(attack, index: number)
	if not self:_isLiveCandidate(attack, index) then return end
	if attack.queued[index] == nil then attack.liveFrontier += 1 end
	attack.nextVersion += 1
	local version = attack.nextVersion
	attack.queued[index] = version
	local x, y = index % self._width, math.floor(index / self._width)
	heapPush(attack.frontier, {
		index = index,
		version = version,
		priority = self:_priority(attack, index, x, y),
	})
end

function CombatManager:_seedFrontier(attack)
	local attacker = self._owners[attack.attackerId]
	for _, index in attacker.simulation:GetCombatFrontier(attack.targetId) do
		if attack.lastTerrain == nil then
			attack.lastTerrain = self._mapData.GetTerrainType(index % self._width, math.floor(index / self._width))
		end
		self:_enqueue(attack, index)
	end
end

function CombatManager:_popCandidate(attack)
	while true do
		local node = heapPop(attack.frontier)
		if node == nil then return nil end
		if attack.queued[node.index] ~= node.version then continue end
		attack.queued[node.index] = nil
		attack.liveFrontier = math.max(0, attack.liveFrontier - 1)
		if self:_isLiveCandidate(attack, node.index) then return node.index end
	end
end

function CombatManager:_finishAttack(attackerId: number, returnFraction: number)
	local attack = self._attacks[attackerId]
	if attack == nil then return false end
	self._attacks[attackerId] = nil
	self._visualRevision += 1
	if attack.troops > 0 and returnFraction > 0 then
		local owner = self._owners[attackerId]
		if owner then owner.simulation:ReturnAvailableTroops(attack.troops * returnFraction) end
	end
	return true
end

function CombatManager:_cancelOpposingPools(attackerId: number, targetId: number, troops: number): number
	local opposing = self._attacks[targetId]
	if opposing == nil or opposing.targetId ~= attackerId then return troops end
	local cancelled = math.min(troops, opposing.troops)
	troops -= cancelled
	opposing.troops -= cancelled
	if opposing.troops < 1 then self:_finishAttack(targetId, 0) end
	return troops
end

function CombatManager:_startWithCommittedTroops(attackerId: number, targetId: number, committed: number): (boolean, string?)
	if not isPositiveOwnerId(attackerId) or not isPositiveOwnerId(targetId) or attackerId == targetId then
		return false, "Invalid combat target"
	end
	local attacker, target = self._owners[attackerId], self._owners[targetId]
	if attacker == nil or target == nil or self._world:GetOwnedCount(targetId) <= 0 then
		return false, "Target is unavailable"
	end
	if attacker.simulation:IsAttackActive() then return false, "Cancel neutral expansion first" end

	local active = self._attacks[attackerId]
	if active ~= nil and active.targetId ~= targetId then return false, "Already attacking another territory" end
	if active == nil and #attacker.simulation:GetCombatFrontier(targetId) == 0 then
		return false, "Target does not border your territory"
	end

	if committed < 1 then return false, "No available troops" end
	committed = self:_cancelOpposingPools(attackerId, targetId, committed)
	if committed < 1 then return true, "Opposing attacks cancelled" end

	if active then
		active.troops += committed
		self:_seedFrontier(active)
		return true
	end

	local seed = bit32.band(self._seed + attackerId * 73856093 + targetId * 19349663 + self._tick, 0xFFFFFFFF)
	local attack = {
		attackerId = attackerId,
		targetId = targetId,
		troops = committed,
		frontier = {},
		queued = {},
		liveFrontier = 0,
		nextVersion = 0,
		tileBudget = 0,
		capturedCells = 0,
		lastTerrain = nil,
		randomState = if seed == 0 then 0x6D2B79F5 else seed,
		noiseSeed = if seed == 0 then 0x6D2B79F5 else seed,
	}
	self._attacks[attackerId] = attack
	self._visualRevision += 1
	self:_seedFrontier(attack)
	if attack.liveFrontier == 0 then
		self:_finishAttack(attackerId, 1)
		return false, "No reachable enemy frontier"
	end
	return true
end

function CombatManager:StartOrReinforce(attackerId: number, targetId: number, fraction: number?): (boolean, string?)
	local attacker = self._owners[attackerId]
	if attacker == nil then return false, "Attacker is unavailable" end
	local committed = attacker.simulation:CommitAvailableTroops(fraction)
	local started, reason = self:_startWithCommittedTroops(attackerId, targetId, committed)
	if not started and committed > 0 then attacker.simulation:ReturnAvailableTroops(committed) end
	return started, reason
end

function CombatManager:StartOrReinforceWithTroops(attackerId: number, targetId: number, troopAmount: number): (boolean, string?)
	local attacker = self._owners[attackerId]
	if attacker == nil then return false, "Attacker is unavailable" end
	local committed = attacker.simulation:CommitAvailableTroopsAmount(troopAmount)
	local started, reason = self:_startWithCommittedTroops(attackerId, targetId, committed)
	if not started and committed > 0 then attacker.simulation:ReturnAvailableTroops(committed) end
	return started, reason
end

function CombatManager:StartOrReinforceAt(attackerId: number, x: number, y: number, fraction: number?): (boolean, string?)
	local targetId = self._world:GetOwnerId(x, y)
	if targetId == nil or targetId == 0 or targetId == attackerId then return false, "Invalid combat target" end
	return self:StartOrReinforce(attackerId, targetId, fraction)
end

function CombatManager:_attackBudget(attack, defenderTroops: number): number
	local ratioPressure = math.clamp(
		((5 * attack.troops) / math.max(defenderTroops, 1)) * 2,
		GameConfig.CombatAttackBudgetMin,
		GameConfig.CombatAttackBudgetMax
	)
	local frontierWidth = attack.liveFrontier
		+ self:_nextRandomInteger(attack, GameConfig.CombatFrontierRandomBonusMax)
	return ratioPressure * frontierWidth * GameConfig.CombatFrontierBudgetMultiplier
end

function CombatManager:_territoryCombatModifiers(attackerCells: number, defenderCells: number)
	local sigmoid = 1 / (1 + math.exp(
		-GameConfig.CombatDefenseDebuffDecayRate
			* (defenderCells - GameConfig.CombatDefenseDebuffMidpoint)
	))
	local defenseSignal = 1 - sigmoid
	local largeDefenderModifier = 0.7 + 0.3 * defenseSignal
	local attackerLossModifier = 1
	local attackerSpeedModifier = 1
	if attackerCells > GameConfig.CombatLargeTerritoryThreshold then
		local territoryRatio = GameConfig.CombatLargeTerritoryThreshold / attackerCells
		attackerLossModifier = math.pow(math.sqrt(territoryRatio), GameConfig.CombatLargeAttackLossExponent)
		attackerSpeedModifier = math.pow(territoryRatio, GameConfig.CombatLargeAttackSpeedExponent)
	end
	return largeDefenderModifier, attackerLossModifier, attackerSpeedModifier
end

function CombatManager:_applyTileCombat(attack, defender, terrain: number): number
	local defenderTroops = math.max(0, defender.simulation:GetAvailableTroops())
	local defenderCells = math.max(1, defender.simulation:GetOwnedCount())
	local attackerCells = math.max(1, self._world:GetOwnedCount(attack.attackerId))
	local attackerTroops = math.max(attack.troops, 1)
	local magnitude = GameConfig.CombatTerrainMagnitude[terrain] or 80
	local speed = GameConfig.CombatTerrainSpeed[terrain] or 16.5
	local attackerOwner = self._owners[attack.attackerId]
	local defenderOwner = self._owners[attack.targetId]
	if attackerOwner and defenderOwner and not attackerOwner.isBot and defenderOwner.isBot then
		magnitude *= GameConfig.CombatHumanVsBotDefenseMultiplier
	end
	local largeDefenderModifier, attackerLossModifier, attackerSpeedModifier =
		self:_territoryCombatModifiers(attackerCells, defenderCells)

	local defenderLossPerTile = defenderTroops / defenderCells
	local currentAttackerLoss = math.clamp(defenderTroops / attackerTroops, 0.6, 2)
		* magnitude * 0.8 * largeDefenderModifier * attackerLossModifier
	local alternateAttackerLoss = 1.3 * defenderLossPerTile * (magnitude / 100)
	local attackerLoss = 0.7 * currentAttackerLoss + 0.3 * alternateAttackerLoss
	defender.simulation:RemoveDefendingTroops(defenderLossPerTile)
	attack.troops = math.max(0, attack.troops - math.min(attack.troops, attackerLoss))

	return math.clamp(
		defenderTroops / (5 * attackerTroops),
		0.2,
		1.5
	) * speed * largeDefenderModifier * attackerSpeedModifier
end

function CombatManager:_capture(attack, index: number): boolean
	local attacker = self._owners[attack.attackerId]
	local defender = self._owners[attack.targetId]
	if attacker == nil or defender == nil then return false end
	local x, y = index % self._width, math.floor(index / self._width)
	local terrain = self._mapData.GetTerrainType(x, y)
	if terrain == nil or terrain < 1 or terrain > 3 then return false end

	if not self._world:TryTransfer(attack.targetId, attack.attackerId, x, y) then return false end
	defender.simulation:LoseConqueredCell(x, y)
	attacker.simulation:GainConqueredCell(x, y)
	attack.capturedCells += 1
	attack.lastTerrain = terrain
	if self._world:GetOwnedCount(attack.targetId) <= 0 then
		defender.simulation:CancelAttack()
		self:_finishAttack(attack.targetId, 0)
	end

	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		if nx >= 0 and nx < self._width and ny >= 0 and ny < self._height then
			self:_enqueue(attack, ny * self._width + nx)
		end
	end
	return true
end

function CombatManager:_stepAttack(attack, changed, maxCaptures: number?): number
	local captureLimit = math.max(0, math.floor(maxCaptures or GameConfig.CombatMaxCapturesPerTick))
	local defender = self._owners[attack.targetId]
	if defender == nil or self._world:GetOwnedCount(attack.targetId) <= 0 then
		self:_finishAttack(attack.attackerId, 1)
		return 0
	end
	if attack.troops < 1 then
		self:_finishAttack(attack.attackerId, 0)
		return 0
	end
	if captureLimit == 0 then return 0 end

	local defenderTroops = math.max(0, defender.simulation:GetAvailableTroops())
	if attack.budgetTick ~= self._tick then
		attack.budgetTick = self._tick
		attack.tileBudget = self:_attackBudget(attack, defenderTroops)
		if self._world:GetOwnedCount(attack.targetId) < GameConfig.CombatDefeatTileThreshold then
			attack.tileBudget = math.huge
		end
	end

	local capturesThisTick = 0
	while attack.tileBudget > 0 and attack.troops >= 1
		and capturesThisTick < math.min(GameConfig.CombatMaxCapturesPerTick, captureLimit) do
		local index = self:_popCandidate(attack)
		if index == nil then break end
		local x, y = index % self._width, math.floor(index / self._width)
		local terrain = self._mapData.GetTerrainType(x, y)
		if GameConfig.CombatTerrainSpeed[terrain] == nil then continue end
		attack.tileBudget -= self:_applyTileCombat(attack, defender, terrain)
		if self:_capture(attack, index) then
			capturesThisTick += 1
			table.insert(changed, index)
		end
		if self._world:GetOwnedCount(attack.targetId) < GameConfig.CombatDefeatTileThreshold then
			attack.tileBudget = math.huge
		end
		if self._world:GetOwnedCount(attack.targetId) <= 0 then break end
	end

	if self._attacks[attack.attackerId] ~= attack then return capturesThisTick end
	if attack.troops < 1 then
		self:_finishAttack(attack.attackerId, 0)
	elseif self._world:GetOwnedCount(attack.targetId) <= 0 then
		self:_finishAttack(attack.attackerId, 1)
	elseif attack.liveFrontier == 0 then
		self:_finishAttack(attack.attackerId, 1)
	end
	return capturesThisTick
end

function CombatManager:Step(maxCaptures: number?): { number }
	self._tick += 1
	local attackerIds = {}
	for attackerId in self._attacks do table.insert(attackerIds, attackerId) end
	table.sort(attackerIds)
	local changed = {}
	if #attackerIds == 0 then
		self._roundRobinCursor = 1
		return changed
	end
	local remaining = math.max(0, math.floor(maxCaptures or GameConfig.CombatGlobalCapturesPerTick))
	local start = ((self._roundRobinCursor - 1) % #attackerIds) + 1
	local lastOrdinal = start
	while remaining > 0 do
		local capturedThisPass = 0
		for offset = 0, #attackerIds - 1 do
			if remaining <= 0 then break end
			local ordinal = ((start - 1 + offset) % #attackerIds) + 1
			lastOrdinal = ordinal
			local attackerId = attackerIds[ordinal]
			local attack = self._attacks[attackerId]
			if attack then
				local slice = math.min(remaining, GameConfig.CombatCapturesPerAttackSlice)
				local captured = self:_stepAttack(attack, changed, slice)
				remaining -= captured
				capturedThisPass += captured
			end
		end
		if capturedThisPass == 0 then break end
		start = (lastOrdinal % #attackerIds) + 1
	end
	self._roundRobinCursor = (lastOrdinal % #attackerIds) + 1
	return changed
end

function CombatManager:CancelAttack(attackerId: number): boolean
	return self:_finishAttack(attackerId, GameConfig.CombatRetreatSurvivorFraction)
end

-- Annexation may eliminate an owner outside the ordinary combat capture loop.
-- Remove the defeated owner's outgoing pool and return surviving incoming
-- pools immediately so stale combat fronts are never replicated to clients.
function CombatManager:OnOwnerEliminated(victimId: number)
	local attackerIds = {}
	for attackerId in self._attacks do table.insert(attackerIds, attackerId) end
	table.sort(attackerIds)
	for _, attackerId in attackerIds do
		local attack = self._attacks[attackerId]
		if attack == nil then continue end
		if attackerId == victimId then
			self:_finishAttack(attackerId, 0)
		elseif attack.targetId == victimId then
			self:_finishAttack(attackerId, 1)
		end
	end
end

function CombatManager:IsAttacking(attackerId: number): boolean return self._attacks[attackerId] ~= nil end
function CombatManager:GetCommittedTroops(attackerId: number): number
	local attack = self._attacks[attackerId]
	return if attack then attack.troops else 0
end
function CombatManager:GetTargetOwnerId(attackerId: number): number?
	local attack = self._attacks[attackerId]
	return if attack then attack.targetId else nil
end
function CombatManager:GetOwnerName(ownerId: number): string?
	local owner = self._owners[ownerId]
	return if owner then owner.name else nil
end

function CombatManager:GetOwnerSnapshot(ownerId: number)
	local owner = self._owners[ownerId]
	if owner == nil then return nil end
	local neutralCommitted = owner.simulation:GetActiveAttackTroops()
	local combatCommitted = self:GetCommittedTroops(ownerId)
	local available = owner.simulation:GetAvailableTroops()
	return {
		ownerId = ownerId,
		name = owner.name,
		isBot = owner.isBot,
		availableTroops = available,
		maxTroops = owner.simulation:GetMaxTroops(),
		ownedCells = self._world:GetOwnedCount(ownerId),
		neutralCommittedTroops = neutralCommitted,
		combatCommittedTroops = combatCommitted,
		committedTroops = neutralCommitted + combatCommitted,
		totalTroops = available + neutralCommitted + combatCommitted,
	}
end

function CombatManager:GetIncomingAttackers(targetId: number)
	local incoming = {}
	for attackerId, attack in self._attacks do
		if attack.targetId == targetId then
			table.insert(incoming, { ownerId = attackerId, troops = attack.troops })
		end
	end
	table.sort(incoming, function(left, right)
		if left.troops == right.troops then return left.ownerId < right.ownerId end
		return left.troops > right.troops
	end)
	return incoming
end

function CombatManager:GetTotalIncomingTroops(targetId: number): number
	local total = 0
	for _, incoming in self:GetIncomingAttackers(targetId) do total += incoming.troops end
	return total
end

function CombatManager:GetAdjacentTargetIds(ownerId: number): { number }
	local owner = self._owners[ownerId]
	return if owner then owner.simulation:GetAdjacentEnemyOwnerIds() else {}
end

function CombatManager:GetVisualRevision(): number return self._visualRevision end

-- Replicate attack topology, not every border pixel. Clients already own an
-- authoritative byte-per-cell mirror and can derive the two sides of a shared
-- border incrementally whenever nearby ownership changes.
function CombatManager:GetActivePairs()
	local pairs = {}
	for attackerId, attack in self._attacks do
		table.insert(pairs, {
			key = tostring(attackerId) .. ":" .. tostring(attack.targetId),
			attackerId = attackerId,
			defenderId = attack.targetId,
		})
	end
	table.sort(pairs, function(left, right) return left.key < right.key end)
	return pairs
end

function CombatManager:GetCombatVisuals(playerOwnerId: number, includeFronts: boolean?)
	local shouldIncludeFronts = includeFronts ~= false
	local attackerFrontSet = {}
	local defenderFrontSet = {}
	local engagements = {}
	for attackerId, attack in self._attacks do
		local isRelevant = attackerId == playerOwnerId or attack.targetId == playerOwnerId
		if not shouldIncludeFronts and not isRelevant then continue end
		local sumX, sumY, count = 0, 0, 0
		for index in attack.queued do
			if self:_isLiveCandidate(attack, index) then
				local x, y = index % self._width, math.floor(index / self._width)
				if isRelevant then sumX, sumY, count = sumX + x, sumY + y, count + 1 end
				if shouldIncludeFronts then
					defenderFrontSet[index] = true
					for _, direction in DIRECTIONS do
						local nx, ny = x + direction.X, y + direction.Y
						if self._world:GetOwnerId(nx, ny) == attackerId then
							attackerFrontSet[ny * self._width + nx] = true
						end
					end
				end
			end
		end
		if count > 0 and isRelevant then
			local isPlayerAttacker = attackerId == playerOwnerId
			local enemyId = if isPlayerAttacker then attack.targetId else attackerId
			table.insert(engagements, {
				key = tostring(attackerId) .. ":" .. tostring(attack.targetId),
				attackerId = attackerId,
				targetId = attack.targetId,
				enemyId = enemyId,
				enemyName = self._owners[enemyId].name,
				centerX = sumX / count,
				centerY = sumY / count,
				troops = attack.troops,
				isPlayerAttacker = isPlayerAttacker,
			})
		end
	end
	local attackerIndices, defenderIndices = {}, {}
	for index in attackerFrontSet do table.insert(attackerIndices, index) end
	for index in defenderFrontSet do table.insert(defenderIndices, index) end
	table.sort(attackerIndices)
	table.sort(defenderIndices)
	table.sort(engagements, function(left, right) return left.key < right.key end)
	return {
		attackerFrontIndices = attackerIndices,
		defenderFrontIndices = defenderIndices,
		engagements = engagements,
		activePairs = self:GetActivePairs(),
	}
end

return table.freeze(CombatManager)
