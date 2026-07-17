local TerritorySimulation = require(script.Parent:WaitForChild("TerritorySimulation"))
local GameConfig = require(script.Parent:WaitForChild("GameConfig"))
local BotCombatAI = require(script.Parent:WaitForChild("BotCombatAI"))

local BotManager = {}
BotManager.__index = BotManager

local NAME_PREFIXES = {
	"Xeno", "New", "Iron", "Ashen", "Northern", "Silent", "Solar", "Crimson",
	"Verdant", "Outer", "Free", "Obsidian", "Nomad", "Eastern", "Frontier",
}
local NAME_SUFFIXES = {
	"Insurgency", "Frontier", "Collective", "Covenant", "Republic", "League",
	"Dominion", "Tribes", "Alliance", "Order", "Federation", "Host", "Realm",
}

local function formatCompact(value: number): string
	if value >= 1000000 then return string.format("%.2fM", value / 1000000) end
	if value >= 100000 then return string.format("%.0fK", value / 1000) end
	if value >= 10000 then return string.format("%.1fK", value / 1000) end
	if value >= 1000 then return string.format("%.2fK", value / 1000) end
	return tostring(math.floor(value + 0.5))
end

local function makeUniqueName(random, used, ordinal)
	for _ = 1, 200 do
		local name = NAME_PREFIXES[random:NextInteger(1, #NAME_PREFIXES)] .. " "
			.. NAME_SUFFIXES[random:NextInteger(1, #NAME_SUFFIXES)]
		if not used[name] then used[name] = true return name end
	end
	local fallback = "Neutral Tribe " .. tostring(ordinal)
	used[fallback] = true
	return fallback
end

function BotManager.CreateRoster(count: number, seed: number, firstOwnerId: number?)
	assert(type(count) == "number" and count % 1 == 0 and count >= 0, "Bot count must be a non-negative integer")
	local firstId = firstOwnerId or GameConfig.BotFirstOwnerId
	assert(firstId >= 1 and firstId + count - 1 <= 255, "Bot owner IDs must fit in one byte")
	local random = Random.new(seed)
	local baseHue = random:NextNumber()
	local usedNames = {}
	local roster = {}
	for ordinal = 1, count do
		local hue = (baseHue + (ordinal - 1) * 0.61803398875) % 1
		table.insert(roster, {
			ordinal = ordinal,
			ownerId = firstId + ordinal - 1,
			name = makeUniqueName(random, usedNames, ordinal),
			color = Color3.fromHSV(
				hue,
				random:NextNumber(GameConfig.BotSaturationMin, GameConfig.BotSaturationMax),
				random:NextNumber(GameConfig.BotValueMin, GameConfig.BotValueMax)
			),
			attackFraction = random:NextNumber(GameConfig.BotAttackFractionMin, GameConfig.BotAttackFractionMax),
			aggression = random:NextNumber(GameConfig.BotAggressionMin, GameConfig.BotAggressionMax),
		})
	end
	return roster
end

local function createBotLabel(parent: Instance, name: string, color: Color3)
	local frame = Instance.new("Frame")
	frame.Name = "BotLabel_" .. name:gsub("%W", "")
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Size = UDim2.fromOffset(190, 46)
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.Active = false
	frame.Interactable = false
	frame.ZIndex = 5
	frame.Parent = parent

	local scale = Instance.new("UIScale")
	scale.Scale = 0.54
	scale.Parent = frame

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "TribeName"
	nameLabel.Size = UDim2.new(1, 0, 0, 27)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.Text = name
	nameLabel.TextColor3 = color:Lerp(Color3.new(0, 0, 0), 0.68)
	nameLabel.TextStrokeColor3 = Color3.fromRGB(226, 229, 220)
	nameLabel.TextStrokeTransparency = 0.48
	nameLabel.TextSize = 19
	nameLabel.TextScaled = false
	nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
	nameLabel.Active = false
	nameLabel.ZIndex = 5
	nameLabel.Parent = frame

	local troopLabel = Instance.new("TextLabel")
	troopLabel.Name = "TroopCount"
	troopLabel.Position = UDim2.fromOffset(0, 25)
	troopLabel.Size = UDim2.new(1, 0, 0, 19)
	troopLabel.BackgroundTransparency = 1
	troopLabel.Font = Enum.Font.GothamBold
	troopLabel.Text = "25.0K"
	troopLabel.TextColor3 = nameLabel.TextColor3
	troopLabel.TextStrokeColor3 = nameLabel.TextStrokeColor3
	troopLabel.TextStrokeTransparency = 0.52
	troopLabel.TextSize = 13
	troopLabel.Active = false
	troopLabel.ZIndex = 5
	troopLabel.Parent = frame
	return frame, scale, troopLabel
end

function BotManager.new(config)
	assert(config.World, "World is required")
	assert(config.Renderer, "Renderer is required")
	assert(config.MapData, "MapData is required")
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer is required")

	local self = setmetatable({}, BotManager)
	self._world = config.World
	self._renderer = config.Renderer
	self._mapData = config.MapData
	self._mapContainer = config.MapContainer
	self._count = config.BotCount or GameConfig.BotCount
	self._firstOwnerId = config.FirstOwnerId or GameConfig.BotFirstOwnerId
	self._random = Random.new(config.Seed or math.floor(os.clock() * 1000000) % 2147483647)
	self._roster = config.Roster or BotManager.CreateRoster(
		self._count,
		self._random:NextInteger(1, 2147483646),
		self._firstOwnerId
	)
	self._bots = {}
	self._elapsed = 0
	self._zoom = 1
	self._destroyed = false
	self._combatManager = nil
	self:_spawnBots(config.PlayerSpawn)
	return self
end

function BotManager:_findSpawn(existing, playerSpawn)
	local minimumDistanceSquared = GameConfig.BotSpawnMinDistance * GameConfig.BotSpawnMinDistance
	for attempt = 1, 6000 do
		local x = self._random:NextInteger(0, self._mapData.Width - 1)
		local y = self._random:NextInteger(0, self._mapData.Height - 1)
		if self._mapData.IsSpawnable(x, y) and self._world:IsNeutral(x, y) then
			local farEnough = true
			if playerSpawn then
				local dx, dy = x - playerSpawn.X, y - playerSpawn.Y
				farEnough = dx * dx + dy * dy >= minimumDistanceSquared
			end
			if farEnough then
				for _, point in existing do
					local dx, dy = x - point.X, y - point.Y
					if dx * dx + dy * dy < minimumDistanceSquared then farEnough = false break end
				end
			end
			if farEnough or attempt > 5000 then return Vector2.new(x, y) end
		end
	end
	return nil
end

function BotManager:_recordClaims(bot, claims)
	for _, index in claims do
		bot.sumX += index % self._mapData.Width
		bot.sumY += math.floor(index / self._mapData.Width)
		bot.centroidCount += 1
	end
	if bot.centroidCount > 0 then
		bot.label.Position = UDim2.fromScale(
			(bot.sumX / bot.centroidCount + 0.5) / self._mapData.Width,
			(bot.sumY / bot.centroidCount + 0.5) / self._mapData.Height
		)
	end
end

function BotManager:_updateBotLabel(bot)
	local combatTroops = if self._combatManager then self._combatManager:GetCommittedTroops(bot.ownerId) else 0
	bot.troopLabel.Text = formatCompact(
		bot.simulation:GetAvailableTroops() + bot.simulation:GetActiveAttackTroops() + combatTroops
	)
	local centroid = bot.simulation:GetOwnedCentroid()
	if centroid then
		bot.label.Position = UDim2.fromScale(
			(centroid.X + 0.5) / self._mapData.Width,
			(centroid.Y + 0.5) / self._mapData.Height
		)
	end
	local territoryScale = math.clamp(0.43 + math.pow(math.max(bot.simulation:GetOwnedCount(), 1) / 400, 0.25) * 0.24, 0.48, 1.0)
	local zoomScale = math.clamp(0.90 + math.log(math.max(1, self._zoom)) * 0.10, 0.90, 1.18)
	bot.labelScale.Scale = territoryScale * zoomScale
end

function BotManager:_spawnBots(playerSpawn)
	local spawnPoints = {}
	for ordinal, descriptor in self._roster do
		local spawn = descriptor.spawn
		local preferredValid = spawn ~= nil and self._mapData.IsSpawnable(spawn.X, spawn.Y) and self._world:IsNeutral(spawn.X, spawn.Y)
		if preferredValid and playerSpawn then
			local dx, dy = spawn.X - playerSpawn.X, spawn.Y - playerSpawn.Y
			preferredValid = dx * dx + dy * dy >= 12 * 12
		end
		if not preferredValid then spawn = self:_findSpawn(spawnPoints, playerSpawn) end
		if spawn == nil then warn("Could not find land for bot", ordinal) break end
		table.insert(spawnPoints, spawn)
		local ownerId, color, name = descriptor.ownerId, descriptor.color, descriptor.name
		self._renderer:RegisterOwner(ownerId, color, 150, color:Lerp(Color3.new(0, 0, 0), 0.54), 215)

		local simulation = TerritorySimulation.new({
			Width = self._mapData.Width,
			Height = self._mapData.Height,
			SpawnX = spawn.X,
			SpawnY = spawn.Y,
			GetTerrainType = self._mapData.GetTerrainType,
			GetLandComponentId = self._mapData.GetLandComponentId,
			CanClaimCell = function(x, y) return self._world:IsNeutral(x, y) end,
			ClaimCell = function(x, y) return self._world:TryClaim(ownerId, x, y) end,
			OwnerId = ownerId,
			GetCellOwnerId = function(x, y) return self._world:GetOwnerId(x, y) end,
			Seed = ownerId * 7919 + spawn.Y * self._mapData.Width + spawn.X,
		})
		simulation:SetAttackFraction(descriptor.attackFraction)
		local label, labelScale, troopLabel = createBotLabel(self._mapContainer, name, color)
		local bot = {
			ownerId = ownerId, name = name, color = color, spawn = spawn,
			simulation = simulation, label = label, labelScale = labelScale, troopLabel = troopLabel,
			aggression = descriptor.aggression,
			nextThink = self._random:NextInteger(GameConfig.BotAttackTickMin, GameConfig.BotAttackTickMax)
				* TerritorySimulation.PrototypeConfig.TickIntervalSeconds,
			sumX = 0, sumY = 0, centroidCount = 0,
		}
		table.insert(self._bots, bot)
		local claims = simulation:ClaimSpawn()
		self:_recordClaims(bot, claims)
		self._renderer:QueueClaims(claims, function(x, y) return self._world:GetOwnerId(x, y) end)
		self:_updateBotLabel(bot)
	end
end

function BotManager:Step(deltaTime: number)
	if self._destroyed then return {} end
	self._elapsed += deltaTime
	local allClaims = {}
	for _, bot in self._bots do
		if self._world:GetOwnedCount(bot.ownerId) <= 0 then
			bot.label.Visible = false
			continue
		end
		local claims = bot.simulation:Step()
		if #claims > 0 then
			for _, index in claims do table.insert(allClaims, index) end
			self:_recordClaims(bot, claims)
			self._renderer:QueueClaims(claims, function(x, y) return self._world:GetOwnerId(x, y) end)
		end
		if self._elapsed >= bot.nextThink then
			if bot.combatAI then
				local acted, decision = bot.combatAI:Think()
				bot.lastDecision = decision
				bot.lastDecisionActed = acted
			elseif not bot.simulation:IsAttackActive() and bot.simulation:GetAvailableTroops() >= 1000 then
				local target = bot.simulation:GetNeutralFrontierCell()
				if target then bot.simulation:StartOrReinforceAttack(target.X, target.Y) end
			end
			bot.nextThink = self._elapsed
				+ self._random:NextInteger(GameConfig.BotAttackTickMin, GameConfig.BotAttackTickMax)
					* TerritorySimulation.PrototypeConfig.TickIntervalSeconds
		end
		self:_updateBotLabel(bot)
	end
	return allClaims
end

function BotManager:SetCombatManager(combatManager)
	self._combatManager = combatManager
	for _, bot in self._bots do
		bot.combatAI = BotCombatAI.new({
			CombatManager = combatManager,
			Simulation = bot.simulation,
			OwnerId = bot.ownerId,
			Seed = bot.ownerId * 104729 + bot.spawn.Y * self._mapData.Width + bot.spawn.X,
		})
		bot.aiProfile = bot.combatAI:GetProfile()
		self:_updateBotLabel(bot)
	end
end

function BotManager:SetZoom(zoom: number)
	self._zoom = math.max(1, zoom)
	for _, bot in self._bots do self:_updateBotLabel(bot) end
end

function BotManager:GetBots()
	return table.clone(self._bots)
end

function BotManager:GetBotCount(): number return #self._bots end

function BotManager:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	for _, bot in self._bots do bot.label:Destroy() end
	table.clear(self._bots)
end

return table.freeze(BotManager)
