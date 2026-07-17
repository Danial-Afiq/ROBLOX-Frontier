local Spec = {}

local function makeSimulation()
	local simulation = { gained = {}, lost = {} }
	function simulation:GainConqueredCell(x, y)
		table.insert(self.gained, Vector2.new(x, y))
		return true
	end
	function simulation:LoseConqueredCell(x, y)
		table.insert(self.lost, Vector2.new(x, y))
		return true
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

local function buildRing(world, ownerId, minX, minY, maxX, maxY, skippedIndex)
	for y = minY, maxY do
		for x = minX, maxX do
			if x == minX or x == maxX or y == minY or y == maxY then
				local index = y * world:GetWidth() + x
				if index ~= skippedIndex then claim(world, ownerId, x, y) end
			end
		end
	end
end

function Spec.Run()
	local scripts = game.StarterPlayer.StarterPlayerScripts
	local TerritoryAnnexation = require(scripts.TerritoryAnnexation)
	local TerritoryWorld = require(scripts.TerritoryWorld)

	do
		local width, height = 9, 9
		local world = TerritoryWorld.new(width, height)
		local mapData = makeMap(width, height)
		local ownerOne, ownerTwo = makeSimulation(), makeSimulation()
		local closingIndex = 2 * width + 4
		buildRing(world, 1, 2, 2, 6, 6, closingIndex)
		claim(world, 2, 4, 4)
		claim(world, 2, 5, 4)
		claim(world, 1, 4, 2)

		local annexation = TerritoryAnnexation.new({
			World = world,
			MapData = mapData,
			CellBudgetPerStep = 2,
			JobSliceCells = 1,
		})
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		assert(annexation:QueueChanges({ closingIndex }) > 0, "a plausible closure queues incremental annexation work")
		local annexed = {}
		local steps = 0
		while annexation:HasPendingWork() do
			steps += 1
			assert(steps < 100, "budgeted annexation finishes a small enclosed pocket")
			local batch, used = annexation:Step()
			assert(used <= 2, "annexation never exceeds its configured per-step cell budget")
			for _, index in batch do table.insert(annexed, index) end
		end
		assert(#annexed == 9, "a completed ring annexes every cell in a mixed nine-cell pocket")
		for y = 3, 5 do
			for x = 3, 5 do assert(world:GetOwnerId(x, y) == 1, "the surrounding owner receives the pocket") end
		end
		assert(#ownerOne.gained == 9, "annexed neutral and rival cells update the capturing simulation")
		assert(#ownerTwo.lost == 2 and world:GetOwnedCount(2) == 0, "annexed rival cells update the former owner")
		assert(world:GetOwnedCount(1) == 25, "annexation keeps world ownership counts exact")
	end

	do
		local width, height = 9, 9
		local world = TerritoryWorld.new(width, height)
		local mapData = makeMap(width, height)
		local ownerOne = makeSimulation()
		local firstGap = 2 * width + 4
		local secondGap = 4 * width + 2
		buildRing(world, 1, 2, 2, 6, 6, firstGap)
		-- Leave a second opening after closing the first one.
		assert(world:TryTransfer(1, 2, 2, 4))
		claim(world, 1, 4, 2)
		local ownerTwo = makeSimulation()
		local annexation = TerritoryAnnexation.new({ World = world, MapData = mapData })
		annexation:RegisterOwner(1, ownerOne)
		annexation:RegisterOwner(2, ownerTwo)
		assert(#annexation:ResolveAround({ firstGap }) == 0, "an open land route prevents annexation")
		assert(world:GetOwnerIdByIndex(secondGap) == 2, "the open boundary remains with its current owner")
	end

	do
		local width, height = 7, 7
		local water = { [2 * width + 3] = true }
		local world = TerritoryWorld.new(width, height)
		local mapData = makeMap(width, height, water)
		local ownerOne = makeSimulation()
		for _, point in { Vector2.new(4, 3), Vector2.new(3, 4), Vector2.new(2, 2), Vector2.new(2, 4) } do
			claim(world, 1, point.X, point.Y)
		end
		claim(world, 1, 2, 3)
		local annexation = TerritoryAnnexation.new({ World = world, MapData = mapData })
		annexation:RegisterOwner(1, ownerOne)
		assert(#annexation:ResolveAround({ 3 * width + 2 }) == 0, "shoreline-adjacent land is not treated as an enclosed pocket")
		assert(world:GetOwnerId(3, 3) == 0, "shoreline pocket stays neutral")
	end

	do
		local width, height = 9, 9
		local world = TerritoryWorld.new(width, height)
		local mapData = makeMap(width, height)
		local ownerOne = makeSimulation()
		local closingIndex = 2 * width + 4
		buildRing(world, 1, 2, 2, 6, 6, closingIndex)
		claim(world, 1, 4, 2)
		local annexation = TerritoryAnnexation.new({ World = world, MapData = mapData, MaxPocketCells = 4 })
		annexation:RegisterOwner(1, ownerOne)
		assert(#annexation:ResolveAround({ closingIndex }) == 0, "oversized pocket scans stop at the configured safety cap")
	end

	print("TerritoryAnnexation specs passed")
	return true
end

return Spec
