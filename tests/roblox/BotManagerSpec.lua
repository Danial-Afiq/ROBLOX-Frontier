local Spec = {}

function Spec.Run()
	local scripts = game.StarterPlayer.StarterPlayerScripts
	local TerritoryWorld = require(scripts.TerritoryWorld)
	local BotManager = require(scripts.BotManager)
	local CombatManager = require(scripts.CombatManager)
	local GameConfig = require(scripts.GameConfig)
	local width, height = 240, 120
	local world = TerritoryWorld.new(width, height)
	assert(world:TryClaim(1, 120, 60), "player seed")

	local renderer = { palettes = {}, queued = 0 }
	function renderer:RegisterOwner(ownerId, color, alpha, borderColor, borderAlpha)
		self.palettes[ownerId] = { color = color, alpha = alpha, borderColor = borderColor, borderAlpha = borderAlpha }
	end
	function renderer:QueueClaims(indices)
		self.queued += #indices
	end

	local mapData = {
		Width = width,
		Height = height,
		IsSpawnable = function(x, y) return x >= 0 and x < width and y >= 0 and y < height end,
		GetTerrainType = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return 1
		end,
		GetLandComponentId = function(x, y)
			if x < 0 or x >= width or y < 0 or y >= height then return nil end
			return 1
		end,
	}
	local container = Instance.new("Frame")
	local manager = BotManager.new({
		World = world,
		Renderer = renderer,
		MapData = mapData,
		MapContainer = container,
		PlayerSpawn = Vector2.new(120, 60),
		BotCount = 15,
		FirstOwnerId = 2,
		Seed = 98765,
	})
	local bots = manager:GetBots()
	local combat = CombatManager.new({ World = world, MapData = mapData, Seed = 44321 })
	local playerSimulation = {
		GetAvailableTroops = function() return GameConfig.StartingTroops end,
		GetMaxTroops = function() return 100000 end,
		GetActiveAttackTroops = function() return 0 end,
		GetCombatFrontier = function() return {} end,
		GetAdjacentEnemyOwnerIds = function() return {} end,
	}
	combat:RegisterOwner(1, playerSimulation, { name = "Player", isBot = false })
	for _, bot in bots do
		combat:RegisterOwner(bot.ownerId, bot.simulation, { name = bot.name, isBot = true })
	end
	manager:SetCombatManager(combat)
	assert(#bots == 15, "exactly fifteen bots must spawn")
	local names, ownerIds = {}, {}
	local initialOwned = 0
	for _, bot in bots do
		assert(not names[bot.name], "bot names must be unique")
		assert(not ownerIds[bot.ownerId], "bot owner IDs must be unique")
		names[bot.name], ownerIds[bot.ownerId] = true, true
		assert(bot.simulation:GetAvailableTroops() == GameConfig.StartingTroops, "bots use the configured starting troops")
		assert(bot.aiProfile ~= nil, "each bot receives an individual strategic profile")
		assert(bot.aiProfile.triggerRatio >= 0.50 and bot.aiProfile.triggerRatio <= 0.60, "bot trigger range")
		assert(bot.aiProfile.reserveRatio >= 0.30 and bot.aiProfile.reserveRatio <= 0.40, "bot reserve range")
		local _, saturation, value = bot.color:ToHSV()
		assert(saturation <= 0.46 and value <= 0.78, "bot colors must stay deliberately muted")
		assert(world:GetOwnerId(bot.spawn.X, bot.spawn.Y) == bot.ownerId, "bot owns its capital")
		assert(renderer.palettes[bot.ownerId] ~= nil, "bot palette registered")
		initialOwned += bot.simulation:GetOwnedCount()
	end
	assert(world:GetOwnerId(120, 60) == 1, "bots must not overwrite player territory")

	for _ = 1, 250 do manager:Step(0.1) end
	local expandedOwned = 0
	for _, bot in bots do
		expandedOwned += bot.simulation:GetOwnedCount()
		assert(world:GetOwnedCount(bot.ownerId) == bot.simulation:GetOwnedCount(), "world and bot ownership remain consistent")
	end
	assert(expandedOwned > initialOwned, "bots must decide to expand on their own")
	assert(world:GetOwnerId(120, 60) == 1, "autonomous growth must not attack the player")
	assert(renderer.queued >= expandedOwned, "renderer receives bot claims")

	manager:Destroy()
	container:Destroy()
	print("BotManager specs passed")
	return true
end

return Spec
