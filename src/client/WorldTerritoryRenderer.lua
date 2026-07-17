local AssetService = game:GetService("AssetService")
local RunService = game:GetService("RunService")

local WorldTerritoryRenderer = {}
WorldTerritoryRenderer.__index = WorldTerritoryRenderer

local MAX_TILE_SIZE = 1024

local function colorByte(value: number): number
	return math.clamp(math.floor(value * 255 + 0.5), 0, 255)
end

local function destroyImages(images)
	for _, image in images do image:Destroy() end
end

function WorldTerritoryRenderer.new(config)
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer must be a GuiObject")
	assert(type(config.Width) == "number" and config.Width > 0, "Width must be positive")
	assert(type(config.Height) == "number" and config.Height > 0, "Height must be positive")

	local columns = math.ceil(config.Width / MAX_TILE_SIZE)
	local rows = math.ceil(config.Height / MAX_TILE_SIZE)
	local balancedWidth = math.ceil(config.Width / columns)
	local balancedHeight = math.ceil(config.Height / rows)
	local editableImages = {}
	local tiles = {}

	local overlay = Instance.new("Frame")
	overlay.Name = "TerritoryOverlay"
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundTransparency = 1
	overlay.BorderSizePixel = 0
	overlay.ClipsDescendants = true
	overlay.Active = false
	overlay.Interactable = false
	overlay.ZIndex = 2

	for row = 0, rows - 1 do
		for column = 0, columns - 1 do
			local originX, originY = column * balancedWidth, row * balancedHeight
			local tileWidth = math.min(balancedWidth, config.Width - originX)
			local tileHeight = math.min(balancedHeight, config.Height - originY)
			local ok, image = pcall(function()
				return AssetService:CreateEditableImage({ Size = Vector2.new(tileWidth, tileHeight) })
			end)
			if not ok or image == nil then
				destroyImages(editableImages)
				overlay:Destroy()
				return nil, if ok then "CreateEditableImage returned nil" else tostring(image)
			end
			local accessOk, accessError = pcall(function()
				image:WritePixelsBuffer(Vector2.zero, Vector2.new(1, 1), buffer.create(4))
			end)
			if not accessOk then
				image:Destroy()
				destroyImages(editableImages)
				overlay:Destroy()
				return nil, tostring(accessError)
			end
			table.insert(editableImages, image)

			local label = Instance.new("ImageLabel")
			label.Name = string.format("Tile%03d", #tiles + 1)
			label.Position = UDim2.fromScale(originX / config.Width, originY / config.Height)
			label.Size = UDim2.fromScale(tileWidth / config.Width, tileHeight / config.Height)
			label.BackgroundTransparency = 1
			label.BorderSizePixel = 0
			label.Active = false
			label.Interactable = false
			label.ZIndex = 2
			label.ScaleType = Enum.ScaleType.Stretch
			label.ResampleMode = Enum.ResamplerMode.Pixelated
			label.ImageContent = Content.fromObject(image)
			label.Parent = overlay
			table.insert(tiles, {
				originX = originX, originY = originY, width = tileWidth, height = tileHeight,
				editableImage = image, dirty = {},
			})
		end
	end

	overlay.Parent = config.MapContainer
	local self = setmetatable({}, WorldTerritoryRenderer)
	self._width, self._height = config.Width, config.Height
	self._columns, self._rows = columns, rows
	self._balancedWidth, self._balancedHeight = balancedWidth, balancedHeight
	self._tiles, self._editableImages, self._overlay = tiles, editableImages, overlay
	self._palettes = {}
	self._nextTile = 1
	self._destroyed = false
	self._renderConnection = RunService.RenderStepped:Connect(function() self:_flushOneTile() end)
	return self
end

function WorldTerritoryRenderer:RegisterOwner(ownerId: number, color: Color3, alpha: number?, borderColor: Color3?, borderAlpha: number?)
	assert(type(ownerId) == "number" and ownerId % 1 == 0 and ownerId >= 1 and ownerId <= 255, "Invalid owner ID")
	assert(typeof(color) == "Color3", "Color must be Color3")
	local dark = borderColor or color:Lerp(Color3.new(0, 0, 0), 0.58)
	self._palettes[ownerId] = {
		fill = { colorByte(color.R), colorByte(color.G), colorByte(color.B), math.clamp(math.floor(alpha or 165), 0, 255) },
		border = { colorByte(dark.R), colorByte(dark.G), colorByte(dark.B), math.clamp(math.floor(borderAlpha or 225), 0, 255) },
	}
end

function WorldTerritoryRenderer:_tileForCell(x, y)
	local column = math.min(math.floor(x / self._balancedWidth), self._columns - 1)
	local row = math.min(math.floor(y / self._balancedHeight), self._rows - 1)
	local tile = self._tiles[row * self._columns + column + 1]
	return tile, x - tile.originX, y - tile.originY
end

function WorldTerritoryRenderer:_queuePixel(x, y, style)
	local tile, localX, localY = self:_tileForCell(x, y)
	tile.dirty[localY * tile.width + localX] = style
end

function WorldTerritoryRenderer:QueueClaims(indices, getOwnerId)
	if self._destroyed then return end
	assert(type(getOwnerId) == "function", "getOwnerId must be a function")
	local affected = {}
	for _, index in indices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			affected[index] = true
			local x, y = index % self._width, math.floor(index / self._width)
			if x > 0 then affected[index - 1] = true end
			if x + 1 < self._width then affected[index + 1] = true end
			if y > 0 then affected[index - self._width] = true end
			if y + 1 < self._height then affected[index + self._width] = true end
		end
	end
	for index in affected do
		local x, y = index % self._width, math.floor(index / self._width)
		local ownerId = getOwnerId(x, y) or 0
		if ownerId == 0 then
			self:_queuePixel(x, y, 0)
		else
			local border = x == 0 or y == 0 or x + 1 == self._width or y + 1 == self._height
			if not border then
				border = getOwnerId(x - 1, y) ~= ownerId or getOwnerId(x + 1, y) ~= ownerId
					or getOwnerId(x, y - 1) ~= ownerId or getOwnerId(x, y + 1) ~= ownerId
			end
			self:_queuePixel(x, y, ownerId * 2 + if border then 1 else 0)
		end
	end
end

function WorldTerritoryRenderer:_writeRun(tile, y, startX, endX, style)
	local length = endX - startX + 1
	local pixels = buffer.create(length * 4)
	local rgba = { 0, 0, 0, 0 }
	if style > 0 then
		local ownerId = math.floor(style / 2)
		local palette = self._palettes[ownerId]
		if palette then rgba = if style % 2 == 1 then palette.border else palette.fill end
	end
	for pixel = 0, length - 1 do
		local offset = pixel * 4
		for channel = 1, 4 do buffer.writeu8(pixels, offset + channel - 1, rgba[channel]) end
	end
	tile.editableImage:WritePixelsBuffer(Vector2.new(startX, y), Vector2.new(length, 1), pixels)
end

function WorldTerritoryRenderer:_flushTile(tile)
	local indices = {}
	for index in tile.dirty do table.insert(indices, index) end
	if #indices == 0 then return false end
	local styles = table.clone(tile.dirty)
	table.clear(tile.dirty)
	table.sort(indices)
	local first = indices[1]
	local runY, runStart, runEnd, runStyle = math.floor(first / tile.width), first % tile.width, first % tile.width, styles[first]
	for position = 2, #indices do
		local index = indices[position]
		local y, x, style = math.floor(index / tile.width), index % tile.width, styles[index]
		if y == runY and x == runEnd + 1 and style == runStyle then
			runEnd = x
		else
			self:_writeRun(tile, runY, runStart, runEnd, runStyle)
			runY, runStart, runEnd, runStyle = y, x, x, style
		end
	end
	self:_writeRun(tile, runY, runStart, runEnd, runStyle)
	return true
end

function WorldTerritoryRenderer:_flushOneTile()
	if self._destroyed then return end
	for offset = 0, #self._tiles - 1 do
		local index = ((self._nextTile - 1 + offset) % #self._tiles) + 1
		if self:_flushTile(self._tiles[index]) then
			self._nextTile = (index % #self._tiles) + 1
			return
		end
	end
end

function WorldTerritoryRenderer:GetTileCount(): number return #self._tiles end
function WorldTerritoryRenderer:FlushForTesting()
	for _, tile in self._tiles do self:_flushTile(tile) end
end
function WorldTerritoryRenderer:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	if self._renderConnection then self._renderConnection:Disconnect() end
	self._overlay:Destroy()
	destroyImages(self._editableImages)
end

return table.freeze(WorldTerritoryRenderer)
