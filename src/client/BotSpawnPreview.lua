local RunService = game:GetService("RunService")

local BotManager = require(script.Parent:WaitForChild("BotManager"))
local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

local BotSpawnPreview = {}
BotSpawnPreview.__index = BotSpawnPreview

local function makeMarker(parent: Instance, descriptor)
	local marker = Instance.new("Frame")
	marker.Name = string.format("BotSpawnPreview%02d", descriptor.ordinal)
	marker.AnchorPoint = Vector2.new(0.5, 0.5)
	marker.Size = UDim2.fromOffset(6, 6)
	marker.BackgroundColor3 = descriptor.color
	marker.BackgroundTransparency = 0.04
	marker.BorderSizePixel = 0
	marker.Active = false
	marker.Interactable = false
	marker.ZIndex = 4
	marker.Parent = parent

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = marker
	local stroke = Instance.new("UIStroke")
	stroke.Color = descriptor.color:Lerp(Color3.new(0, 0, 0), 0.58)
	stroke.Thickness = 1
	stroke.Transparency = 0.08
	stroke.Parent = marker

	local center = Instance.new("Frame")
	center.Name = "Center"
	center.AnchorPoint = Vector2.new(0.5, 0.5)
	center.Position = UDim2.fromScale(0.5, 0.5)
	center.Size = UDim2.fromScale(0.34, 0.34)
	center.BackgroundColor3 = descriptor.color:Lerp(Color3.new(0, 0, 0), 0.48)
	center.BorderSizePixel = 0
	center.Active = false
	center.Interactable = false
	center.ZIndex = 4
	center.Parent = marker
	local centerCorner = Instance.new("UICorner")
	centerCorner.CornerRadius = UDim.new(1, 0)
	centerCorner.Parent = center

	local tooltip = Instance.new("TextLabel")
	tooltip.Name = "BotTooltip"
	tooltip.AnchorPoint = Vector2.new(0.5, 1)
	tooltip.Position = UDim2.new(0.5, 0, 0, -5)
	tooltip.Size = UDim2.fromOffset(180, 38)
	tooltip.BackgroundColor3 = Color3.fromRGB(20, 27, 31)
	tooltip.BackgroundTransparency = 0.14
	tooltip.BorderSizePixel = 0
	tooltip.Font = Enum.Font.GothamBold
	tooltip.Text = descriptor.name .. "\n" .. string.format("%.1fK", GameConfig.StartingTroops / 1000)
	tooltip.TextColor3 = Color3.fromRGB(232, 235, 228)
	tooltip.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
	tooltip.TextStrokeTransparency = 0.55
	tooltip.TextSize = 12
	tooltip.Visible = false
	tooltip.Active = false
	tooltip.Interactable = false
	tooltip.ZIndex = 8
	tooltip.Parent = marker
	local tooltipCorner = Instance.new("UICorner")
	tooltipCorner.CornerRadius = UDim.new(0, 5)
	tooltipCorner.Parent = tooltip
	return marker, tooltip
end

function BotSpawnPreview.new(config)
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer is required")
	assert(config.MapData, "MapData is required")
	local self = setmetatable({}, BotSpawnPreview)
	self._mapContainer = config.MapContainer
	self._mapData = config.MapData
	self._random = Random.new(config.Seed or math.floor(os.clock() * 1000000) % 2147483647)
	self._serverAuthoritative = config.Roster ~= nil
	self._roster = {}
	if config.Roster then
		for _, descriptor in config.Roster do table.insert(self._roster, table.clone(descriptor)) end
	else
		self._roster = BotManager.CreateRoster(
			config.BotCount or GameConfig.BotCount,
			self._random:NextInteger(1, 2147483646),
			config.FirstOwnerId or GameConfig.BotFirstOwnerId
		)
	end
	self._markers = {}
	self._elapsed = 0
	self._zoom = 1
	self._playerSpawn = nil
	self._destroyed = false
	for _, descriptor in self._roster do
		descriptor.spawn = descriptor.spawn or self:_findSpawn(descriptor.ordinal)
		local marker, tooltip = makeMarker(self._mapContainer, descriptor)
		self._markers[descriptor.ordinal] = { marker = marker, tooltip = tooltip }
		self:_positionMarker(descriptor)
	end
	local updateSignal = if RunService:IsClient() then RunService.RenderStepped else RunService.Heartbeat
	self._connection = updateSignal:Connect(function(deltaTime) self:_step(deltaTime) end)
	return self
end

function BotSpawnPreview:_isFarEnough(x, y, excludedOrdinal)
	local minimumSquared = GameConfig.BotSpawnMinDistance * GameConfig.BotSpawnMinDistance
	if self._playerSpawn then
		local dx, dy = x - self._playerSpawn.X, y - self._playerSpawn.Y
		if dx * dx + dy * dy < 12 * 12 then return false end
	end
	for _, descriptor in self._roster do
		if descriptor.ordinal ~= excludedOrdinal and descriptor.spawn then
			local dx, dy = x - descriptor.spawn.X, y - descriptor.spawn.Y
			if dx * dx + dy * dy < minimumSquared then return false end
		end
	end
	return true
end

function BotSpawnPreview:_findSpawn(excludedOrdinal)
	for attempt = 1, 6000 do
		local x = self._random:NextInteger(0, self._mapData.Width - 1)
		local y = self._random:NextInteger(0, self._mapData.Height - 1)
		if self._mapData.IsSpawnable(x, y) and (self:_isFarEnough(x, y, excludedOrdinal) or attempt > 5000) then
			return Vector2.new(x, y)
		end
	end
	return Vector2.zero
end

function BotSpawnPreview:_positionMarker(descriptor)
	local item = self._markers[descriptor.ordinal]
	if item and descriptor.spawn then
		item.tooltip.Visible = false
		item.marker.Position = UDim2.fromScale(
			(descriptor.spawn.X + 0.5) / self._mapData.Width,
			(descriptor.spawn.Y + 0.5) / self._mapData.Height
		)
	end
end

function BotSpawnPreview:_step(deltaTime)
	if self._destroyed then return end
	self._elapsed += deltaTime
	if self._serverAuthoritative then return end
	if self._elapsed < GameConfig.BotPreviewMoveCheckSeconds then return end
	self._elapsed -= GameConfig.BotPreviewMoveCheckSeconds
	if self._random:NextNumber() <= GameConfig.BotPreviewMoveChance and #self._roster > 0 then
		local descriptor = self._roster[self._random:NextInteger(1, #self._roster)]
		descriptor.spawn = self:_findSpawn(descriptor.ordinal)
		self:_positionMarker(descriptor)
	end
end

function BotSpawnPreview:SetPlayerSpawn(cell: Vector2?)
	self._playerSpawn = cell
end

function BotSpawnPreview:SetZoom(zoom: number)
	self._zoom = math.max(1, zoom)
	local diameter = math.max(5, math.floor(6 * self._zoom + 0.5))
	for _, item in self._markers do item.marker.Size = UDim2.fromOffset(diameter, diameter) end
end

function BotSpawnPreview:UpdateHover(screenPosition: Vector2)
	if self._destroyed then return end
	for _, item in self._markers do
		local center = item.marker.AbsolutePosition + item.marker.AbsoluteSize * 0.5
		local radius = math.max(10, item.marker.AbsoluteSize.X * 0.75)
		item.tooltip.Visible = (screenPosition - center).Magnitude <= radius
	end
end

function BotSpawnPreview:FreezeRoster()
	if self._connection then self._connection:Disconnect() self._connection = nil end
	local roster = {}
	for _, descriptor in self._roster do
		table.insert(roster, table.clone(descriptor))
	end
	return roster
end

function BotSpawnPreview:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	if self._connection then self._connection:Disconnect() end
	for _, item in self._markers do item.marker:Destroy() end
	table.clear(self._markers)
end

return table.freeze(BotSpawnPreview)
