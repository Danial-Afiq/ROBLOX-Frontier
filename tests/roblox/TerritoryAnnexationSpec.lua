local Spec = {}

local function makeSimulation()
	local simulation = { gained = {}, lost = {} }
	function simulation:GainConqueredCells(indices)
		for _, index in indices do table.insert(self.gained, index) end
		return #indices
	end
	function simulation:LoseConqueredCells(indices)
		for _, index in indices do table.insert(self.lost, index) end
		return #indices
	end
	return simulation
end

local function makeMap(width, height, waterCells)
	waterCells = waterCells or {}
	return {
		Width = width,
		Height = height,
		GetTerrainType = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return if waterCells[y * width + x] then 0 else 1
		end,
	}
end

local function claim(world, ownerId, x, y)
	assert(world:TryClaim(ownerId, x, y), string.format("failed to claim (%d, %d)", x, y))
end

local function claimRect(world, ownerId, minX, minY, maxX, maxY)
	for y = minY, maxY do
		for x = minX, maxX do claim(world, ownerId, x, y) end
	end
end

local function buildRing(world, ownerId, minX, minY, maxX, maxY)
	for y = minY, maxY do
		for x = minX, maxX do
			if x == minX or x == maxX or y == minY or y == maxY then claim(world, ownerId, x, y) end
		end
	end
end

function Spec.Run()
	local scripts = game.ServerScriptService:WaitForChild("OpenFrontServer")
	local TerritoryAnnexation = require(scripts.TerritoryAnnexation)
	local TerritoryWorld = require(scripts.TerritoryWorld)

	do
		local width, height = 11, 11
		local world = TerritoryWorld.new(width, height)
		local ownerOne, ownerTwo = makeSimulation(), makeSimulation()
		buildRing(world, 1, 2, 2, 8, 8)
		claimRect(world, 2, 3, 3, 7, 7)
		local annexation = TerritoryAnnexation.new({ World = world, MapData = makeMap(width, height) })
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		local changed = annexation:EvaluateOwner(2)
		assert(#changed == 25, "an inland component surrounded by one enemy is annexed")
		assert(world:GetOwnedCount(2) == 0 and world:GetOwnedCount(1) == 49,
			"annexation transfers exact world ownership counts")
		assert(#ownerOne.gained == 25 and #ownerTwo.lost == 25,
			"bulk simulation ownership remains synchronized")
	end

	do
		local width, height = 11, 11
		local world = TerritoryWorld.new(width, height)
		local ownerOne = makeSimulation()
		buildRing(world, 1, 2, 2, 8, 8)
		local annexation = TerritoryAnnexation.new({ World = world, MapData = makeMap(width, height) })
		annexation:RegisterOwner(1, ownerOne)
		assert(#annexation:EvaluateOwner(1) == 0, "neutral-only holes are not annexation targets")
		assert(world:GetOwnerId(5, 5) == 0, "neutral territory remains neutral")
	end

	do
		local width, height = 11, 11
		local waterIndex = 5 * width + 2
		local world = TerritoryWorld.new(width, height)
		local ownerOne, ownerTwo = makeSimulation(), makeSimulation()
		buildRing(world, 1, 2, 2, 8, 8)
		claimRect(world, 2, 3, 3, 7, 7)
		-- Static water beside the victim marks the component as shoreline. World
		-- ownership remains unchanged because terrain and owner data are separate.
		local annexation = TerritoryAnnexation.new({
			World = world,
			MapData = makeMap(width, height, { [waterIndex] = true }),
		})
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		assert(#annexation:EvaluateOwner(2) == 0, "shore-connected territory is protected")
		assert(world:GetOwnedCount(2) == 25, "shore protection leaves ownership unchanged")
	end

	do
		local width, height = 24, 16
		local world = TerritoryWorld.new(width, height)
		local one, victim, three = makeSimulation(), makeSimulation(), makeSimulation()
		-- The victim's larger mainland touches the map edge and is protected.
		-- Keep the edge-connected mainland as the largest border cluster so the
		-- enclosed pocket exercises OpenFront's smaller-cluster heuristic.
		claimRect(world, 2, 0, 0, 9, 9)
		-- A secondary component is bordered by two enemies.
		buildRing(world, 1, 13, 4, 19, 10)
		for x = 13, 19 do
			assert(world:TryTransfer(1, 3, x, 4), "top edge becomes owner three")
		end
		claimRect(world, 2, 14, 5, 18, 9)
		local fakeCombat = {}
		function fakeCombat:GetIncomingAttackers(targetId)
			assert(targetId == 2)
			return { { ownerId = 3, troops = 5000 }, { ownerId = 1, troops = 1000 } }
		end
		function fakeCombat:OnOwnerEliminated() end
		local annexation = TerritoryAnnexation.new({
			World = world,
			MapData = makeMap(width, height),
			CombatManager = fakeCombat,
		})
		annexation:RegisterOwner(1, one)
		annexation:RegisterOwner(2, victim)
		annexation:RegisterOwner(3, three)
		local changed = annexation:EvaluateOwner(2)
		assert(#changed == 25, "the surrounded secondary component is removed")
		assert(world:GetOwnerId(16, 7) == 3, "the largest active adjacent attack receives the component")
		assert(world:GetOwnerId(1, 1) == 2, "the victim's map-edge mainland remains intact")
	end

	do
		local width, height = 20, 20
		local world = TerritoryWorld.new(width, height)
		local large, small = makeSimulation(), makeSimulation()
		claimRect(world, 2, 8, 8, 11, 11)
		claim(world, 2, 2, 2)
		claim(world, 2, 17, 17)
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				if world:IsNeutral(x, y) then claim(world, 1, x, y) end
			end
		end
		local annexation = TerritoryAnnexation.new({ World = world, MapData = makeMap(width, height) })
		annexation:RegisterOwner(1, large)
		annexation:RegisterOwner(2, small)
		local largeBefore = world:GetOwnedCount(1)
		assert(#annexation:EvaluateOwner(1) == 0, "a surrounded small player cannot reverse-annex the large owner")
		assert(world:GetOwnedCount(1) == largeBefore, "inverse-annexation guard preserves the surrounding owner")
		assert(#annexation:EvaluateOwner(2) == 18 and world:GetOwnedCount(2) == 0,
			"the actually surrounded small owner is annexed")
	end

	do
		local width, height = 11, 11
		local world = TerritoryWorld.new(width, height)
		local ownerOne, ownerTwo = makeSimulation(), makeSimulation()
		buildRing(world, 1, 2, 2, 8, 8)
		claimRect(world, 2, 3, 3, 7, 7)
		local annexation = TerritoryAnnexation.new({ World = world, MapData = makeMap(width, height) })
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		local clusters = annexation:_calculateClusters(2)
		assert(#clusters == 1, "test fixture has one victim border cluster")
		assert(world:TryTransfer(2, 1, 3, 3), "ownership changes before transfer")
		assert(#annexation:_removeCluster(2, clusters[1]) == 0,
			"pre-transfer ownership revalidation aborts a stale cluster")
	end

	do
		local width, height = 11, 11
		local world = TerritoryWorld.new(width, height)
		local ownerOne, ownerTwo = makeSimulation(), makeSimulation()
		local annexation = TerritoryAnnexation.new({
			World = world,
			MapData = makeMap(width, height),
			ClusterIntervalTicks = 20,
			TinyOwnerThreshold = 0,
			MaxOwnerChecksPerTick = 1,
			TimeBudgetMilliseconds = 100,
		})
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		world:SetCurrentTick(3)
		buildRing(world, 1, 2, 2, 8, 8)
		claimRect(world, 2, 3, 3, 7, 7)
		assert(#annexation:Step(10) == 0, "regular owner checks wait for their staggered cadence")
		assert(#annexation:Step(25) == 0, "the first due owner consumes the configured one-owner slice")
		local changed = annexation:Step(26)
		assert(#changed == 25, "a dirty due owner is evaluated on the scheduled pass")
		local diagnostics = annexation:GetDiagnostics()
		assert(diagnostics.scannedOwners <= 1, "owner checks obey the per-tick scheduler cap")
		assert(diagnostics.visitedBorderTiles < width * height,
			"normal detection visits maintained borders rather than scanning the map")
	end

	do
		local width, height = 12, 12
		local world = TerritoryWorld.new(width, height)
		local attacker, victim = makeSimulation(), makeSimulation()
		local annexation = TerritoryAnnexation.new({
			World = world,
			MapData = makeMap(width, height),
			ClusterIntervalTicks = 20,
			TinyOwnerThreshold = 100,
			MaxOwnerChecksPerTick = 8,
			TimeBudgetMilliseconds = 100,
		})
		annexation:RegisterOwner(1, attacker)
		annexation:RegisterOwner(2, victim)

		world:SetCurrentTick(3)
		for y = 3, 8 do
			for x = 3, 8 do
				if x == 3 or x == 8 or y == 3 or y == 8 then
					if not (x == 5 and y == 3) then claim(world, 1, x, y) end
				elseif not (x == 5 and y == 5) then
					claim(world, 2, x, y)
				end
			end
		end
		claim(world, 2, 5, 5)
		assert(#annexation:Step(25) == 0, "the victim's dirty pass sees the neutral opening")

		world:SetCurrentTick(26)
		claim(world, 1, 5, 3)
		assert(#annexation:Step(50) == 0,
			"closing a neutral ring changes only the attacker and does not wake the victim")
		assert(world:GetOwnedCount(2) == 16, "the enclosed but unchanged owner remains alive")

		world:SetCurrentTick(51)
		assert(world:TryTransfer(2, 1, 4, 4), "combat-like ownership loss dirties the victim")
		local changed = annexation:Step(51)
		assert(#changed == 15 and world:GetOwnedCount(2) == 0,
			"a later victim tile change allows the scheduled enclosure cleanup")
	end

	print("TerritoryAnnexation specs passed")
	return true
end

return Spec
