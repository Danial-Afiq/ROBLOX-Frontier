local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local BotManager = require(script.Parent:WaitForChild("BotManager"))
local BotSpawnPreview = require(script.Parent:WaitForChild("BotSpawnPreview"))
local GameConfig = require(script.Parent:WaitForChild("GameConfig"))
local TerritorySimulation = require(script.Parent:WaitForChild("TerritorySimulation"))
local TerritoryWorld = require(script.Parent:WaitForChild("TerritoryWorld"))
local WorldTerritoryRenderer = require(script.Parent:WaitForChild("WorldTerritoryRenderer"))

local localPlayer = Players.LocalPlayer
local playerGui = localPlayer:WaitForChild("PlayerGui")
local gameScreen = playerGui:WaitForChild("GameScreen")
local background = gameScreen:WaitForChild("Background")

gameScreen.ScreenInsets = Enum.ScreenInsets.None
gameScreen.SafeAreaCompatibility = Enum.SafeAreaCompatibility.FullscreenExtension
gameScreen.ClipToDeviceSafeArea = false
background.AnchorPoint = Vector2.zero
background.Position = UDim2.fromScale(0, 0)
background.Size = UDim2.fromScale(1, 1)
background.BackgroundColor3 = Color3.fromRGB(8, 13, 20)
background.BackgroundTransparency = 0
background.ClipsDescendants = true

local mapContainer = background:WaitForChild("MapContainer")
local mapImage = mapContainer:WaitForChild("MapImage")
local inputArea = mapContainer:WaitForChild("InputArea")
local spawnMarker = mapContainer:WaitForChild("SpawnMarker")
local instructionLabel = background:WaitForChild("InstructionLabel")
local statusLabel = background:WaitForChild("StatusLabel")
local confirmButton = background:WaitForChild("ConfirmSpawnButton")
local cancelButton = background:WaitForChild("CancelAttackButton")

statusLabel.Size = UDim2.fromOffset(360, 66)
statusLabel.TextWrapped = false

mapImage.Image = "rbxassetid://88653235462517"
mapImage.ScaleType = Enum.ScaleType.Stretch
mapImage.ResampleMode = Enum.ResamplerMode.Pixelated
mapImage.ImageRectOffset = Vector2.zero
mapImage.ImageRectSize = Vector2.zero
mapImage.ZIndex = 1
inputArea.ZIndex = 3
spawnMarker.ZIndex = 4

local mapData = require(ReplicatedStorage:WaitForChild("MapData"):WaitForChild("World"))
local mapAspectRatio = mapData.Width / mapData.Height

local MIN_ZOOM = 1
local MAX_ZOOM = 6
local ZOOM_FACTOR = 1.16
local DRAG_THRESHOLD = 7
local BASE_MARKER_DIAMETER = 7
local MAP_WHEEL_ACTION = "OpenFrontMapWheel"
local EXPANSION_TICK_INTERVAL = TerritorySimulation.PrototypeConfig.TickIntervalSeconds

local selectedCell: Vector2? = nil
local isConfirmed = false
local baseMapSize = Vector2.zero
local zoom = MIN_ZOOM
local pan = Vector2.zero
local activePointer: InputObject? = nil
local pointerStart = Vector2.zero
local pointerLast = Vector2.zero
local pointerMoved = false
local territorySimulation = nil
local territoryRenderer = nil
local territoryWorld = nil
local botManager = nil
local botSpawnPreview = nil
local attackFraction = 1 / TerritorySimulation.PrototypeConfig.NeutralAttackDivisor
local placeholderGold = 2070000

local ENABLED_BUTTON_COLOR = Color3.fromRGB(42, 135, 196)
local DISABLED_BUTTON_COLOR = Color3.fromRGB(58, 66, 74)
local VALID_STATUS_COLOR = Color3.fromRGB(174, 230, 255)
local INVALID_STATUS_COLOR = Color3.fromRGB(255, 164, 164)
local playerColor = Color3.fromHSV(Random.new():NextNumber(), 0.72, 0.96)

local function addCorner(parent: Instance, radius: number)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = parent
end

local function makeLabel(name: string, parent: Instance): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.BorderSizePixel = 0
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = Color3.fromRGB(225, 235, 244)
	label.TextSize = 14
	label.ZIndex = 22
	label.Active = false
	label.Parent = parent
	return label
end

local function formatCompact(value: number): string
	local absolute = math.abs(value)
	if absolute >= 1000000 then return string.format("%.2fM", value / 1000000) end
	if absolute >= 100000 then return string.format("%.0fK", value / 1000) end
	if absolute >= 10000 then return string.format("%.1fK", value / 1000) end
	return tostring(math.floor(value + 0.5))
end

local territoryLabel = Instance.new("Frame")
territoryLabel.Name = "TerritoryPlayerLabel"
territoryLabel.AnchorPoint = Vector2.new(0.5, 0.5)
territoryLabel.Size = UDim2.fromOffset(240, 58)
territoryLabel.BackgroundTransparency = 1
territoryLabel.BorderSizePixel = 0
territoryLabel.ZIndex = 6
territoryLabel.Active = false
territoryLabel.Visible = false
territoryLabel.Parent = mapContainer

local territoryLabelScale = Instance.new("UIScale")
territoryLabelScale.Parent = territoryLabel
local territoryOwnedScale = 0.65

local function updateTerritoryLabelScale()
	local zoomScale = math.clamp(0.90 + math.log(math.max(1, zoom)) * 0.12, 0.90, 1.25)
	territoryLabelScale.Scale = territoryOwnedScale * zoomScale
end

local territoryNameLabel = makeLabel("PlayerName", territoryLabel)
territoryNameLabel.Size = UDim2.new(1, 0, 0, 34)
territoryNameLabel.Text = localPlayer.DisplayName
territoryNameLabel.TextColor3 = Color3.fromRGB(15, 22, 28)
territoryNameLabel.TextSize = 24
territoryNameLabel.TextStrokeColor3 = Color3.fromRGB(240, 248, 250)
territoryNameLabel.TextStrokeTransparency = 0.25
territoryNameLabel.TextWrapped = false
territoryNameLabel.ZIndex = 7

local territoryTroopLabel = makeLabel("TroopCount", territoryLabel)
territoryTroopLabel.Position = UDim2.fromOffset(0, 31)
territoryTroopLabel.Size = UDim2.new(1, 0, 0, 23)
territoryTroopLabel.Text = "25K"
territoryTroopLabel.TextColor3 = Color3.fromRGB(15, 22, 28)
territoryTroopLabel.TextSize = 17
territoryTroopLabel.TextStrokeColor3 = Color3.fromRGB(240, 248, 250)
territoryTroopLabel.TextStrokeTransparency = 0.25
territoryTroopLabel.ZIndex = 7

local gameHud = Instance.new("Frame")
gameHud.Name = "StrategyHUD"
gameHud.AnchorPoint = Vector2.new(0.5, 1)
gameHud.Size = UDim2.fromOffset(600, 102)
gameHud.BackgroundColor3 = Color3.fromRGB(16, 33, 49)
gameHud.BackgroundTransparency = 0.04
gameHud.BorderSizePixel = 0
gameHud.ZIndex = 20
gameHud.Active = true
gameHud.Visible = false
gameHud.Parent = background
addCorner(gameHud, 9)

local hudStroke = Instance.new("UIStroke")
hudStroke.Color = Color3.fromRGB(65, 95, 116)
hudStroke.Transparency = 0.18
hudStroke.Thickness = 1
hudStroke.Parent = gameHud

local regenLabel = makeLabel("ReplenishRate", gameHud)
regenLabel.Position = UDim2.new(0.015, 0, 0, 10)
regenLabel.Size = UDim2.new(0.17, 0, 0, 31)
regenLabel.Text = "+0/s"
regenLabel.TextColor3 = Color3.fromRGB(240, 166, 69)
regenLabel.TextXAlignment = Enum.TextXAlignment.Center

local troopBar = Instance.new("Frame")
troopBar.Name = "TroopBar"
troopBar.Position = UDim2.new(0.19, 0, 0, 10)
troopBar.Size = UDim2.new(0.42, 0, 0, 31)
troopBar.BackgroundColor3 = Color3.fromRGB(10, 24, 37)
troopBar.BorderSizePixel = 0
troopBar.ZIndex = 21
troopBar.Parent = gameHud
addCorner(troopBar, 5)

local troopBarFill = Instance.new("Frame")
troopBarFill.Name = "Fill"
troopBarFill.Size = UDim2.fromScale(0, 1)
troopBarFill.BackgroundColor3 = Color3.fromRGB(40, 157, 224)
troopBarFill.BorderSizePixel = 0
troopBarFill.ZIndex = 21
troopBarFill.Parent = troopBar
addCorner(troopBarFill, 5)

local troopGradient = Instance.new("UIGradient")
troopGradient.Color = ColorSequence.new(Color3.fromRGB(28, 131, 211), Color3.fromRGB(65, 183, 235))
troopGradient.Parent = troopBarFill

local troopValueLabel = makeLabel("TroopValue", troopBar)
troopValueLabel.Size = UDim2.fromScale(1, 1)
troopValueLabel.Text = "25K / 100K"
troopValueLabel.TextSize = 17
troopValueLabel.TextStrokeColor3 = Color3.fromRGB(8, 18, 28)
troopValueLabel.TextStrokeTransparency = 0.35
troopValueLabel.ZIndex = 23

local fightingLabel = makeLabel("FightingTroops", gameHud)
fightingLabel.Position = UDim2.new(0.62, 0, 0, 10)
fightingLabel.Size = UDim2.new(0.19, 0, 0, 31)
fightingLabel.Text = "Fighting: 0"
fightingLabel.TextColor3 = Color3.fromRGB(190, 220, 239)

local goldLabel = makeLabel("Gold", gameHud)
goldLabel.Position = UDim2.new(0.81, 0, 0, 10)
goldLabel.Size = UDim2.new(0.175, 0, 0, 31)
goldLabel.Text = formatCompact(placeholderGold)
goldLabel.TextColor3 = Color3.fromRGB(239, 207, 75)

local sendLabel = makeLabel("SendAmount", gameHud)
sendLabel.Position = UDim2.new(0.02, 0, 0, 53)
sendLabel.Size = UDim2.new(0.23, 0, 0, 32)
sendLabel.Text = "20% (5K)"
sendLabel.TextColor3 = Color3.fromRGB(224, 231, 238)
sendLabel.TextXAlignment = Enum.TextXAlignment.Left

local sliderTrack = Instance.new("TextButton")
sliderTrack.Name = "AttackSlider"
sliderTrack.Position = UDim2.new(0.26, 0, 0, 63)
sliderTrack.Size = UDim2.new(0.71, 0, 0, 12)
sliderTrack.BackgroundColor3 = Color3.fromRGB(91, 109, 121)
sliderTrack.BorderSizePixel = 0
sliderTrack.Text = ""
sliderTrack.AutoButtonColor = false
sliderTrack.Active = true
sliderTrack.Interactable = true
sliderTrack.ZIndex = 22
sliderTrack.Parent = gameHud
addCorner(sliderTrack, 6)

local sliderFill = Instance.new("Frame")
sliderFill.Name = "Fill"
sliderFill.Size = UDim2.fromScale(0, 1)
sliderFill.BackgroundColor3 = Color3.fromRGB(99, 178, 231)
sliderFill.BorderSizePixel = 0
sliderFill.ZIndex = 23
sliderFill.Active = false
sliderFill.Parent = sliderTrack
addCorner(sliderFill, 6)

local sliderKnob = Instance.new("Frame")
sliderKnob.Name = "Knob"
sliderKnob.AnchorPoint = Vector2.new(0.5, 0.5)
sliderKnob.Position = UDim2.fromScale(0, 0.5)
sliderKnob.Size = UDim2.fromOffset(22, 22)
sliderKnob.BackgroundColor3 = Color3.fromRGB(112, 198, 244)
sliderKnob.BorderSizePixel = 0
sliderKnob.ZIndex = 24
sliderKnob.Active = false
sliderKnob.Parent = sliderTrack
addCorner(sliderKnob, 11)

local sliderDragging = false

local function updateAttackSlider()
	local minimum = TerritorySimulation.PrototypeConfig.MinimumAttackFraction
	local maximum = TerritorySimulation.PrototypeConfig.MaximumAttackFraction
	local normalized = (attackFraction - minimum) / (maximum - minimum)
	sliderFill.Size = UDim2.fromScale(normalized, 1)
	sliderKnob.Position = UDim2.fromScale(normalized, 0.5)
	local available = if territorySimulation then territorySimulation:GetAvailableTroops() else TerritorySimulation.PrototypeConfig.StartingTroops
	sendLabel.Text = string.format("%d%% (%s)", math.floor(attackFraction * 100 + 0.5), formatCompact(math.floor(available * attackFraction)))
	gameScreen:SetAttribute("AttackPercent", attackFraction * 100)
end

local function setAttackFraction(value: number)
	attackFraction = math.clamp(
		value,
		TerritorySimulation.PrototypeConfig.MinimumAttackFraction,
		TerritorySimulation.PrototypeConfig.MaximumAttackFraction
	)
	if territorySimulation then territorySimulation:SetAttackFraction(attackFraction) end
	updateAttackSlider()
end

local function setAttackFractionFromScreenX(screenX: number)
	local width = sliderTrack.AbsoluteSize.X
	if width <= 0 then return end
	local normalized = math.clamp((screenX - sliderTrack.AbsolutePosition.X) / width, 0, 1)
	local minimum = TerritorySimulation.PrototypeConfig.MinimumAttackFraction
	local maximum = TerritorySimulation.PrototypeConfig.MaximumAttackFraction
	setAttackFraction(minimum + normalized * (maximum - minimum))
end

local function updateStrategyHud()
	if territorySimulation == nil then
		updateAttackSlider()
		return
	end
	local available = territorySimulation:GetAvailableTroops()
	local maximum = territorySimulation:GetMaxTroops()
	local active = territorySimulation:GetActiveAttackTroops()
	local replenish = territorySimulation:GetTroopReplenishPerSecond()
	local ratio = if maximum > 0 then math.clamp(available / maximum, 0, 1) else 0
	troopBarFill.Size = UDim2.fromScale(ratio, 1)
	troopValueLabel.Text = string.format("%s / %s", formatCompact(available), formatCompact(maximum))
	regenLabel.Text = string.format("+%s/s", formatCompact(replenish))
	fightingLabel.Text = string.format("Fighting: %s", formatCompact(active))
	territoryTroopLabel.Text = formatCompact(available)
	updateAttackSlider()
end

sliderTrack.InputBegan:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
		sliderDragging = true
		setAttackFractionFromScreenX(input.Position.X)
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if sliderDragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
		setAttackFractionFromScreenX(input.Position.X)
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if sliderDragging and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
		sliderDragging = false
	end
end)

local markerStroke = spawnMarker:FindFirstChildOfClass("UIStroke")
if markerStroke then
	markerStroke.Color = Color3.new(1, 1, 1)
	markerStroke.Transparency = 0.18
	markerStroke.Thickness = 1
end
spawnMarker.BackgroundColor3 = playerColor

local glow = Instance.new("Frame")
glow.Name = "PlayerGlow"
glow.AnchorPoint = Vector2.new(0.5, 0.5)
glow.Position = UDim2.fromScale(0.5, 0.5)
glow.Size = UDim2.fromScale(3, 3)
glow.BackgroundColor3 = playerColor
glow.BackgroundTransparency = 0.62
glow.BorderSizePixel = 0
glow.ZIndex = 2
glow.Active = false
glow.Parent = spawnMarker

local glowCorner = Instance.new("UICorner")
glowCorner.CornerRadius = UDim.new(1, 0)
glowCorner.Parent = glow

local hoverLabel = Instance.new("TextLabel")
hoverLabel.Name = "PlayerInfo"
hoverLabel.AnchorPoint = Vector2.new(0.5, 1)
hoverLabel.Position = UDim2.new(0.5, 0, 0, -7)
hoverLabel.Size = UDim2.fromOffset(190, 44)
hoverLabel.BackgroundTransparency = 1
hoverLabel.BorderSizePixel = 0
hoverLabel.Font = Enum.Font.GothamBold
hoverLabel.RichText = true
hoverLabel.Text = string.format("<b>%s</b>\n<font size=\"12\">10K</font>", localPlayer.DisplayName)
hoverLabel.TextColor3 = Color3.new(1, 1, 1)
hoverLabel.TextSize = 16
hoverLabel.TextStrokeColor3 = Color3.new(0, 0, 0)
hoverLabel.TextStrokeTransparency = 0.25
hoverLabel.TextXAlignment = Enum.TextXAlignment.Center
hoverLabel.TextYAlignment = Enum.TextYAlignment.Center
hoverLabel.ZIndex = 10
hoverLabel.Active = false
hoverLabel.Visible = false
hoverLabel.Parent = spawnMarker

TweenService:Create(
	glow,
	TweenInfo.new(1.05, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
	{
		BackgroundTransparency = 0.9,
		Size = UDim2.fromScale(4.1, 4.1),
	}
):Play()

local function updateMarkerScale()
	local diameter = math.max(1, math.floor(BASE_MARKER_DIAMETER * zoom + 0.5))
	spawnMarker.Size = UDim2.fromOffset(diameter, diameter)
end

local function updateMarkerHover(screenPosition: Vector2)
	if botSpawnPreview then botSpawnPreview:UpdateHover(screenPosition) end
	if not spawnMarker.Visible then
		hoverLabel.Visible = false
		return
	end

	local center = spawnMarker.AbsolutePosition + spawnMarker.AbsoluteSize * 0.5
	local hitRadius = math.max(11, spawnMarker.AbsoluteSize.X * 0.65)
	hoverLabel.Visible = (screenPosition - center).Magnitude <= hitRadius
end

local function getMousePositionInGuiSpace(): Vector2
	local topLeftInset = GuiService:GetGuiInset()
	return UserInputService:GetMouseLocation() - topLeftInset
end

local function setConfirmEnabled(enabled: boolean)
	confirmButton.Active = enabled
	confirmButton.Interactable = enabled
	confirmButton.AutoButtonColor = enabled
	confirmButton.BackgroundColor3 = if enabled then ENABLED_BUTTON_COLOR else DISABLED_BUTTON_COLOR
end

local function currentMapSize(): Vector2
	return baseMapSize * zoom
end

local function clampPan(candidate: Vector2): Vector2
	local viewportSize = background.AbsoluteSize
	local mapSize = currentMapSize()
	local maximum = Vector2.new(
		math.max(0, (mapSize.X - viewportSize.X) * 0.5),
		math.max(0, (mapSize.Y - viewportSize.Y) * 0.5)
	)
	return Vector2.new(
		math.clamp(candidate.X, -maximum.X, maximum.X),
		math.clamp(candidate.Y, -maximum.Y, maximum.Y)
	)
end

local function applyMapTransform()
	if baseMapSize.X <= 0 or baseMapSize.Y <= 0 then
		return
	end

	local mapSize = currentMapSize()
	pan = clampPan(pan)
	mapContainer.Size = UDim2.fromOffset(mapSize.X, mapSize.Y)
	mapContainer.Position = UDim2.new(0.5, pan.X, 0.5, pan.Y)
	updateMarkerScale()
	updateTerritoryLabelScale()
	if botManager then botManager:SetZoom(zoom) end
	if botSpawnPreview then botSpawnPreview:SetZoom(zoom) end
end

local function updateOverlayLayout()
	local topLeftInset, bottomRightInset = GuiService:GetGuiInset()
	local topPadding = math.max(12, topLeftInset.Y + 12)
	local bottomPadding = math.max(16, bottomRightInset.Y + 16)

	instructionLabel.Position = UDim2.new(0.5, 0, 0, topPadding)
	statusLabel.Position = UDim2.new(0.5, 0, 0, topPadding + 44)
	confirmButton.Position = UDim2.new(0.5, 0, 1, -bottomPadding)
	gameHud.Position = UDim2.new(0.5, 0, 1, -bottomPadding)
	gameHud.Size = UDim2.fromOffset(math.max(330, math.min(600, background.AbsoluteSize.X - 24)), 102)
	cancelButton.Position = UDim2.new(0.5, 0, 1, -(bottomPadding + 114))
end

local function updateMapLayout()
	local viewportSize = background.AbsoluteSize
	if viewportSize.X <= 0 or viewportSize.Y <= 0 then
		return
	end

	local viewportAspectRatio = viewportSize.X / viewportSize.Y
	if viewportAspectRatio > mapAspectRatio then
		baseMapSize = Vector2.new(viewportSize.Y * mapAspectRatio, viewportSize.Y)
	else
		baseMapSize = Vector2.new(viewportSize.X, viewportSize.X / mapAspectRatio)
	end

	applyMapTransform()
	updateOverlayLayout()
end

local function pointInsideInputArea(point: Vector2): boolean
	local origin = inputArea.AbsolutePosition
	local size = inputArea.AbsoluteSize
	return size.X > 0
		and size.Y > 0
		and point.X >= origin.X
		and point.X <= origin.X + size.X
		and point.Y >= origin.Y
		and point.Y <= origin.Y + size.Y
end

local function screenPositionToCell(screenPosition: Vector2): Vector2?
	if not pointInsideInputArea(screenPosition) then return nil end
	local origin = inputArea.AbsolutePosition
	local size = inputArea.AbsoluteSize
	local normalizedX = math.clamp((screenPosition.X - origin.X) / size.X, 0, 1)
	local normalizedY = math.clamp((screenPosition.Y - origin.Y) / size.Y, 0, 1)
	local cellX = math.clamp(math.floor(normalizedX * mapData.Width), 0, mapData.Width - 1)
	local cellY = math.clamp(math.floor(normalizedY * mapData.Height), 0, mapData.Height - 1)
	return Vector2.new(cellX, cellY)
end

local function selectAt(screenPosition: Vector2)
	if isConfirmed then return end
	local cell = screenPositionToCell(screenPosition)
	if cell == nil then return end
	local cellX, cellY = cell.X, cell.Y

	if not mapData.IsSpawnable(cellX, cellY) then
		statusLabel.Text = "Choose a land area"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		return
	end

	selectedCell = Vector2.new(cellX, cellY)
	if botSpawnPreview then botSpawnPreview:SetPlayerSpawn(selectedCell) end
	spawnMarker.Position = UDim2.fromScale(
		(cellX + 0.5) / mapData.Width,
		(cellY + 0.5) / mapData.Height
	)
	spawnMarker.Visible = true
	updateMarkerHover(screenPosition)
	statusLabel.Text = string.format("Selected tile: %d, %d", cellX, cellY)
	statusLabel.TextColor3 = VALID_STATUS_COLOR
	setConfirmEnabled(true)
end

local function updateTerritoryStatus()
	if territorySimulation == nil then return end
	local owned = territorySimulation:GetOwnedCount()
	local available = territorySimulation:GetAvailableTroops()
	local maximum = territorySimulation:GetMaxTroops()
	local committed = territorySimulation:GetActiveAttackTroops()
	territoryOwnedScale = math.clamp(
		0.50 + math.pow(math.max(owned, 1) / 1000, 0.28) * 0.35,
		0.65,
		1.60
	)
	updateTerritoryLabelScale()
	gameScreen:SetAttribute("OwnedCellCount", owned)
	gameScreen:SetAttribute("AvailableTroops", available)
	gameScreen:SetAttribute("MaxTroops", maximum)
	gameScreen:SetAttribute("ActiveAttackTroops", committed)
	gameScreen:SetAttribute("LiveFrontierCount", territorySimulation:GetLiveFrontierCount())
	gameScreen:SetAttribute("TroopReplenishPerSecond", territorySimulation:GetTroopReplenishPerSecond())
	statusLabel.Text = string.format(
		"Owned: %d\nTroops: %d / %d\nCommitted: %d",
		owned,
		math.floor(available + 0.5),
		math.floor(maximum + 0.5),
		math.floor(committed + 0.5)
	)
	statusLabel.TextColor3 = VALID_STATUS_COLOR
	updateStrategyHud()
end

local function getTerritoryOwnerId(x: number, y: number): number
	return if territoryWorld then territoryWorld:GetOwnerId(x, y) or 0 else 0
end

local function enterIdleState()
	gameScreen:SetAttribute("GamePhase", "Idle")
	instructionLabel.Text = "Click free land to expand"
	cancelButton.Visible = false
	updateTerritoryStatus()
end

local function attackAt(screenPosition: Vector2)
	if not isConfirmed or territorySimulation == nil then return end
	local cell = screenPositionToCell(screenPosition)
	if cell == nil then return end
	local started, reason = territorySimulation:StartOrReinforceAttack(cell.X, cell.Y)
	if not started then
		if reason ~= "Invalid neutral target" then
			statusLabel.Text = reason or "Cannot expand there"
			statusLabel.TextColor3 = INVALID_STATUS_COLOR
		end
		return
	end
	gameScreen:SetAttribute("GamePhase", "Expanding")
	instructionLabel.Text = "Expanding into neutral land"
	cancelButton.Visible = true
	updateTerritoryStatus()
end

local function zoomAt(screenPosition: Vector2, wheelDelta: number)
	if wheelDelta == 0 or not pointInsideInputArea(screenPosition) then
		return
	end

	local oldZoom = zoom
	local newZoom = if wheelDelta > 0
		then math.min(MAX_ZOOM, oldZoom * ZOOM_FACTOR)
		else math.max(MIN_ZOOM, oldZoom / ZOOM_FACTOR)
	if newZoom == oldZoom then
		return
	end

	local viewportOrigin = background.AbsolutePosition
	local cursor = screenPosition - viewportOrigin
	local viewportCenter = background.AbsoluteSize * 0.5
	local oldMapCenter = viewportCenter + pan
	local ratio = newZoom / oldZoom
	local newMapCenter = cursor - (cursor - oldMapCenter) * ratio

	zoom = newZoom
	pan = newMapCenter - viewportCenter
	applyMapTransform()
	updateMarkerHover(screenPosition)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	UserInputService.MouseIconEnabled = true
end

local function beginPointer(input: InputObject)
	if activePointer ~= nil then
		return
	end

	if input.UserInputType ~= Enum.UserInputType.MouseButton1
		and input.UserInputType ~= Enum.UserInputType.Touch
	then
		return
	end

	local point = Vector2.new(input.Position.X, input.Position.Y)
	if not pointInsideInputArea(point) then
		return
	end

	activePointer = input
	pointerStart = point
	pointerLast = point
	pointerMoved = false
end

local function movePointer(input: InputObject)
	if activePointer == nil then
		return
	end

	local isMatchingTouch = activePointer.UserInputType == Enum.UserInputType.Touch and input == activePointer
	local isMouseMovement = activePointer.UserInputType == Enum.UserInputType.MouseButton1
		and input.UserInputType == Enum.UserInputType.MouseMovement
	if not isMatchingTouch and not isMouseMovement then
		return
	end

	local point = Vector2.new(input.Position.X, input.Position.Y)
	if not pointerMoved and (point - pointerStart).Magnitude >= DRAG_THRESHOLD then
		pointerMoved = true
	end

	if pointerMoved then
		pan = pan + (point - pointerLast)
		applyMapTransform()
	end
	pointerLast = point
end

local function endPointer(input: InputObject)
	if activePointer == nil then
		return
	end

	local isMatchingTouch = input == activePointer
	local isMouseRelease = activePointer.UserInputType == Enum.UserInputType.MouseButton1
		and input.UserInputType == Enum.UserInputType.MouseButton1
	if not isMatchingTouch and not isMouseRelease then
		return
	end

	local releasePoint = Vector2.new(input.Position.X, input.Position.Y)
	local wasDrag = pointerMoved or (releasePoint - pointerStart).Magnitude >= DRAG_THRESHOLD
	if not wasDrag then
		if isConfirmed then
			attackAt(releasePoint)
		else
			selectAt(releasePoint)
		end
	end

	activePointer = nil
	pointerMoved = false
end

inputArea.InputBegan:Connect(beginPointer)
UserInputService.InputChanged:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.MouseWheel then
		zoomAt(getMousePositionInGuiSpace(), input.Position.Z)
		return
	end

	movePointer(input)
	if input.UserInputType == Enum.UserInputType.MouseMovement then
		updateMarkerHover(Vector2.new(input.Position.X, input.Position.Y))
	end
end)
UserInputService.InputEnded:Connect(endPointer)

ContextActionService:BindActionAtPriority(
	MAP_WHEEL_ACTION,
	function()
		return Enum.ContextActionResult.Sink
	end,
	false,
	Enum.ContextActionPriority.High.Value + 100,
	Enum.UserInputType.MouseWheel
)

confirmButton.Activated:Connect(function()
	if isConfirmed or selectedCell == nil then
		return
	end

	local spawnX = selectedCell.X
	local spawnY = selectedCell.Y
	if not mapData.IsSpawnable(spawnX, spawnY) then
		statusLabel.Text = "Selected spawn is no longer valid"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		return
	end

	local prepared, prepareError = pcall(mapData.PrepareRuntimeData)
	if not prepared then
		gameScreen:SetAttribute("GamePhase", "Error")
		statusLabel.Text = "Territory data unavailable"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		warn("Failed to prepare runtime terrain data:", prepareError)
		return
	end

	local rendererCallOk, rendererResult, rendererError = pcall(function()
		return WorldTerritoryRenderer.new({
			MapContainer = mapContainer,
			Width = mapData.Width,
			Height = mapData.Height,
		})
	end)
	if not rendererCallOk or rendererResult == nil then
		gameScreen:SetAttribute("GamePhase", "Error")
		gameScreen:SetAttribute("TerritoryTileCount", 0)
		statusLabel.Text = "Territory overlay unavailable"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		warn("Failed to create territory overlay:", if rendererCallOk then rendererError else rendererResult)
		return
	end

	local world = TerritoryWorld.new(mapData.Width, mapData.Height)
	rendererResult:RegisterOwner(1, playerColor, 165, playerColor:Lerp(Color3.new(0, 0, 0), 0.58), 225)
	local simulationOk, simulationResult = pcall(function()
		return TerritorySimulation.new({
			Width = mapData.Width,
			Height = mapData.Height,
			SpawnX = spawnX,
			SpawnY = spawnY,
			GetTerrainType = mapData.GetTerrainType,
			GetLandComponentId = mapData.GetLandComponentId,
			CanClaimCell = function(x, y) return world:IsNeutral(x, y) end,
			ClaimCell = function(x, y) return world:TryClaim(1, x, y) end,
			Seed = localPlayer.UserId + spawnY * mapData.Width + spawnX,
		})
	end)
	if not simulationOk then
		rendererResult:Destroy()
		gameScreen:SetAttribute("GamePhase", "Error")
		gameScreen:SetAttribute("TerritoryTileCount", 0)
		statusLabel.Text = "Territory simulation unavailable"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		warn("Failed to create territory simulation:", simulationResult)
		return
	end

	territoryRenderer = rendererResult
	territorySimulation = simulationResult
	territoryWorld = world
	territorySimulation:SetAttackFraction(attackFraction)
	isConfirmed = true
	gameScreen:SetAttribute("SelectedCellX", spawnX)
	gameScreen:SetAttribute("SelectedCellY", spawnY)
	gameScreen:SetAttribute("SpawnConfirmed", true)
	gameScreen:SetAttribute("TerritoryTileCount", territoryRenderer:GetTileCount())
	spawnMarker.Visible = false
	confirmButton.Visible = false
	statusLabel.Visible = false
	territoryLabel.Position = UDim2.fromScale(
		(spawnX + 0.5) / mapData.Width,
		(spawnY + 0.5) / mapData.Height
	)
	territoryLabel.Visible = true
	gameHud.Visible = true
	local initialClaims = territorySimulation:ClaimSpawn()
	territoryRenderer:QueueClaims(initialClaims, getTerritoryOwnerId)
	local botRoster = if botSpawnPreview then botSpawnPreview:FreezeRoster() else nil
	local botOk, botResult = pcall(function()
		return BotManager.new({
			World = territoryWorld,
			Renderer = territoryRenderer,
			MapData = mapData,
			MapContainer = mapContainer,
			PlayerSpawn = Vector2.new(spawnX, spawnY),
			BotCount = GameConfig.BotCount,
			FirstOwnerId = GameConfig.BotFirstOwnerId,
			Roster = botRoster,
			Seed = math.floor(os.clock() * 1000000) + localPlayer.UserId,
		})
	end)
	if not botOk then
		warn("Failed to create bots:", botResult)
	else
		botManager = botResult
		botManager:SetZoom(zoom)
	end
	if botSpawnPreview then botSpawnPreview:Destroy() botSpawnPreview = nil end
	gameScreen:SetAttribute("BotCount", if botManager then botManager:GetBotCount() else 0)
	setConfirmEnabled(false)
	enterIdleState()
	print(string.format("Starting territory created at terrain cell (%d, %d) with %d cells", spawnX, spawnY, #initialClaims))

	task.spawn(function()
		while territorySimulation do
			task.wait(EXPANSION_TICK_INTERVAL)
			local wasActive = territorySimulation:IsAttackActive()
			local claimed = territorySimulation:Step()
			territoryRenderer:QueueClaims(claimed, getTerritoryOwnerId)
			if botManager then botManager:Step(EXPANSION_TICK_INTERVAL) end
			updateTerritoryStatus()
			if wasActive and not territorySimulation:IsAttackActive() then
				enterIdleState()
			end
		end
	end)
end)

cancelButton.Activated:Connect(function()
	if territorySimulation and territorySimulation:CancelAttack() then
		enterIdleState()
	end
end)

background:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateMapLayout)

localPlayer.CameraMode = Enum.CameraMode.Classic
UserInputService.MouseBehavior = Enum.MouseBehavior.Default
UserInputService.MouseIconEnabled = true
gameScreen:SetAttribute("SpawnConfirmed", false)
gameScreen:SetAttribute("GamePhase", "Selection")
gameScreen:SetAttribute("OwnedCellCount", 0)
gameScreen:SetAttribute("AvailableTroops", TerritorySimulation.PrototypeConfig.StartingTroops)
gameScreen:SetAttribute("MaxTroops", 100000)
gameScreen:SetAttribute("ActiveAttackTroops", 0)
gameScreen:SetAttribute("LiveFrontierCount", 0)
gameScreen:SetAttribute("TroopReplenishPerSecond", 0)
botSpawnPreview = BotSpawnPreview.new({
	MapContainer = mapContainer,
	MapData = mapData,
	BotCount = GameConfig.BotCount,
	FirstOwnerId = GameConfig.BotFirstOwnerId,
	Seed = math.floor(os.clock() * 1000000) + localPlayer.UserId,
})
botSpawnPreview:SetZoom(zoom)
gameScreen:SetAttribute("BotCount", GameConfig.BotCount)
gameScreen:SetAttribute("TerritoryTileCount", 0)
gameScreen:SetAttribute("AttackPercent", attackFraction * 100)
gameScreen:SetAttribute("Gold", placeholderGold)
spawnMarker.Visible = false
territoryLabel.Visible = false
gameHud.Visible = false
updateMarkerScale()
updateAttackSlider()
statusLabel.Text = ""
statusLabel.Visible = true
confirmButton.Text = "Confirm Spawn"
confirmButton.Visible = true
cancelButton.Visible = false
setConfirmEnabled(false)
task.defer(updateMapLayout)
