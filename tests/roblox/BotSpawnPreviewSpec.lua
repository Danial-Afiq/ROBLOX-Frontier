local Spec = {}

function Spec.Run()
	local scripts = game.StarterPlayer.StarterPlayerScripts
	local BotSpawnPreview = require(scripts.BotSpawnPreview)
	local GameConfig = require(scripts.GameConfig)
	local width, height = 240, 120
	local mapData = {
		Width = width,
		Height = height,
		IsSpawnable = function(x, y) return x >= 0 and x < width and y >= 0 and y < height end,
	}
	local container = Instance.new("Frame")
	local preview = BotSpawnPreview.new({
		MapContainer = container,
		MapData = mapData,
		BotCount = 4,
		FirstOwnerId = 2,
		Seed = 123456,
	})
	local before = {}
	for _, child in container:GetChildren() do
		if child.Name:sub(1, 15) == "BotSpawnPreview" then before[child.Name] = child.Position end
	end
	local markerCount = 0
	for _ in before do markerCount += 1 end
	assert(markerCount == 4, "all tentative bot spawns must be visible")

	for _ = 1, 100 do preview:_step(GameConfig.BotPreviewMoveCheckSeconds) end
	local changed = false
	for _, child in container:GetChildren() do
		if before[child.Name] and child.Position ~= before[child.Name] then changed = true break end
	end
	assert(changed, "some bots must reconsider their spawn during selection")

	local roster = preview:FreezeRoster()
	assert(#roster == 4, "frozen roster count")
	for _, descriptor in roster do
		assert(descriptor.spawn ~= nil and mapData.IsSpawnable(descriptor.spawn.X, descriptor.spawn.Y), "frozen bot spawn must be valid land")
		assert(descriptor.name ~= "" and descriptor.color ~= nil, "identity follows the bot into gameplay")
	end
	preview:Destroy()
	container:Destroy()
	print("BotSpawnPreview specs passed")
	return true
end

return Spec
