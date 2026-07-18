local Spec = {}

local function makeHarness(overrides)
	local scripts = game.ServerScriptService:WaitForChild("OpenFrontServer")
	local BotCombatAI = require(scripts.BotCombatAI)
	local simulation = {
		available = overrides.available or 8000,
		maximum = overrides.maximum or 100000,
		neutralTarget = overrides.neutralTarget,
		neutralActive = overrides.neutralActive or false,
		neutralStarts = 0,
	}
	function simulation:GetAvailableTroops() return self.available end
	function simulation:GetMaxTroops() return self.maximum end
	function simulation:GetNeutralFrontierCell() return self.neutralTarget end
	function simulation:IsAttackActive() return self.neutralActive end
	function simulation:CancelAttack() self.neutralActive = false return true end
	function simulation:StartOrReinforceAttack()
		self.neutralActive = true
		self.neutralStarts += 1
		return true, "Neutral expansion"
	end

	local combat = {
		activeTarget = overrides.activeTarget,
		adjacent = overrides.adjacent or { 2 },
		incoming = overrides.incoming or {},
		snapshots = overrides.snapshots or {
			[1] = { ownerId = 1, name = "Bot", isBot = true, availableTroops = simulation.available, maxTroops = simulation.maximum, ownedCells = 100 },
			[2] = { ownerId = 2, name = "Player", isBot = false, availableTroops = 3000, maxTroops = 100000, ownedCells = 80 },
		},
		started = {},
	}
	function combat:GetOwnerSnapshot(ownerId)
		local snapshot = self.snapshots[ownerId]
		if ownerId == 1 and snapshot then
			snapshot.availableTroops = simulation.available
			snapshot.maxTroops = simulation.maximum
		end
		return snapshot
	end
	function combat:GetAdjacentTargetIds() return self.adjacent end
	function combat:GetIncomingAttackers() return self.incoming end
	function combat:GetTotalIncomingTroops(ownerId) return overrides.targetIncoming and overrides.targetIncoming[ownerId] or 0 end
	function combat:GetTargetOwnerId() return self.activeTarget end
	function combat:CancelAttack() self.activeTarget = nil return true end
	function combat:StartOrReinforceWithTroops(ownerId, targetId, troops)
		table.insert(self.started, { ownerId = ownerId, targetId = targetId, troops = troops })
		self.activeTarget = targetId
		return true
	end

	local ai = BotCombatAI.new({
		CombatManager = combat,
		Simulation = simulation,
		OwnerId = 1,
		Seed = overrides.seed or 77,
		Strategy = overrides.strategy,
		TriggerRatio = overrides.triggerRatio,
		ReserveRatio = overrides.reserveRatio,
		ExpandRatio = overrides.expandRatio,
		HumanAttackChance = overrides.humanAttackChance,
		OpportunityAttackChance = overrides.opportunityAttackChance,
		SendFractions = overrides.sendFractions,
		FullSendChance = overrides.fullSendChance,
	})
	return ai, simulation, combat
end

function Spec.Run()
	local GameConfig = require(game.ServerScriptService.OpenFrontServer.GameConfig)
	assert(GameConfig.BotAttackTickMin == 40 and GameConfig.BotAttackTickMax == 80,
		"bots use the staggered OpenFront-style strategic cadence")
	assert(GameConfig.BotMaxDecisionsPerTick == 4, "bot decisions are globally bounded per simulation tick")
	do
		local ai = makeHarness({})
		local profile = ai:GetProfile()
		assert(profile.triggerRatio >= 0.50 and profile.triggerRatio <= 0.60, "trigger ratio uses tribe range")
		assert(profile.reserveRatio >= 0.30 and profile.reserveRatio <= 0.40, "reserve ratio uses tribe range")
		assert(profile.expandRatio >= 0.10 and profile.expandRatio <= 0.20, "expansion ratio uses tribe range")
	end

	do
		local ai, _, combat = makeHarness({ available = 4000, triggerRatio = 0.5, reserveRatio = 0.3 })
		local acted, reason = ai:Think()
		assert(not acted and reason == "Saving troops", "bot saves below its trigger threshold")
		assert(#combat.started == 0, "saving bot cannot start combat")
	end

	do
		local ai, simulation, combat = makeHarness({
			neutralTarget = Vector2.new(5, 5), triggerRatio = 0.5, reserveRatio = 0.3, expandRatio = 0.1,
			opportunityAttackChance = 0,
		})
		assert(ai:Think(), "reachable neutral land is expanded first")
		assert(simulation.neutralStarts == 1 and #combat.started == 0, "neutral priority delays unprovoked war")
	end

	do
		local snapshots = {
			[1] = { ownerId = 1, name = "Bot", isBot = true, availableTroops = 8000, maxTroops = 100000, ownedCells = 100 },
			[2] = { ownerId = 2, name = "Minor", isBot = true, availableTroops = 2000, maxTroops = 100000, ownedCells = 30 },
			[3] = { ownerId = 3, name = "Player", isBot = false, availableTroops = 5000, maxTroops = 100000, ownedCells = 70 },
		}
		local ai, simulation, combat = makeHarness({
			neutralTarget = Vector2.new(5, 5), incoming = { { ownerId = 3, troops = 4000 }, { ownerId = 2, troops = 1000 } },
			snapshots = snapshots, adjacent = { 2, 3 }, triggerRatio = 0.5, reserveRatio = 0.3,
			humanAttackChance = 1, sendFractions = { 0.625 }, fullSendChance = 0,
		})
		assert(ai:Think(), "bot retaliates against incoming combat")
		assert(simulation.neutralStarts == 0, "retaliation does not start an unrelated neutral attack")
		assert(combat.started[1].targetId == 3, "largest incoming attacker is retaliated against")
		assert(combat.started[1].troops == 5000, "bot sends all troops above its calibrated reserve floor")
	end

	do
		local snapshots = {
			[1] = { ownerId = 1, name = "Bot", isBot = true, availableTroops = 8000, maxTroops = 100000, ownedCells = 100 },
			[2] = { ownerId = 2, name = "Weak", isBot = true, availableTroops = 1000, maxTroops = 100000, ownedCells = 20 },
			[3] = { ownerId = 3, name = "Pressured", isBot = false, availableTroops = 2500, maxTroops = 100000, ownedCells = 70 },
		}
		local ai, _, combat = makeHarness({
			snapshots = snapshots, adjacent = { 2, 3 }, targetIncoming = { [3] = 2000 }, strategy = "Opportunist",
			triggerRatio = 0.5, reserveRatio = 0.3, humanAttackChance = 1, opportunityAttackChance = 0,
		})
		assert(ai:Think(), "opportunist finds a target")
		assert(combat.started[1].targetId == 3, "opportunist prioritizes a target already under heavy attack")
	end

	do
		local snapshots = {
			[1] = { ownerId = 1, name = "Bot", isBot = true, availableTroops = 7000, maxTroops = 100000, ownedCells = 100, committedTroops = 0, totalTroops = 7000 },
			[2] = { ownerId = 2, name = "Player", isBot = false, availableTroops = 700, maxTroops = 100000, ownedCells = 500, committedTroops = 6300, totalTroops = 7000 },
		}
		local ai, simulation, combat = makeHarness({
			available = 7000, maximum = 100000, neutralTarget = Vector2.new(4, 4), snapshots = snapshots,
			adjacent = { 2 }, triggerRatio = 0.9, reserveRatio = 0.3, opportunityAttackChance = 1,
			sendFractions = { 0.5 }, fullSendChance = 0,
		})
		assert(ai:Think(), "bot attacks an adjacent overextended player below the normal trigger gate")
		assert(simulation.neutralStarts == 0, "low player reserve overrides neutral expansion priority")
		assert(combat.started[1].targetId == 2, "opportunity attack targets the exposed player")
	end

	do
		local ai, _, combat = makeHarness({
			available = 8000, maximum = 100000, triggerRatio = 0.5, reserveRatio = 0.3,
			humanAttackChance = 1, opportunityAttackChance = 1, sendFractions = { 0.10 }, fullSendChance = 0,
		})
		assert(ai:Think(), "bot can choose a small probing attack")
		assert(combat.started[1].troops == 800, "ten percent troop decision is respected")
	end

	do
		local ai, _, combat = makeHarness({
			available = 8000, maximum = 100000, triggerRatio = 0.5, reserveRatio = 0.3,
			humanAttackChance = 1, opportunityAttackChance = 1, sendFractions = { 0.10 }, fullSendChance = 1,
		})
		assert(ai:Think(), "bot can choose a full-send attack")
		assert(combat.started[1].troops == 8000, "full send commits every available troop")
	end

	print("BotCombatAI specs passed")
	return true
end

return Spec
