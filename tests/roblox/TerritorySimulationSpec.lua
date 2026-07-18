local Spec = {}

local function assertEqual(actual, expected, message)
	assert(actual == expected, string.format("%s: expected %s, got %s", message, tostring(expected), tostring(actual)))
end

local function makeConfig(width, height, terrainValues, componentValues, spawnX, spawnY, prototype)
	return {
		Width = width,
		Height = height,
		SpawnX = spawnX,
		SpawnY = spawnY,
		Seed = 12345,
		PrototypeConfig = prototype,
		EnableDiagnostics = true,
		GetTerrainType = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return terrainValues[y * width + x + 1]
		end,
		GetLandComponentId = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return componentValues[y * width + x + 1]
		end,
	}
end

local function filled(width, height, value)
	local values = table.create(width * height, value)
	return values
end

local function prototypeWith(base, overrides)
	local result = table.clone(base)
	for key, value in overrides do result[key] = value end
	return table.freeze(result)
end

local function assertConnected(simulation, width, height)
	local first = nil
	local owned = 0
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			if simulation:GetState(x, y) == 2 then
				owned += 1
				first = first or (y * width + x)
			end
		end
	end
	local seen = {}
	local queue = { first }
	local head = 1
	if first ~= nil then seen[first] = true end
	while head <= #queue do
		local index = queue[head]
		head += 1
		local x, y = index % width, math.floor(index / width)
		for _, delta in { Vector2.new(-1, 0), Vector2.new(1, 0), Vector2.new(0, -1), Vector2.new(0, 1) } do
			local nx, ny = x + delta.X, y + delta.Y
			local neighbor = ny * width + nx
			if nx >= 0 and nx < width and ny >= 0 and ny < height
				and not seen[neighbor] and simulation:GetState(nx, ny) == 2 then
				seen[neighbor] = true
				table.insert(queue, neighbor)
			end
		end
	end
	local reached = 0
	for _ in seen do reached += 1 end
	assertEqual(reached, owned, "owned territory must be one orthogonal component")
end

local function runScenario(TerritorySimulation, terrainType, prototype)
	local width, height = 15, 15
	local terrain = filled(width, height, terrainType)
	local components = filled(width, height, 1)
	local simulation = TerritorySimulation.new(makeConfig(width, height, terrain, components, 7, 7, prototype))
	local spawnClaims = simulation:ClaimSpawn()
	return simulation, spawnClaims, width, height
end

function Spec.Run()
	local serverScripts = game.ServerScriptService:WaitForChild("OpenFrontServer")
	local TerritorySimulation = require(serverScripts.TerritorySimulation)
	local TerritoryWorld = require(serverScripts.TerritoryWorld)
	local GameConfig = require(serverScripts.GameConfig)
	local base = TerritorySimulation.PrototypeConfig

	do
		local width, height = 31, 15
		local terrain = filled(width, height, 1)
		local components = filled(width, height, 1)
		local world = TerritoryWorld.new(width, height)
		local function makeShared(ownerId, spawnX)
			local config = makeConfig(width, height, terrain, components, spawnX, 7, base)
			config.CanClaimCell = function(x, y) return world:IsNeutral(x, y) end
			config.ClaimCell = function(x, y) return world:TryClaim(ownerId, x, y) end
			return TerritorySimulation.new(config)
		end
		local left, right = makeShared(1, 6), makeShared(2, 24)
		left:ClaimSpawn()
		right:ClaimSpawn()
		for _ = 1, 100 do
			local targetLeft = left:GetNeutralFrontierCell()
			if targetLeft and not left:IsAttackActive() then left:StartOrReinforceAttack(targetLeft.X, targetLeft.Y) end
			local targetRight = right:GetNeutralFrontierCell()
			if targetRight and not right:IsAttackActive() then right:StartOrReinforceAttack(targetRight.X, targetRight.Y) end
			left:Step()
			right:Step()
		end
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				assert(not (left:GetState(x, y) == 2 and right:GetState(x, y) == 2), "shared owners must never overlap")
			end
		end
		assertEqual(world:GetOwnedCount(1), left:GetOwnedCount(), "left shared count")
		assertEqual(world:GetOwnedCount(2), right:GetOwnedCount(), "right shared count")
	end

	do
		local simulation, spawnClaims, width, height = runScenario(TerritorySimulation, 1, base)
		assertEqual(#spawnClaims, 49, "radius-four spawn must be filled")
		assertEqual(simulation:GetOwnedCount(), 49, "spawn owned count")
		assertEqual(#simulation:Step(), 0, "idle Step must not grow")
		assertConnected(simulation, width, height)
		assert(not simulation:CanAttackNeutral(7, 7), "owned target must be rejected")
	end

	do
		local width, height = 15, 15
		local terrain = filled(width, height, 1)
		local components = filled(width, height, 1)
		terrain[1] = 0
		components[1] = 0
		terrain[width] = 4
		components[width] = 0
		components[width * height] = 2
		local simulation = TerritorySimulation.new(makeConfig(width, height, terrain, components, 7, 7, base))
		simulation:ClaimSpawn()
		assert(not simulation:CanAttackNeutral(0, 0), "water must be rejected")
		assert(not simulation:CanAttackNeutral(width - 1, 0), "impassable must be rejected")
		assert(not simulation:CanAttackNeutral(width - 1, height - 1), "disconnected component must be rejected")
	end

	do
		local first, _, width, height = runScenario(TerritorySimulation, 1, base)
		local second = select(1, runScenario(TerritorySimulation, 1, base))
		local remoteX, remoteY = 0, 0
		assert(first:StartOrReinforceAttack(remoteX, remoteY))
		assert(second:StartOrReinforceAttack(remoteX, remoteY))
		assertEqual(first:GetState(remoteX, remoteY), 0, "clicked remote tile must not teleport ownership")
		local orderA, orderB = {}, {}
		for _ = 1, 12 do
			for _, index in first:Step() do table.insert(orderA, index) end
			for _, index in second:Step() do table.insert(orderB, index) end
		end
		assertEqual(table.concat(orderA, ","), table.concat(orderB, ","), "same seed and clicks must be deterministic")
		assertConnected(first, width, height)
	end

	do
		local simulation = select(1, runScenario(TerritorySimulation, 1, base))
		assert(simulation:StartOrReinforceAttack(0, 0), "budgeted expansion starts")
		local beforeGrowth = simulation:GetAvailableTroops()
		assertEqual(#simulation:Step(0), 0, "a zero scheduler slice claims no cells")
		assert(simulation:GetAvailableTroops() >= beforeGrowth, "population still grows while waiting for a scheduler slice")
		local claimed = simulation:Step(3)
		assert(#claimed <= 3, "one owner cannot exceed its authoritative claim slice")
	end

	do
		local singleClaimConfig = prototypeWith(base, { StartingTroops = 100, NeutralAttackDivisor = 1 })
		local simulation, _, width, height = runScenario(TerritorySimulation, 1, singleClaimConfig)
		simulation:StartOrReinforceAttack(0, 0)
		local observedCompactnessChoice = false
		for _ = 1, 100 do
			if not simulation:IsAttackActive() then
				simulation:StartOrReinforceAttack(0, 0)
			end
			local ownedBefore = {}
			for y = 0, height - 1 do
				for x = 0, width - 1 do ownedBefore[y * width + x] = simulation:GetState(x, y) == 2 end
			end
			local function neighborsBefore(index)
				local x, y = index % width, math.floor(index / width)
				local count = 0
				for _, delta in { Vector2.new(-1, 0), Vector2.new(1, 0), Vector2.new(0, -1), Vector2.new(0, 1) } do
					local nx, ny = x + delta.X, y + delta.Y
					if nx >= 0 and nx < width and ny >= 0 and ny < height and ownedBefore[ny * width + nx] then count += 1 end
				end
				return count
			end
			local maxFrontierNeighbors = 0
			for y = 0, height - 1 do
				for x = 0, width - 1 do
					local index = y * width + x
					if simulation:GetState(x, y) == 1 then maxFrontierNeighbors = math.max(maxFrontierNeighbors, neighborsBefore(index)) end
				end
			end
			local claimed = simulation:Step()
			if maxFrontierNeighbors >= 2 and #claimed > 0 then
				assert(neighborsBefore(claimed[1]) >= 2, "compact frontier must beat one-neighbor outward cells")
				observedCompactnessChoice = true
				break
			end
		end
		assert(observedCompactnessChoice, "test must observe a concave compactness choice")
	end

	do
		local simulation = select(1, runScenario(TerritorySimulation, 1, base))
		assertEqual(simulation:GetAvailableTroops(), base.StartingTroops, "starting troops")
		assertEqual(simulation:GetAttackFraction(), 0.2, "default attack fraction")
		assertEqual(simulation:SetAttackFraction(0.4), 0.4, "attack slider fraction")
		assert(simulation:StartOrReinforceAttack(0, 0), "first attack should start")
		local firstCommit = math.floor(base.StartingTroops * 0.4)
		local afterFirst = base.StartingTroops - firstCommit
		assertEqual(simulation:GetAvailableTroops(), afterFirst, "slider-controlled first commitment")
		assertEqual(simulation:GetActiveAttackTroops(), firstCommit, "slider-controlled first active troops")
		simulation:SetAttackFraction(0.2)
		assert(simulation:StartOrReinforceAttack(0, 0), "second click should reinforce")
		local secondCommit = math.floor(afterFirst * 0.2)
		assertEqual(simulation:GetAvailableTroops(), afterFirst - secondCommit, "reinforcement commitment")
		assertEqual(simulation:GetActiveAttackTroops(), firstCommit + secondCommit, "reinforced active troops")
		assert(simulation:GetLiveFrontierCount() > 0, "live frontier count must be tracked separately")
		assert(simulation:CancelAttack(), "active attack should cancel")
		assertEqual(simulation:GetAvailableTroops(), base.StartingTroops, "cancel should return positive survivors")
		for y = 0, 14 do
			for x = 0, 14 do assert(simulation:GetState(x, y) ~= 1, "cancel must clear queued state") end
		end
	end

	do
		local costs = base.TerrainTroopCost
		for terrainType, expectedCost in costs do
			local simulation = select(1, runScenario(TerritorySimulation, terrainType, base))
			simulation:StartOrReinforceAttack(0, 0)
			local before = simulation:GetActiveAttackTroops()
			local claimed = simulation:Step()
			local after = simulation:GetActiveAttackTroops()
			assertEqual(before - after, #claimed * expectedCost, "terrain troop cost")
		end
		local committed = 5000
		local plainsBudget = (2000 * base.TerrainSpeed[1]) / committed
		local highlandBudget = (2000 * base.TerrainSpeed[2]) / committed
		local mountainBudget = (2000 * base.TerrainSpeed[3]) / committed
		assert(plainsBudget < highlandBudget and highlandBudget < mountainBudget, "normal commitment preserves terrain differences")
		assert(highlandBudget / plainsBudget >= 2, "highland resistance must be visibly stronger than plains")
		assert(mountainBudget / highlandBudget >= 1.5, "mountain resistance must be visibly stronger than highland")
	end

	do
		local speedConfig = prototypeWith(base, { StartingTroops = 5000, NeutralAttackDivisor = 1 })
		local totals = {}
		for terrainType = 1, 3 do
			local simulation = select(1, runScenario(TerritorySimulation, terrainType, speedConfig))
			simulation:StartOrReinforceAttack(0, 0)
			local total = 0
			for _ = 1, 60 do total += #simulation:Step() end
			totals[terrainType] = total
		end
		assert(totals[1] > totals[2], "plains must claim faster than highland")
		assert(totals[2] > totals[3], "highland must claim faster than mountain")
	end

	do
		assert(
			math.abs(base.ExpansionBudgetMultiplier - 0.65 * GameConfig.LandExpansionRateScale) < 0.000001,
			"expansion rate must use the central land expansion scale"
		)
		local slow = select(1, runScenario(TerritorySimulation, 1, base))
		local fastConfig = prototypeWith(base, { ExpansionBudgetMultiplier = 2 })
		local fast = select(1, runScenario(TerritorySimulation, 1, fastConfig))
		slow:StartOrReinforceAttack(0, 0)
		fast:StartOrReinforceAttack(0, 0)
		for _ = 1, 8 do
			slow:Step()
			fast:Step()
		end
		assert(fast:GetOwnedCount() > slow:GetOwnedCount(), "reduced budget must slow territory expansion")
	end

	do
		local width, height = 101, 101
		local terrain = table.create(width * height)
		local components = filled(width, height, 1)
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				terrain[y * width + x + 1] = if x < 50 then 1 else 3
			end
		end
		local simulation = TerritorySimulation.new(makeConfig(width, height, terrain, components, 50, 50, base))
		simulation:ClaimSpawn()
		simulation:StartOrReinforceAttack(0, 50)
		for _ = 1, 35 do simulation:Step() end
		local minX, maxX = 50, 50
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				if simulation:GetState(x, y) == 2 then
					minX, maxX = math.min(minX, x), math.max(maxX, x)
				end
			end
		end
		assert(50 - minX > maxX - 50, "mixed terrain must advance farther through plains than mountains")
		assertConnected(simulation, width, height)
	end

	do
		local lowTroops = prototypeWith(base, {
			StartingTroops = 10,
			NeutralAttackDivisor = 1,
			FrontierCaptureChance = 1,
		})
		local simulation = select(1, runScenario(TerritorySimulation, 1, lowTroops))
		simulation:StartOrReinforceAttack(0, 0)
		simulation:Step()
		assertEqual(simulation:GetActiveAttackTroops(), 0, "troop exhaustion must clamp to zero")
		assert(simulation:GetAvailableTroops() >= 10 and simulation:GetAvailableTroops() < 20, "fully consumed attack troops retain baseline population growth")
		assert(not simulation:IsAttackActive(), "exhausted attack must stop")
	end

	do
		local simulation = select(1, runScenario(TerritorySimulation, 1, base))
		local beforeGrant = simulation:GetAvailableTroops()
		assertEqual(simulation:DebugGrantAvailableTroops(100000), 100000, "developer grant reports exact amount")
		assertEqual(simulation:GetAvailableTroops(), beforeGrant + 100000, "developer grant adds exact reserve troops")
		assertEqual(simulation:DebugGrantAvailableTroops(-1), 0, "developer grant rejects negative amounts")
	end

	do
		local simulation = select(1, runScenario(TerritorySimulation, 1, base))
		local expectedMax = 2 * (math.pow(49, 0.6) * 1000 + 50000)
		assert(math.abs(simulation:GetMaxTroops() - expectedMax) < 0.001, "maximum troops formula")
		local beforeIdle = simulation:GetAvailableTroops()
		simulation:Step()
		local idleIncrease = simulation:GetAvailableTroops() - beforeIdle
		assert(idleIncrease > 0, "available troops regenerate while idle")

		simulation:StartOrReinforceAttack(0, 0)
		local availableBeforeAttackTick = simulation:GetAvailableTroops()
		local activeBefore = simulation:GetActiveAttackTroops()
		local maxBefore = simulation:GetMaxTroops()
		local claimed = simulation:Step()
		assert(simulation:GetAvailableTroops() > availableBeforeAttackTick, "available troops regenerate during attack")
		assertEqual(
			activeBefore - simulation:GetActiveAttackTroops(),
			#claimed * base.TerrainTroopCost[1],
			"active attack troops only incur expansion losses"
		)
		assert(simulation:GetMaxTroops() > maxBefore, "land gained raises maximum troops in the same attack")

		local farBelow = simulation:GetAvailableTroops()
		simulation:CancelAttack()
		simulation._availableTroops = simulation:GetMaxTroops() - 1
		local nearMaximum = simulation:GetAvailableTroops()
		simulation:Step()
		local nearIncrease = simulation:GetAvailableTroops() - nearMaximum
		assert(nearIncrease > 0 and nearIncrease < idleIncrease, "regeneration slows near maximum")
		assert(simulation:GetAvailableTroops() <= simulation:GetMaxTroops(), "regeneration never exceeds maximum")
		simulation._availableTroops = farBelow
	end

	do
		local capacities = {}
		local growthRates = {}
		for _, radius in { 1, 4, 8 } do
			local config = prototypeWith(base, { SpawnRadius = radius })
			local simulation = select(1, runScenario(TerritorySimulation, 1, config))
			table.insert(capacities, { owned = simulation:GetOwnedCount(), maximum = simulation:GetMaxTroops() })
			simulation:Step()
			table.insert(growthRates, simulation:GetTroopReplenishPerSecond())
		end
		assert(capacities[1].maximum < capacities[2].maximum and capacities[2].maximum < capacities[3].maximum, "capacity rises with land")
		assert(growthRates[1] < growthRates[2] and growthRates[2] < growthRates[3], "population replenishment rises with owned land area")
		local firstGain = (capacities[2].maximum - capacities[1].maximum) / (capacities[2].owned - capacities[1].owned)
		local secondGain = (capacities[3].maximum - capacities[2].maximum) / (capacities[3].owned - capacities[2].owned)
		assert(firstGain > secondGain, "capacity has diminishing per-cell returns")
	end

	do
		local width, height = 201, 201
		local terrain = filled(width, height, 1)
		local components = filled(width, height, 1)
		local simulation = TerritorySimulation.new(makeConfig(width, height, terrain, components, 100, 100, base))
		simulation:ClaimSpawn()
		local safety = 0
		while simulation:GetOwnedCount() < 2000 and safety < 20000 do
			if not simulation:IsAttackActive() then simulation:StartOrReinforceAttack(0, 0) end
			simulation:Step()
			safety += 1
		end
		assert(simulation:GetOwnedCount() >= 2000, "large shape test must reach target size")
		local diagnostics = simulation:GetDiagnostics()
		assert(diagnostics.boundingBoxDensity < 0.92, "large flat territory must retain a visibly irregular border")
		assert(diagnostics.boundingBoxDensity > 0.60, "organic growth must remain compact rather than forming tendrils")
		local boxWidth = diagnostics.boundingBox.maxX - diagnostics.boundingBox.minX + 1
		local boxHeight = diagnostics.boundingBox.maxY - diagnostics.boundingBox.minY + 1
		assert(math.max(boxWidth, boxHeight) / math.min(boxWidth, boxHeight) < 1.6, "organic growth must stay roughly balanced")
		local ownedCorners = 0
		for _, corner in diagnostics.corners do if corner.owned then ownedCorners += 1 end end
		assert(ownedCorners < 4, "frontier shape must retain irregular bounding-box corners")
		local unique = {}
		local descents, ascents = 0, 0
		for position, index in diagnostics.claimedIndices do
			assert(not unique[index], "a cell must never be claimed twice")
			unique[index] = true
			if position > 1 then
				if index < diagnostics.claimedIndices[position - 1] then descents += 1 else ascents += 1 end
			end
		end
		assert(descents > 20 and ascents > 20, "row-major order must not dominate claim order")
		assertConnected(simulation, width, height)
	end

	print("Milestone 3 TerritorySimulation specs passed")
	return true
end

return Spec
