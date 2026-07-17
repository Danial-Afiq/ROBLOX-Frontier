local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

local BotCombatAI = {}
BotCombatAI.__index = BotCombatAI

local STRATEGIES = { "Opportunist", "Predator", "Cautious", "Volatile" }
local SEND_FRACTIONS = {
	Cautious = { 0.10, 0.14, 0.20, 0.25 },
	Opportunist = { 0.14, 0.20, 0.30, 0.45, 0.65 },
	Predator = { 0.20, 0.30, 0.45, 0.65, 0.80 },
	Volatile = { 0.10, 0.14, 0.25, 0.50, 0.75, 1.00 },
}

local function byTroopsThenId(left, right): boolean
	if left.availableTroops == right.availableTroops then return left.ownerId < right.ownerId end
	return left.availableTroops < right.availableTroops
end

function BotCombatAI.new(config)
	assert(config.CombatManager, "CombatManager is required")
	assert(config.Simulation, "Simulation is required")
	assert(type(config.OwnerId) == "number", "OwnerId is required")
	local random = Random.new(config.Seed or config.OwnerId * 104729)
	local self = setmetatable({}, BotCombatAI)
	self._combat = config.CombatManager
	self._simulation = config.Simulation
	self._ownerId = config.OwnerId
	self._random = random
	self._strategy = config.Strategy or STRATEGIES[random:NextInteger(1, #STRATEGIES)]
	self._triggerRatio = config.TriggerRatio
		or random:NextInteger(GameConfig.BotTriggerRatioMinPercent, GameConfig.BotTriggerRatioMaxPercent) / 100
	self._reserveRatio = config.ReserveRatio
		or random:NextInteger(GameConfig.BotReserveRatioMinPercent, GameConfig.BotReserveRatioMaxPercent) / 100
	self._expandRatio = config.ExpandRatio
		or random:NextInteger(GameConfig.BotExpandRatioMinPercent, GameConfig.BotExpandRatioMaxPercent) / 100
	self._humanAttackChance = config.HumanAttackChance or GameConfig.BotHumanAttackChance
	self._opportunityAttackChance = config.OpportunityAttackChance or GameConfig.BotOpportunityAttackChance
	self._sendFractions = config.SendFractions or SEND_FRACTIONS[self._strategy]
	self._fullSendChance = if config.FullSendChance ~= nil then config.FullSendChance else GameConfig.BotFullSendChance
	self._lastSendFraction = 0
	return self
end

function BotCombatAI:_strategicCapacity(): number
	return math.max(
		GameConfig.StartingTroops,
		self._simulation:GetMaxTroops() * GameConfig.BotStrategicMaxTroopScale
	)
end

function BotCombatAI:_availableRatio(): number
	return self._simulation:GetAvailableTroops() / math.max(1, self:_strategicCapacity())
end

function BotCombatAI:_attackTroops(): number
	local reserve = self:_strategicCapacity() * self._reserveRatio
	return math.max(0, math.floor(self._simulation:GetAvailableTroops() - reserve))
end

function BotCombatAI:_targetSnapshots()
	local snapshots = {}
	for _, ownerId in self._combat:GetAdjacentTargetIds(self._ownerId) do
		local snapshot = self._combat:GetOwnerSnapshot(ownerId)
		if snapshot and snapshot.ownedCells > 0 then table.insert(snapshots, snapshot) end
	end
	table.sort(snapshots, byTroopsThenId)
	return snapshots
end

function BotCombatAI:_isViable(snapshot, ownTroops: number): boolean
	return snapshot.availableTroops <= ownTroops * GameConfig.BotMaximumTargetStrengthRatio
end

function BotCombatAI:_chooseTarget(snapshots)
	if #snapshots == 0 then return nil end
	local own = self._combat:GetOwnerSnapshot(self._ownerId)
	if own == nil then return nil end

	local victims, veryWeak, viable = {}, {}, {}
	for _, target in snapshots do
		local incoming = self._combat:GetTotalIncomingTroops(target.ownerId)
		if self:_isViable(target, own.availableTroops) then
			table.insert(viable, target)
			if incoming > target.availableTroops * GameConfig.BotVictimIncomingRatio then table.insert(victims, target) end
			if target.availableTroops < target.maxTroops * GameConfig.BotVeryWeakMaxTroopRatio then
				table.insert(veryWeak, target)
			end
		end
	end

	local function weakest(list) return if #list > 0 then list[1] else nil end
	local selected
	if self._strategy == "Opportunist" then
		selected = weakest(victims) or weakest(veryWeak) or weakest(viable)
	elseif self._strategy == "Predator" then
		table.sort(viable, function(left, right)
			local leftDensity = left.availableTroops / math.max(1, left.ownedCells)
			local rightDensity = right.availableTroops / math.max(1, right.ownedCells)
			if leftDensity == rightDensity then return left.ownerId < right.ownerId end
			return leftDensity < rightDensity
		end)
		selected = weakest(veryWeak) or viable[1]
	elseif self._strategy == "Cautious" then
		selected = weakest(veryWeak) or weakest(victims)
		if selected == nil and viable[1] and viable[1].availableTroops < own.availableTroops then selected = viable[1] end
	else
		local pool = if #viable > 0 then viable else snapshots
		selected = pool[self._random:NextInteger(1, #pool)]
	end

	if selected and not selected.isBot and self._random:NextNumber() > self._humanAttackChance then return nil end
	return selected
end

function BotCombatAI:_findOpportunity(snapshots)
	local own = self._combat:GetOwnerSnapshot(self._ownerId)
	if own == nil then return nil end
	local best, bestScore = nil, -math.huge
	for _, target in snapshots do
		local targetTotal = math.max(1, target.totalTroops or target.availableTroops)
		local reserveFraction = target.availableTroops / targetTotal
		local deployed = target.committedTroops or 0
		local isOverextended = deployed > 0 and reserveFraction <= GameConfig.BotOpportunityReserveFraction
		local hasReserveAdvantage = own.availableTroops
			>= target.availableTroops * GameConfig.BotOpportunityStrengthAdvantage
		if isOverextended or hasReserveAdvantage then
			local score = own.availableTroops / math.max(1, target.availableTroops)
				+ deployed / targetTotal * 4
				+ (if target.isBot then 0 else 1.5)
			if score > bestScore or (score == bestScore and target.ownerId < best.ownerId) then
				best, bestScore = target, score
			end
		end
	end
	return best
end

function BotCombatAI:_chooseTroopCommitment(targetId: number, force: boolean?): number
	local available = math.floor(self._simulation:GetAvailableTroops())
	if available < 1 then return 0 end
	local target = self._combat:GetOwnerSnapshot(targetId)
	local fraction
	if self._random:NextNumber() <= self._fullSendChance then
		fraction = 1
	else
		local choices = self._sendFractions
		local startIndex = 1
		if force or (target and (target.committedTroops or 0) > target.availableTroops) then
			startIndex = math.max(1, math.ceil(#choices * 0.45))
		end
		fraction = choices[self._random:NextInteger(startIndex, #choices)]
	end
	local desired = math.floor(available * fraction)
	if fraction < 1 then desired = math.min(desired, self:_attackTroops()) end
	self._lastSendFraction = if available > 0 then desired / available else 0
	return desired
end

function BotCombatAI:_send(targetId: number, force: boolean?): (boolean, string)
	local activeTarget = self._combat:GetTargetOwnerId(self._ownerId)
	if activeTarget ~= nil and activeTarget ~= targetId then
		if not force then return false, "Keeping current target" end
		self._combat:CancelAttack(self._ownerId)
	end
	self._simulation:CancelAttack()
	local troops = self:_chooseTroopCommitment(targetId, force)
	if troops < 1 then return false, "Holding reserve" end
	local started, reason = self._combat:StartOrReinforceWithTroops(self._ownerId, targetId, troops)
	local message = reason
	if message == nil then message = if started then "Attacking" else "No attack" end
	return started, message
end

function BotCombatAI:Think(): (boolean, string)
	local own = self._combat:GetOwnerSnapshot(self._ownerId)
	if own == nil or own.ownedCells <= 0 then return false, "Defeated" end

	local activeTarget = self._combat:GetTargetOwnerId(self._ownerId)

	-- Incoming attacks and exposed reserves are immediate tactical information, not ordinary expansion choices.
	local incoming = self._combat:GetIncomingAttackers(self._ownerId)
	if #incoming > 0 and self:_attackTroops() >= GameConfig.BotMinimumOpportunityTroops then
		return self:_send(incoming[1].ownerId, true)
	end
	if activeTarget == nil and self:_attackTroops() >= GameConfig.BotMinimumOpportunityTroops then
		local opportunity = self:_findOpportunity(self:_targetSnapshots())
		if opportunity and self._random:NextNumber() <= self._opportunityAttackChance then
			self._simulation:CancelAttack()
			return self:_send(opportunity.ownerId, false)
		end
	end

	if activeTarget == nil then
		-- OpenFront tribes try Terra Nullius before opening an unprovoked player war.
		local neutralTarget = self._simulation:GetNeutralFrontierCell()
		if neutralTarget ~= nil then
			local mayStart = self:_availableRatio() >= self._expandRatio or own.ownedCells <= 50
			if not self._simulation:IsAttackActive() and mayStart then
				return self._simulation:StartOrReinforceAttack(neutralTarget.X, neutralTarget.Y)
			end
			return false, "Expanding neutral land"
		end
		if self._simulation:IsAttackActive() then return false, "Expanding neutral land" end
	end

	-- OpenFront-style trigger gate: tribes save troops before considering any attack.
	if self:_availableRatio() < self._triggerRatio then return false, "Saving troops" end

	if activeTarget ~= nil then return self:_send(activeTarget, false) end

	local target = self:_chooseTarget(self:_targetSnapshots())
	if target == nil then return false, "No suitable target" end
	return self:_send(target.ownerId, false)
end

function BotCombatAI:GetProfile()
	return {
		strategy = self._strategy,
		triggerRatio = self._triggerRatio,
		reserveRatio = self._reserveRatio,
		expandRatio = self._expandRatio,
		lastSendFraction = self._lastSendFraction,
	}
end

return table.freeze(BotCombatAI)
