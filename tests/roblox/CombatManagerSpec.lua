local Spec = {}

local function cloneConfig(base, overrides)
	local result = table.clone(base)
	for key, value in overrides do result[key] = value end
	return result
end

function Spec.Run()
	local scripts = game.ServerScriptService:WaitForChild("OpenFrontServer")
	local CombatManager = require(scripts.CombatManager)
	local TerritorySimulation = require(scripts.TerritorySimulation)
	local TerritoryWorld = require(scripts.TerritoryWorld)
	local GameConfig = require(scripts.GameConfig)
	local width, height = 14, 5
	local mapData = {
		Width = width,
		Height = height,
		GetTerrainType = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return 1
		end,
		GetLandComponentId = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return 1
		end,
	}

	local function makeBattle()
		local world = TerritoryWorld.new(width, height)
		local prototype = cloneConfig(TerritorySimulation.PrototypeConfig, { SpawnRadius = 0 })
		local function makeSimulation(ownerId, spawnX)
			return TerritorySimulation.new({
				Width = width,
				Height = height,
				SpawnX = spawnX,
				SpawnY = 2,
				GetTerrainType = mapData.GetTerrainType,
				GetLandComponentId = mapData.GetLandComponentId,
				CanClaimCell = function(x, y) return world:IsNeutral(x, y) end,
				ClaimCell = function(x, y) return world:TryClaim(ownerId, x, y) end,
				OwnerId = ownerId,
				GetCellOwnerId = function(x, y) return world:GetOwnerId(x, y) end,
				PrototypeConfig = prototype,
				Seed = ownerId * 1009,
			})
		end
		local left = makeSimulation(1, 2)
		local right = makeSimulation(2, 7)
		left:ClaimSpawn()
		right:ClaimSpawn()
		for y = 1, 3 do
			for x = 0, 4 do
				if world:TryClaim(1, x, y) then assert(left:GainConqueredCell(x, y)) end
			end
			for x = 5, 11 do
				if world:TryClaim(2, x, y) then assert(right:GainConqueredCell(x, y)) end
			end
		end
		local manager = CombatManager.new({ World = world, MapData = mapData, Seed = 12345 })
		manager:RegisterOwner(1, left, { name = "Player", isBot = false })
		manager:RegisterOwner(2, right, { name = "Test Collective", isBot = true })
		return world, left, right, manager
	end

	do
		local world, left, right, manager = makeBattle()
		assert(not manager:StartOrReinforceAt(1, 12, 2, 0.5), "neutral cells are not combat targets")
		local beforeAvailable = left:GetAvailableTroops()
		right:RemoveDefendingTroops(4000)
		local defenderBefore = right:GetAvailableTroops()
		assert(manager:StartOrReinforceAt(1, 5, 2, 0.5), "border click starts combat")
		local initialVisuals = manager:GetCombatVisuals(1)
		assert(#initialVisuals.attackerFrontIndices > 0, "active combat exposes attacker-side border pixels")
		assert(#initialVisuals.defenderFrontIndices > 0, "active combat exposes defender-side border pixels")
		assert(#initialVisuals.engagements == 1, "player combat exposes one frontline readout")
		local firstCommitment = manager:GetCommittedTroops(1)
		assert(firstCommitment == math.floor(beforeAvailable * 0.5), "combat commits the slider fraction")
		assert(initialVisuals.engagements[1].isPlayerAttacker, "an outgoing player pool is marked as player-led")
		assert(initialVisuals.engagements[1].troops == firstCommitment, "frontline readout shows the full outgoing pool")
		assert(manager:StartOrReinforceAt(1, 5, 2, 0.5), "same-target click reinforces combat")
		local reinforcedPool = manager:GetCommittedTroops(1)
		assert(reinforcedPool > firstCommitment, "reinforcement adds a new commitment")
		local changed = {}
		for _ = 1, 5 do
			local batch = manager:Step()
			for _, index in batch do table.insert(changed, index) end
			if #changed > 0 then break end
		end
		assert(#changed > 0, "combat claims target-owned border cells")
		local reducedVisuals = manager:GetCombatVisuals(1)
		if #reducedVisuals.engagements > 0 then
			assert(reducedVisuals.engagements[1].troops == manager:GetCommittedTroops(1),
				"the readout follows the live committed pool")
			assert(reducedVisuals.engagements[1].troops < reinforcedPool,
				"the displayed outgoing pool decreases as combat consumes troops")
		end
		for _, index in changed do assert(world:GetOwnerIdByIndex(index) == 1, "captured cells transfer to the attacker") end
		assert(world:GetOwnedCount(1) == left:GetOwnedCount(), "attacker world and simulation counts agree")
		assert(world:GetOwnedCount(2) == right:GetOwnedCount(), "defender world and simulation counts agree")
		assert(right:GetAvailableTroops() < defenderBefore, "defender loses troops through tick-based combat")
		for _ = 1, 500 do
			if not manager:IsAttacking(1) then break end
			manager:Step()
		end
		assert(world:GetOwnedCount(2) == 0 and right:GetOwnedCount() == 0, "capturing the final cell defeats the target")
		assert(not manager:IsAttacking(1), "victory closes the completed attack")
	end

	do
		local _, _, _, manager = makeBattle()
		assert(manager:StartOrReinforceWithTroops(1, 2, 5000), "budgeted combat starts")
		local changed = manager:Step(1)
		assert(#changed <= 1, "the global combat scheduler caps authoritative captures")
		assert(manager:GetVisualRevision() > 0, "combat topology exposes a lightweight revision")
		local pairs = manager:GetActivePairs()
		assert(#pairs == 1 and pairs[1].attackerId == 1 and pairs[1].defenderId == 2,
			"active combat replicates owner pairs instead of border-pixel arrays")
	end

	do
		local _, _, pressured, manager = makeBattle()
		local _, _, peaceful = makeBattle()
		pressured:RemoveDefendingTroops(4000)
		peaceful:RemoveDefendingTroops(4000)
		assert(manager:StartOrReinforceWithTroops(1, 2, 1000), "comparison attack starts")
		local pressuredBefore = pressured:GetAvailableTroops()
		local peacefulBefore = peaceful:GetAvailableTroops()
		pressured:Step()
		peaceful:Step()
		local pressuredGrowth = pressured:GetAvailableTroops() - pressuredBefore
		local peacefulGrowth = peaceful:GetAvailableTroops() - peacefulBefore
		assert(pressuredGrowth > 0, "an attacked defender continues growing population")
		assert(math.abs(pressuredGrowth - peacefulGrowth) < 0.0001,
			"incoming combat does not suppress or cap population growth")
	end

	do
		local _, left, _, manager = makeBattle()
		local before = left:GetAvailableTroops()
		assert(manager:StartOrReinforce(1, 2, 0.5), "combat starts for retreat test")
		local committed = manager:GetCommittedTroops(1)
		assert(manager:CancelAttack(1), "active combat can retreat")
		local expected = before - committed + committed * 0.75
		assert(math.abs(left:GetAvailableTroops() - expected) < 0.01, "retreat returns only 75 percent of survivors")
		assert(not manager:IsAttacking(1), "retreat clears the active attack")
	end

	do
		local world, left, right, manager = makeBattle()
		left:ReturnAvailableTroops(15000)
		right:ReturnAvailableTroops(10000)
		assert(manager:StartOrReinforceWithTroops(1, 2, 25000), "25K attack starts against 20K defense")
		for _ = 1, 400 do
			if not manager:IsAttacking(1) then break end
			left:Step()
			right:Step()
			manager:Step()
		end
		assert(world:GetOwnedCount(2) == 0 and right:GetAvailableTroops() == 0,
			"a superior 25K plains force slowly eliminates a 20K defender")
		assert(left:GetAvailableTroops() > 3000,
			"the superior 25K force survives instead of paying casualties per territory pixel")
	end

	do
		local world, left, right, manager = makeBattle()
		left:ReturnAvailableTroops(90000)
		right:ReturnAvailableTroops(23000)
		assert(manager:StartOrReinforceWithTroops(1, 2, 100000), "100K attack starts against 33K defense")
		for _ = 1, 500 do
			if not manager:IsAttacking(1) then break end
			left:Step()
			right:Step()
			manager:Step()
		end
		assert(world:GetOwnedCount(2) == 0 and right:GetAvailableTroops() == 0,
			"a 100K force fully defeats a 33K plains territory")
		assert(left:GetAvailableTroops() > 60000,
			"a three-to-one advantage retains a large surviving force")
	end

	do
		local _, _, _, managerA = makeBattle()
		local _, _, _, managerB = makeBattle()
		assert(managerA:StartOrReinforceWithTroops(1, 2, 5000))
		assert(managerB:StartOrReinforceWithTroops(1, 2, 5000))
		managerB._attacks[1].liveFrontier *= 4
		local budgetA = managerA:_attackBudget(managerA._attacks[1], 10000)
		local budgetB = managerB:_attackBudget(managerB._attacks[1], 10000)
		assert(budgetB > budgetA, "a wider unique combat frontier increases attack throughput")
	end

	do
		local _, _, _, manager = makeBattle()
		assert(manager:StartOrReinforceWithTroops(1, 2, 5000), "OpenFront pressure comparison starts")
		local attack = manager._attacks[1]
		attack.liveFrontier = 20
		local randomState = attack.randomState
		attack.troops = 500
		local fivePercentBudget = manager:_attackBudget(attack, 10000)
		attack.randomState = randomState
		attack.troops = 995000
		local overwhelmingBudget = manager:_attackBudget(attack, 10000)
		assert(math.abs(overwhelmingBudget - fivePercentBudget) < 0.0001,
			"OpenFront border pressure saturates once the attack reaches five percent of defending troops")
		attack.randomState = randomState
		attack.troops = 10
		local minimumBudget = manager:_attackBudget(attack, 10000)
		assert(math.abs(minimumBudget / fivePercentBudget - 0.02) < 0.0001,
			"very small attacks retain OpenFront's one-percent minimum pressure")
	end

	do
		local _, _, _, manager = makeBattle()
		local smallDefender, smallLoss, smallSpeed = manager:_territoryCombatModifiers(50000, 1000)
		local largeDefender, largeLoss, largeSpeed = manager:_territoryCombatModifiers(200000, 300000)
		assert(smallDefender > largeDefender,
			"large defenders receive OpenFront's territory-size defense and speed debuff")
		assert(smallLoss == 1 and smallSpeed == 1,
			"attackers below the large-territory threshold receive no size modifier")
		assert(largeLoss < 1 and largeSpeed < 1,
			"very large attackers receive OpenFront's loss and tile-time modifiers")
	end

	do
		local _, _, _, manager = makeBattle()
		assert(manager:StartOrReinforceWithTroops(1, 2, 1234), "AI can commit an exact reserve-aware troop amount")
		assert(manager:GetCommittedTroops(1) == 1234, "exact AI commitment is preserved")
		local incoming = manager:GetIncomingAttackers(2)
		assert(#incoming == 1 and incoming[1].ownerId == 1 and incoming[1].troops == 1234, "incoming attack intelligence is exposed")
		assert(manager:GetTotalIncomingTroops(2) == 1234, "incoming troop total is deterministic")
		local attack = manager._attacks[1]
		assert(manager:_cellNoise(attack, 5, 1) ~= manager:_cellNoise(attack, 5, 2), "persistent cell resistance varies along a combat front")
	end

	do
		local _, _, _, manager = makeBattle()
		assert(manager:StartOrReinforceWithTroops(1, 2, 2000), "player outgoing pool starts")
		assert(manager:StartOrReinforceWithTroops(2, 1, 1500), "smaller bot retaliation is accepted")
		assert(not manager:IsAttacking(2), "smaller retaliation is fully cancelled")
		assert(manager:GetCommittedTroops(1) == 500, "retaliation subtracts troop-for-troop from the outgoing pool")
		local visuals = manager:GetCombatVisuals(1)
		assert(#visuals.engagements == 1 and visuals.engagements[1].isPlayerAttacker,
			"the surviving player surplus remains outgoing")
		assert(visuals.engagements[1].troops == 500, "the blue readout exposes only the surviving player surplus")
	end

	do
		local _, _, _, manager = makeBattle()
		assert(manager:StartOrReinforceWithTroops(2, 1, 2000), "bot incoming pool starts")
		assert(manager:StartOrReinforceWithTroops(1, 2, 1500), "smaller player defense is accepted")
		assert(not manager:IsAttacking(1), "smaller defense is fully cancelled")
		assert(manager:GetCommittedTroops(2) == 500, "defense subtracts troop-for-troop from the incoming pool")
		local visuals = manager:GetCombatVisuals(1)
		assert(#visuals.engagements == 1 and not visuals.engagements[1].isPlayerAttacker,
			"the surviving bot surplus remains incoming")
		assert(visuals.engagements[1].troops == 500, "the red readout exposes only the surviving bot surplus")
		assert(manager:StartOrReinforceWithTroops(1, 2, 500), "equal player defense cancels the incoming remainder")
		assert(not manager:IsAttacking(1) and not manager:IsAttacking(2), "equal opposing pools both disappear")
		assert(#manager:GetCombatVisuals(1).engagements == 0, "zero surplus removes the frontline readout")
	end

	print("CombatManager specs passed")
	return true
end

return Spec
