local OwnerVisualController = {}
OwnerVisualController.__index = OwnerVisualController

local function formatCompact(value: number): string
	local absolute = math.abs(value)
	if absolute >= 1000000 then return string.format("%.2fM", value / 1000000) end
	if absolute >= 100000 then return string.format("%.0fK", value / 1000) end
	if absolute >= 10000 then return string.format("%.1fK", value / 1000) end
	if absolute >= 1000 then return string.format("%.2fK", value / 1000) end
	return tostring(math.floor(value + 0.5))
end

local function createLabel(parent: Instance, descriptor)
	local frame = Instance.new("Frame")
	frame.Name = "OwnerLabel_" .. tostring(descriptor.id)
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Size = UDim2.fromOffset(210, 50)
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.Active = false
	frame.Interactable = false
	frame.ZIndex = 5
	frame.Parent = parent

	local scale = Instance.new("UIScale")
	scale.Scale = if descriptor.isBot then 0.54 else 0.70
	scale.Parent = frame

	local textColor = descriptor.color:Lerp(Color3.new(0, 0, 0), if descriptor.isBot then 0.68 else 0.78)
	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "OwnerName"
	nameLabel.Size = UDim2.new(1, 0, 0, 29)
	nameLabel.BackgroundTransparency = 1
	nameLabel.Font = Enum.Font.GothamBold
	nameLabel.Text = descriptor.name
	nameLabel.TextColor3 = textColor
	nameLabel.TextStrokeColor3 = Color3.fromRGB(235, 240, 236)
	nameLabel.TextStrokeTransparency = 0.42
	nameLabel.TextSize = if descriptor.isBot then 18 else 21
	nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
	nameLabel.Active = false
	nameLabel.ZIndex = 5
	nameLabel.Parent = frame

	local troopLabel = Instance.new("TextLabel")
	troopLabel.Name = "TroopCount"
	troopLabel.Position = UDim2.fromOffset(0, 27)
	troopLabel.Size = UDim2.new(1, 0, 0, 19)
	troopLabel.BackgroundTransparency = 1
	troopLabel.Font = Enum.Font.GothamBold
	troopLabel.Text = "0"
	troopLabel.TextColor3 = textColor
	troopLabel.TextStrokeColor3 = nameLabel.TextStrokeColor3
	troopLabel.TextStrokeTransparency = 0.48
	troopLabel.TextSize = 13
	troopLabel.Active = false
	troopLabel.ZIndex = 5
	troopLabel.Parent = frame

	return {
		frame = frame,
		scale = scale,
		troopLabel = troopLabel,
		isBot = descriptor.isBot,
	}
end

function OwnerVisualController.new(config)
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer is required")
	assert(config.Renderer, "Renderer is required")
	assert(type(config.Width) == "number" and config.Width > 0, "Width is required")
	assert(type(config.Height) == "number" and config.Height > 0, "Height is required")
	return setmetatable({
		_mapContainer = config.MapContainer,
		_renderer = config.Renderer,
		_width = config.Width,
		_height = config.Height,
		_localOwnerId = config.LocalOwnerId,
		_items = {},
		_metadata = {},
		_statuses = {},
		_zoom = 1,
	}, OwnerVisualController)
end

function OwnerVisualController:ApplyMetadata(descriptors)
	for _, descriptor in descriptors do
		if type(descriptor.id) ~= "number" or typeof(descriptor.color) ~= "Color3" then continue end
		self._metadata[descriptor.id] = descriptor
		local alpha = if descriptor.isBot then 150 else 165
		local borderAlpha = if descriptor.isBot then 215 else 225
		self._renderer:RegisterOwner(
			descriptor.id,
			descriptor.color,
			alpha,
			descriptor.color:Lerp(Color3.new(0, 0, 0), 0.56),
			borderAlpha
		)
		if descriptor.id ~= self._localOwnerId and self._items[descriptor.id] == nil then
			self._items[descriptor.id] = createLabel(self._mapContainer, descriptor)
		end
	end
	self:SetZoom(self._zoom)
end

function OwnerVisualController:ApplyStatuses(statuses)
	for _, status in statuses do
		if type(status.ownerId) ~= "number" then continue end
		self._statuses[status.ownerId] = status
		local item = self._items[status.ownerId]
		if item then
			item.frame.Visible = (status.ownedCells or 0) > 0
			item.troopLabel.Text = formatCompact(status.availableTroops or 0)
			if type(status.centroidX) == "number" and type(status.centroidY) == "number" then
				item.frame.Position = UDim2.fromScale(
					(status.centroidX + 0.5) / self._width,
					(status.centroidY + 0.5) / self._height
				)
			end
			local territoryScale = math.clamp(
				0.43 + math.pow(math.max(status.ownedCells or 1, 1) / 400, 0.25) * 0.24,
				0.48,
				1.0
			)
			local zoomScale = math.clamp(0.90 + math.log(math.max(1, self._zoom)) * 0.10, 0.90, 1.18)
			item.scale.Scale = territoryScale * zoomScale
		end
	end
end

function OwnerVisualController:GetStatus(ownerId: number)
	return self._statuses[ownerId]
end

function OwnerVisualController:GetMetadata(ownerId: number)
	return self._metadata[ownerId]
end

function OwnerVisualController:SetZoom(zoom: number)
	self._zoom = math.max(1, zoom)
	for ownerId, item in self._items do
		local status = self._statuses[ownerId]
		local territoryScale = math.clamp(
			0.43 + math.pow(math.max(if status then status.ownedCells or 1 else 1, 1) / 400, 0.25) * 0.24,
			0.48,
			1.0
		)
		local zoomScale = math.clamp(0.90 + math.log(self._zoom) * 0.10, 0.90, 1.18)
		item.scale.Scale = territoryScale * zoomScale
	end
end

function OwnerVisualController:Destroy()
	for _, item in self._items do item.frame:Destroy() end
	table.clear(self._items)
	table.clear(self._metadata)
	table.clear(self._statuses)
end

return table.freeze(OwnerVisualController)
