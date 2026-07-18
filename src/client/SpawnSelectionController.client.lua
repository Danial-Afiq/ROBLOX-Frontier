local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local BotSpawnPreview = require(script.Parent:WaitForChild("BotSpawnPreview"))
local GameConfig = require(script.Parent:WaitForChild("GameConfig"))
local OwnerVisualController = require(script.Parent:WaitForChild("OwnerVisualController"))
local TerritoryWorld = require(script.Parent:WaitForChild("TerritoryWorld"))
local TerritoryPresentation = require(script.Parent:WaitForChild("TerritoryPresentation"))
local WorldTerritoryRenderer = require(script.Parent:WaitForChild("WorldTerritoryRenderer"))

local shared = ReplicatedStorage:WaitForChild("OpenFrontShared")
local NetworkProtocol = require(shared:WaitForChild("NetworkProtocol"))
local remotes = ReplicatedStorage:WaitForChild(NetworkProtocol.RemotesFolderName)
local bootstrapFunction = remotes:WaitForChild(NetworkProtocol.BootstrapFunctionName)
local commandEvent = remotes:WaitForChild(NetworkProtocol.CommandEventName)
local stateEvent = remotes:WaitForChild(NetworkProtocol.StateEventName)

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
local MINIMUM_ATTACK_FRACTION = 0.05
local MAXIMUM_ATTACK_FRACTION = 1.00
local DEFAULT_ATTACK_FRACTION = 0.20

local selectedCell: Vector2? = nil
local isConfirmed = false
local baseMapSize = Vector2.zero
local zoom = MIN_ZOOM
local pan = Vector2.zero
local activePointer: InputObject? = nil
local pointerStart = Vector2.zero
local pointerLast = Vector2.zero
local pointerMoved = false
local territoryRenderer = nil
local territoryWorld = nil
local displayWorld = nil
local territoryPresentation = nil
local ownerVisuals = nil
local getTerritoryOwnerId = nil
local botSpawnPreview = nil
local attackFraction = DEFAULT_ATTACK_FRACTION
local placeholderGold = 2070000
local gameSpeed = 1
local gamePaused = false
local localOwnerId = nil
local latestSequence = nil
local ownerMetadata = {}
local ownerStatuses = {}
local localStatus = {
	ownerId = 0,
	availableTroops = GameConfig.StartingTroops,
	maxTroops = 100000,
	ownedCells = 0,
	neutralCommittedTroops = 0,
	combatCommittedTroops = 0,
	replenishPerSecond = 0,
	liveFrontierCount = 0,
}
local latestCombatVisuals = { activePairs = {}, engagements = {} }
local bootstrapState = nil
local snapshotAssembly = nil
local pendingConfirm = false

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

local function makeTimeButton(name: string, text: string, width: number, parent: Instance): TextButton
	local button = Instance.new("TextButton")
	button.Name = name
	button.Size = UDim2.fromOffset(width, 34)
	button.BackgroundColor3 = Color3.fromRGB(25, 43, 58)
	button.BorderSizePixel = 0
	button.AutoButtonColor = false
	button.Active = true
	button.Interactable = true
	button.Font = Enum.Font.GothamBold
	button.Text = text
	button.TextColor3 = Color3.fromRGB(216, 230, 239)
	button.TextSize = 13
	button.ZIndex = 31
	button.Parent = parent
	addCorner(button, 6)
	return button
end

local timeControls = Instance.new("Frame")
timeControls.Name = "TimeControls"
timeControls.AnchorPoint = Vector2.new(1, 0)
timeControls.Position = UDim2.new(1, -16, 0, 116)
timeControls.Size = UDim2.fromOffset(230, 42)
timeControls.BackgroundColor3 = Color3.fromRGB(12, 25, 37)
timeControls.BackgroundTransparency = 0.08
timeControls.BorderSizePixel = 0
timeControls.ZIndex = 30
timeControls.Active = true
timeControls.Visible = false
timeControls.Parent = background
addCorner(timeControls, 8)

local timeControlsPadding = Instance.new("UIPadding")
timeControlsPadding.PaddingLeft = UDim.new(0, 4)
timeControlsPadding.PaddingRight = UDim.new(0, 4)
timeControlsPadding.PaddingTop = UDim.new(0, 4)
timeControlsPadding.PaddingBottom = UDim.new(0, 4)
timeControlsPadding.Parent = timeControls

local timeControlsLayout = Instance.new("UIListLayout")
timeControlsLayout.FillDirection = Enum.FillDirection.Horizontal
timeControlsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
timeControlsLayout.VerticalAlignment = Enum.VerticalAlignment.Center
timeControlsLayout.Padding = UDim.new(0, 4)
timeControlsLayout.Parent = timeControls

local pauseButton = makeTimeButton("PauseButton", "Pause", 70, timeControls)
local speedButtons = {}
for _, speed in { 1, 2, 3 } do
	local button = makeTimeButton("Speed" .. tostring(speed), tostring(speed) .. "x", 44, timeControls)
	speedButtons[speed] = button
end

local cheatTroopsButton: TextButton? = nil
if RunService:IsStudio() and GameConfig.DeveloperCheatsEnabled then
	timeControls.Size = UDim2.fromOffset(310, 42)
	cheatTroopsButton = makeTimeButton("CheatTroopsButton", "+100K", 76, timeControls)
	cheatTroopsButton.BackgroundColor3 = Color3.fromRGB(119, 77, 28)
	cheatTroopsButton.TextColor3 = Color3.fromRGB(255, 226, 158)
end

local function updateTimeControls()
	for speed, button in speedButtons do
		local selected = speed == gameSpeed
		button.BackgroundColor3 = if selected then Color3.fromRGB(42, 135, 196) else Color3.fromRGB(25, 43, 58)
		button.TextColor3 = if selected then Color3.fromRGB(245, 251, 255) else Color3.fromRGB(174, 194, 208)
	end
	pauseButton.Text = if gamePaused then "Resume" else "Pause"
	pauseButton.BackgroundColor3 = if gamePaused then Color3.fromRGB(48, 145, 92) else Color3.fromRGB(25, 43, 58)
	gameScreen:SetAttribute("GameSpeed", gameSpeed)
	gameScreen:SetAttribute("GamePaused", gamePaused)
end

pauseButton.Activated:Connect(function()
	if not isConfirmed then return end
	commandEvent:FireServer(NetworkProtocol.Intent.SetPaused, { paused = not gamePaused })
end)

for speed, button in speedButtons do
	local selectedSpeed = speed
	button.Activated:Connect(function()
		commandEvent:FireServer(NetworkProtocol.Intent.SetSpeed, { speed = selectedSpeed })
	end)
end


if cheatTroopsButton then
	cheatTroopsButton.Activated:Connect(function()
		if not isConfirmed then return end
		commandEvent:FireServer(NetworkProtocol.Intent.DebugAddTroops, {})
	end)
end

updateTimeControls()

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

local combatLabelLayer = Instance.new("Frame")
combatLabelLayer.Name = "CombatFrontLabels"
combatLabelLayer.Size = UDim2.fromScale(1, 1)
combatLabelLayer.BackgroundTransparency = 1
combatLabelLayer.BorderSizePixel = 0
combatLabelLayer.Active = false
combatLabelLayer.Interactable = false
combatLabelLayer.ZIndex = 8
combatLabelLayer.Parent = mapContainer
local combatFrontLabels = {}
local COMBAT_LABEL_FOLLOW_RATE = 10
local COMBAT_LABEL_MAX_CELLS_PER_SECOND = 240

local function createCombatFrontLabel(key: string, initialPosition: Vector2)
	local label = makeLabel("Front_" .. key:gsub("%W", "_"), combatLabelLayer)
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Size = UDim2.fromOffset(120, 32)
	label.Font = Enum.Font.GothamBlack
	label.TextSize = 18
	label.TextStrokeColor3 = Color3.fromRGB(245, 247, 250)
	label.TextStrokeTransparency = 0.08
	label.ZIndex = 9
	label.Position = UDim2.fromScale(initialPosition.X, initialPosition.Y)
	local item = {
		label = label,
		currentPosition = initialPosition,
		targetPosition = initialPosition,
	}
	combatFrontLabels[key] = item
	return item
end

local function stepCombatFrontLabels(deltaTime: number)
	local followAlpha = 1 - math.exp(-COMBAT_LABEL_FOLLOW_RATE * math.max(0, deltaTime))
	local maxDistance = COMBAT_LABEL_MAX_CELLS_PER_SECOND * math.max(0, deltaTime)
	for _, item in combatFrontLabels do
		local delta = item.targetPosition - item.currentPosition
		local deltaCells = Vector2.new(delta.X * mapData.Width, delta.Y * mapData.Height)
		local stepCells = deltaCells * followAlpha
		if stepCells.Magnitude > maxDistance and maxDistance > 0 then
			stepCells = stepCells.Unit * maxDistance
		end
		item.currentPosition += Vector2.new(stepCells.X / mapData.Width, stepCells.Y / mapData.Height)
		item.label.Position = UDim2.fromScale(item.currentPosition.X, item.currentPosition.Y)
	end
end

local function updateCombatFrontVisuals()
	if territoryRenderer == nil then return end
	local visuals = latestCombatVisuals
	territoryRenderer:UpdateCombatPairs(visuals.activePairs or {}, getTerritoryOwnerId)
	local active = {}
	for _, engagement in visuals.engagements do
		active[engagement.key] = true
		local targetPosition = Vector2.new(
			(engagement.centerX + 0.5) / mapData.Width,
			(engagement.centerY + 0.5) / mapData.Height
		)
		local item = combatFrontLabels[engagement.key] or createCombatFrontLabel(engagement.key, targetPosition)
		item.targetPosition = targetPosition
		local label = item.label
		label.Text = formatCompact(engagement.troops)
		label.TextColor3 = if engagement.isPlayerAttacker
			then Color3.fromRGB(35, 178, 255)
			else Color3.fromRGB(255, 62, 91)
		label.Visible = true
	end
	for key, item in combatFrontLabels do
		if not active[key] then item.label:Destroy() combatFrontLabels[key] = nil end
	end
	gameScreen:SetAttribute("ActiveCombatFronts", #visuals.engagements)
end

RunService.RenderStepped:Connect(stepCombatFrontLabels)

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
	local minimum = MINIMUM_ATTACK_FRACTION
	local maximum = MAXIMUM_ATTACK_FRACTION
	local normalized = (attackFraction - minimum) / (maximum - minimum)
	sliderFill.Size = UDim2.fromScale(normalized, 1)
	sliderKnob.Position = UDim2.fromScale(normalized, 0.5)
	local available = localStatus.availableTroops or GameConfig.StartingTroops
	sendLabel.Text = string.format("%d%% (%s)", math.floor(attackFraction * 100 + 0.5), formatCompact(math.floor(available * attackFraction)))
	gameScreen:SetAttribute("AttackPercent", attackFraction * 100)
end

local function setAttackFraction(value: number)
	attackFraction = math.clamp(
		value,
		MINIMUM_ATTACK_FRACTION,
		MAXIMUM_ATTACK_FRACTION
	)
	updateAttackSlider()
end

local function setAttackFractionFromScreenX(screenX: number)
	local width = sliderTrack.AbsoluteSize.X
	if width <= 0 then return end
	local normalized = math.clamp((screenX - sliderTrack.AbsolutePosition.X) / width, 0, 1)
	local minimum = MINIMUM_ATTACK_FRACTION
	local maximum = MAXIMUM_ATTACK_FRACTION
	setAttackFraction(minimum + normalized * (maximum - minimum))
end

local function updateStrategyHud()
	local available = localStatus.availableTroops or 0
	local maximum = localStatus.maxTroops or 0
	local active = (localStatus.neutralCommittedTroops or 0) + (localStatus.combatCommittedTroops or 0)
	local replenish = localStatus.replenishPerSecond or 0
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

local function updateRendererVisibleRegion()
	if territoryRenderer == nil then return end
	local viewportSize = background.AbsoluteSize
	local mapSize = currentMapSize()
	if viewportSize.X <= 0 or viewportSize.Y <= 0 or mapSize.X <= 0 or mapSize.Y <= 0 then return end
	local mapTopLeft = viewportSize * 0.5 + pan - mapSize * 0.5
	local visibleMin = Vector2.new(
		math.clamp(-mapTopLeft.X, 0, mapSize.X),
		math.clamp(-mapTopLeft.Y, 0, mapSize.Y)
	)
	local visibleMax = Vector2.new(
		math.clamp(viewportSize.X - mapTopLeft.X, 0, mapSize.X),
		math.clamp(viewportSize.Y - mapTopLeft.Y, 0, mapSize.Y)
	)
	local padding = 1
	territoryRenderer:SetVisibleRegion(
		math.floor(visibleMin.X / mapSize.X * mapData.Width) - padding,
		math.floor(visibleMin.Y / mapSize.Y * mapData.Height) - padding,
		math.ceil(visibleMax.X / mapSize.X * mapData.Width) - 1 + padding,
		math.ceil(visibleMax.Y / mapSize.Y * mapData.Height) - 1 + padding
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
	if ownerVisuals then ownerVisuals:SetZoom(zoom) end
	if botSpawnPreview then botSpawnPreview:SetZoom(zoom) end
	if territoryRenderer then territoryRenderer:SetZoom(zoom) end
	updateRendererVisibleRegion()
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
	if localOwnerId == nil then return end
	local owned = localStatus.ownedCells or 0
	local available = localStatus.availableTroops or 0
	local maximum = localStatus.maxTroops or 0
	local committed = (localStatus.neutralCommittedTroops or 0) + (localStatus.combatCommittedTroops or 0)
	if type(localStatus.centroidX) == "number" and type(localStatus.centroidY) == "number" then
		territoryLabel.Position = UDim2.fromScale(
			(localStatus.centroidX + 0.5) / mapData.Width,
			(localStatus.centroidY + 0.5) / mapData.Height
		)
	end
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
	gameScreen:SetAttribute("LiveFrontierCount", localStatus.liveFrontierCount or 0)
	gameScreen:SetAttribute("TroopReplenishPerSecond", localStatus.replenishPerSecond or 0)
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

getTerritoryOwnerId = function(x: number, y: number): number
	local world = displayWorld or territoryWorld
	return if world then world:GetOwnerId(x, y) or 0 else 0
end

local function enterIdleState()
	gameScreen:SetAttribute("GamePhase", "Idle")
	instructionLabel.Text = "Click free land or a rival territory"
	cancelButton.Visible = false
	updateTerritoryStatus()
end

local function attackAt(screenPosition: Vector2)
	if not isConfirmed or localOwnerId == nil or territoryWorld == nil then return end
	local cell = screenPositionToCell(screenPosition)
	if cell == nil then return end
	local targetOwnerId = territoryWorld:GetOwnerId(cell.X, cell.Y)
	if targetOwnerId == nil or targetOwnerId == localOwnerId then return end
	commandEvent:FireServer(NetworkProtocol.Intent.AttackCell, {
		x = cell.X,
		y = cell.Y,
		fraction = attackFraction,
	})
	if targetOwnerId == 0 then
		gameScreen:SetAttribute("GamePhase", "Expanding")
		instructionLabel.Text = "Expanding into neutral land"
	else
		gameScreen:SetAttribute("GamePhase", "Combat")
		local descriptor = ownerMetadata[targetOwnerId]
		instructionLabel.Text = "Attacking " .. (if descriptor then descriptor.name else "enemy territory")
	end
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

local function applyOwnershipRuns(encoded, resetWorld: boolean, renderImmediately: boolean?, collectChanges: boolean?)
	local cellCount = mapData.Width * mapData.Height
	local valid, validationError = if resetWorld
		then NetworkProtocol.ValidateFullOwnershipRuns(encoded, cellCount)
		else NetworkProtocol.ValidateOwnershipRuns(encoded, cellCount)
	if not valid then return false, validationError end
	local changedSet = if collectChanges == false then nil else {}
	if changedSet and resetWorld and territoryWorld ~= nil and territoryRenderer ~= nil then
		for index = 0, cellCount - 1 do
			if (territoryWorld:GetOwnerIdByIndex(index) or 0) > 0 then changedSet[index] = true end
		end
	end
	if resetWorld or territoryWorld == nil then territoryWorld = TerritoryWorld.new(mapData.Width, mapData.Height) end
	for offset = 0, buffer.len(encoded) - 1, NetworkProtocol.RunRecordBytes do
		local startIndex = buffer.readu32(encoded, offset)
		local length = buffer.readu16(encoded, offset + 4)
		local ownerId = buffer.readu8(encoded, offset + 6)
		if length == 0 or startIndex + length > cellCount then return false, "Ownership run is out of bounds" end
		if resetWorld and ownerId == 0 then continue end
		for index = startIndex, startIndex + length - 1 do
			if territoryWorld:SetOwnerIdByIndex(index, ownerId) and changedSet then changedSet[index] = true end
		end
	end
	local changed = {}
	if changedSet then for index in changedSet do table.insert(changed, index) end end
	table.sort(changed)
	if renderImmediately ~= false and territoryRenderer and #changed > 0 then
		territoryRenderer:QueueClaims(changed, getTerritoryOwnerId)
	end
	return true, changed
end

local function resetDisplayWorld()
	if territoryWorld == nil then return end
	if territoryPresentation then territoryPresentation:Clear() end
	displayWorld = TerritoryWorld.new(mapData.Width, mapData.Height)
	displayWorld:LoadSnapshot(territoryWorld:GetOwnersBuffer())
	if territoryRenderer then territoryRenderer:SetOwnershipBuffer(displayWorld:GetOwnersBuffer()) end
end

local function renderCurrentWorld()
	if territoryRenderer == nil or displayWorld == nil then return end
	local occupied = {}
	for index = 0, mapData.Width * mapData.Height - 1 do
		if (displayWorld:GetOwnerIdByIndex(index) or 0) > 0 then table.insert(occupied, index) end
	end
	territoryRenderer:QueueClaims(occupied, getTerritoryOwnerId)
end

local function queuePresentationTransitions(encoded, fallbackIndices, duration)
	if territoryPresentation == nil or displayWorld == nil then return end
	if typeof(encoded) == "buffer" then
		local queued, queueError = territoryPresentation:QueueEncodedTransitions(
			encoded,
			duration,
			mapData.Width * mapData.Height
		)
		if not queued then warn("Invalid ownership presentation payload:", queueError) end
		return
	end
	local transitions = {}
	for _, index in fallbackIndices do
		table.insert(transitions, {
			index = index,
			ownerId = territoryWorld:GetOwnerIdByIndex(index) or 0,
		})
	end
	territoryPresentation:Queue(transitions, duration)
end

local function ensureRenderer(): boolean
	if territoryRenderer then return true end
	local callOk, rendererResult, rendererError = pcall(function()
		return WorldTerritoryRenderer.new({
			MapContainer = mapContainer,
			Width = mapData.Width,
			Height = mapData.Height,
			MaxPixelsPerFrame = 32768,
			MaxRunsPerFrame = 96,
			MaxRenderMilliseconds = 1.8,
		})
	end)
	if not callOk or rendererResult == nil then
		gameScreen:SetAttribute("GamePhase", "Error")
		statusLabel.Text = "Territory overlay unavailable"
		statusLabel.TextColor3 = INVALID_STATUS_COLOR
		warn("Failed to create territory overlay:", if callOk then rendererError else rendererResult)
		return false
	end
	territoryRenderer = rendererResult
	territoryRenderer:SetZoom(zoom)
	updateRendererVisibleRegion()
	resetDisplayWorld()
	territoryPresentation = TerritoryPresentation.new({
		DefaultDuration = 0.10,
		MaxCellsPerFrame = 4096,
		CatchUpCellsPerFrame = 8192,
		CatchUpThreshold = 12000,
		ApplyCell = function(index, ownerId)
			return displayWorld ~= nil and displayWorld:SetOwnerIdByIndex(index, ownerId)
		end,
		OnReveal = function(indices)
			if territoryRenderer then territoryRenderer:QueueClaims(indices, getTerritoryOwnerId) end
		end,
	})
	ownerVisuals = OwnerVisualController.new({
		MapContainer = mapContainer,
		Renderer = territoryRenderer,
		Width = mapData.Width,
		Height = mapData.Height,
		LocalOwnerId = localOwnerId,
	})
	local descriptors = {}
	for _, descriptor in ownerMetadata do table.insert(descriptors, descriptor) end
	ownerVisuals:ApplyMetadata(descriptors)
	local statuses = {}
	for _, status in ownerStatuses do table.insert(statuses, status) end
	ownerVisuals:ApplyStatuses(statuses)
	ownerVisuals:SetZoom(zoom)
	gameScreen:SetAttribute("TerritoryTileCount", territoryRenderer:GetTileCount())
	renderCurrentWorld()
	updateCombatFrontVisuals()
	return true
end

RunService.Heartbeat:Connect(function(deltaTime)
	if territoryPresentation then territoryPresentation:Step(deltaTime) end
	gameScreen:SetAttribute(
		"VisualPendingCells",
		if territoryPresentation then territoryPresentation:GetPendingCount() else 0
	)
	gameScreen:SetAttribute(
		"RenderPendingChunks",
		if territoryRenderer then territoryRenderer:GetPendingChunkCount() else 0
	)
	gameScreen:SetAttribute(
		"RenderDeferredChunks",
		if territoryRenderer then territoryRenderer:GetDeferredChunkCount() else 0
	)
end)

local function enterConfirmedState(spawnX: number?, spawnY: number?)
	if localOwnerId == nil or not ensureRenderer() then return end
	isConfirmed = true
	pendingConfirm = false
	gameScreen:SetAttribute("SelectedCellX", spawnX)
	gameScreen:SetAttribute("SelectedCellY", spawnY)
	gameScreen:SetAttribute("SpawnConfirmed", true)
	spawnMarker.Visible = false
	confirmButton.Visible = false
	statusLabel.Visible = false
	territoryLabel.Visible = true
	gameHud.Visible = true
	timeControls.Visible = true
	if botSpawnPreview then botSpawnPreview:Destroy() botSpawnPreview = nil end
	setConfirmEnabled(false)
	enterIdleState()
end

local function applyOwnerMetadata(descriptors)
	if type(descriptors) ~= "table" then return end
	for _, descriptor in descriptors do
		descriptor.id = descriptor.id or descriptor.ownerId
		if type(descriptor.id) == "number" then
			ownerMetadata[descriptor.id] = descriptor
			if descriptor.id == localOwnerId and typeof(descriptor.color) == "Color3" then
				playerColor = descriptor.color
				spawnMarker.BackgroundColor3 = playerColor
				glow.BackgroundColor3 = playerColor
			end
		end
	end
	if ownerVisuals then ownerVisuals:ApplyMetadata(descriptors) end
end

local function applyOwnerStatuses(statuses)
	if type(statuses) ~= "table" then return end
	for _, status in statuses do
		if type(status.ownerId) == "number" then ownerStatuses[status.ownerId] = status end
	end
	if ownerVisuals then ownerVisuals:ApplyStatuses(statuses) end
	for _, status in statuses do
		if status.ownerId == localOwnerId then localStatus = status break end
	end
	if not isConfirmed then return end
	updateTerritoryStatus()
	local phase = localStatus.phase
	if phase == "Defeated" or (localStatus.ownedCells or 0) <= 0 then
		gameScreen:SetAttribute("GamePhase", "Defeated")
		instructionLabel.Text = "Your territory has been defeated"
		cancelButton.Visible = false
	elseif phase == "Combat" then
		gameScreen:SetAttribute("GamePhase", "Combat")
		instructionLabel.Text = "Attacking " .. (localStatus.targetName or "enemy territory")
		cancelButton.Visible = true
	elseif phase == "Expanding" then
		gameScreen:SetAttribute("GamePhase", "Expanding")
		instructionLabel.Text = "Expanding into neutral land"
		cancelButton.Visible = true
	else
		enterIdleState()
	end
end

local function requestSnapshot()
	commandEvent:FireServer(NetworkProtocol.Intent.RequestSnapshot, {})
end

stateEvent.OnClientEvent:Connect(function(kind, payload)
	payload = if type(payload) == "table" then payload else {}
	if kind == NetworkProtocol.State.OwnershipDelta then
		local sequenceValid = NetworkProtocol.ValidateNextSequence(latestSequence, payload.sequence)
		if not sequenceValid then requestSnapshot() return end
		local hasPresentationTransitions = typeof(payload.transitions) == "buffer"
		local ok, changedOrReason = applyOwnershipRuns(payload.runs, false, false, not hasPresentationTransitions)
		if not ok then warn(changedOrReason) requestSnapshot() return end
		latestSequence = payload.sequence
		queuePresentationTransitions(
			payload.transitions,
			changedOrReason,
			if type(payload.presentationDuration) == "number" then payload.presentationDuration else 0.10
		)
	elseif kind == NetworkProtocol.State.OwnerMetadata then
		applyOwnerMetadata(payload.owners)
	elseif kind == NetworkProtocol.State.OwnerStatus then
		applyOwnerStatuses(payload.owners)
	elseif kind == NetworkProtocol.State.MatchState then
		gamePaused = payload.paused == true
		gameSpeed = if type(payload.speed) == "number" then payload.speed else gameSpeed
		updateTimeControls()
	elseif kind == NetworkProtocol.State.CombatVisuals then
		if type(payload.sequence) == "number" and type(latestSequence) == "number"
			and payload.sequence < latestSequence then
			return
		end
		latestCombatVisuals = payload
		updateCombatFrontVisuals()
	elseif kind == NetworkProtocol.State.IntentResult then
		if payload.action == NetworkProtocol.Intent.ConfirmSpawn then
			pendingConfirm = false
			if payload.ok then
				localOwnerId = payload.localOwnerId or localOwnerId
				applyOwnerMetadata(payload.owners or {})
				local descriptor = ownerMetadata[localOwnerId]
				local authoritativeColor = payload.color or (if descriptor then descriptor.color else nil)
				if typeof(authoritativeColor) == "Color3" then
					playerColor = authoritativeColor
					spawnMarker.BackgroundColor3 = playerColor
					glow.BackgroundColor3 = playerColor
				end
				enterConfirmedState(
					payload.spawnX or (if descriptor then descriptor.spawnX else nil),
					payload.spawnY or (if descriptor then descriptor.spawnY else nil)
				)
				requestSnapshot()
			else
				statusLabel.Text = payload.reason or "Spawn confirmation failed"
				statusLabel.TextColor3 = INVALID_STATUS_COLOR
				setConfirmEnabled(selectedCell ~= nil)
			end
		elseif not payload.ok and payload.reason then
			statusLabel.Visible = true
			statusLabel.Text = payload.reason
			statusLabel.TextColor3 = INVALID_STATUS_COLOR
		end
	elseif kind == NetworkProtocol.State.SnapshotBegin then
		localOwnerId = payload.localOwnerId or localOwnerId
		applyOwnerMetadata(payload.owners or {})
		applyOwnerStatuses(payload.ownerStatuses or {})
		snapshotAssembly = {
			sequence = payload.sequence,
			totalChunks = payload.totalChunks,
			totalBytes = payload.totalBytes,
			chunks = {},
		}
	elseif kind == NetworkProtocol.State.SnapshotChunk and snapshotAssembly
		and payload.sequence == snapshotAssembly.sequence then
		snapshotAssembly.chunks[payload.ordinal or payload.index] = payload.data
	elseif kind == NetworkProtocol.State.SnapshotEnd and snapshotAssembly
		and payload.sequence == snapshotAssembly.sequence then
		local assembled = buffer.create(snapshotAssembly.totalBytes)
		local writeOffset = 0
		for index = 1, snapshotAssembly.totalChunks do
			local chunk = snapshotAssembly.chunks[index]
			if typeof(chunk) ~= "buffer" then snapshotAssembly = nil requestSnapshot() return end
			buffer.copy(assembled, writeOffset, chunk, 0, buffer.len(chunk))
			writeOffset += buffer.len(chunk)
		end
		if writeOffset ~= buffer.len(assembled) then snapshotAssembly = nil requestSnapshot() return end
		local ok, reason = applyOwnershipRuns(assembled, true, false, false)
		if not ok then warn(reason) snapshotAssembly = nil requestSnapshot() return end
		latestSequence = payload.sequence
		snapshotAssembly = nil
		resetDisplayWorld()
		renderCurrentWorld()
	end
end)

confirmButton.Activated:Connect(function()
	if isConfirmed or pendingConfirm or selectedCell == nil then return end
	pendingConfirm = true
	setConfirmEnabled(false)
	statusLabel.Text = "Confirming spawn..."
	statusLabel.TextColor3 = VALID_STATUS_COLOR
	commandEvent:FireServer(NetworkProtocol.Intent.ConfirmSpawn, { x = selectedCell.X, y = selectedCell.Y })
end)

cancelButton.Activated:Connect(function()
	commandEvent:FireServer(NetworkProtocol.Intent.CancelAttack, {})
end)

background:GetPropertyChangedSignal("AbsoluteSize"):Connect(updateMapLayout)

localPlayer.CameraMode = Enum.CameraMode.Classic
UserInputService.MouseBehavior = Enum.MouseBehavior.Default
UserInputService.MouseIconEnabled = true
gameScreen:SetAttribute("SpawnConfirmed", false)
gameScreen:SetAttribute("GamePhase", "Selection")
gameScreen:SetAttribute("OwnedCellCount", 0)
gameScreen:SetAttribute("AvailableTroops", GameConfig.StartingTroops)
gameScreen:SetAttribute("MaxTroops", 100000)
gameScreen:SetAttribute("ActiveAttackTroops", 0)
gameScreen:SetAttribute("LiveFrontierCount", 0)
gameScreen:SetAttribute("TroopReplenishPerSecond", 0)
gameScreen:SetAttribute("ActiveCombatFronts", 0)
gameScreen:SetAttribute("AnnexationWorkCells", 0)
gameScreen:SetAttribute("GameSpeed", gameSpeed)
gameScreen:SetAttribute("GamePaused", gamePaused)
gameScreen:SetAttribute("BotCount", 0)
gameScreen:SetAttribute("TerritoryTileCount", 0)
gameScreen:SetAttribute("VisualPendingCells", 0)
gameScreen:SetAttribute("RenderPendingChunks", 0)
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

local bootstrapOk, bootstrapResult = pcall(function()
	return bootstrapFunction:InvokeServer()
end)
if not bootstrapOk or type(bootstrapResult) ~= "table" or bootstrapResult.protocolVersion ~= 1 then
	gameScreen:SetAttribute("GamePhase", "Error")
	statusLabel.Text = "Unable to connect to the match server"
	statusLabel.TextColor3 = INVALID_STATUS_COLOR
	confirmButton.Visible = false
	warn("OpenFront bootstrap failed:", bootstrapResult)
	return
end

bootstrapState = bootstrapResult
localOwnerId = bootstrapResult.localOwnerId
latestSequence = bootstrapResult.sequence
gamePaused = bootstrapResult.paused == true
gameSpeed = if type(bootstrapResult.speed) == "number" then bootstrapResult.speed else 1
updateTimeControls()
applyOwnerMetadata(bootstrapResult.owners or {})
local snapshotOk, snapshotError = applyOwnershipRuns(bootstrapResult.ownershipRuns, true, false, false)
if not snapshotOk then
	gameScreen:SetAttribute("GamePhase", "Error")
	statusLabel.Text = "Invalid territory snapshot"
	statusLabel.TextColor3 = INVALID_STATUS_COLOR
	confirmButton.Visible = false
	warn("OpenFront bootstrap snapshot failed:", snapshotError)
	return
end
applyOwnerStatuses(bootstrapResult.ownerStatuses or {})

if localOwnerId then
	local descriptor = ownerMetadata[localOwnerId]
	enterConfirmedState(if descriptor then descriptor.spawnX else nil, if descriptor then descriptor.spawnY else nil)
else
	local previewRoster = {}
	for ordinal, preview in bootstrapResult.botPreviews or {} do
		table.insert(previewRoster, {
			ordinal = ordinal,
			ownerId = preview.ownerId,
			name = preview.name,
			color = preview.color,
			spawn = Vector2.new(preview.spawnX, preview.spawnY),
		})
	end
	if #previewRoster > 0 then
		botSpawnPreview = BotSpawnPreview.new({
			MapContainer = mapContainer,
			MapData = mapData,
			Roster = previewRoster,
			Seed = 1,
		})
		botSpawnPreview:SetZoom(zoom)
	end
	gameScreen:SetAttribute("BotCount", #previewRoster)
end
