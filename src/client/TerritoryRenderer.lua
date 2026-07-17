local AssetService = game:GetService("AssetService")
local RunService = game:GetService("RunService")

local TerritoryRenderer = {}
TerritoryRenderer.__index = TerritoryRenderer

local MAX_TILE_SIZE = 1024

local function colorByte(value: number): number
	return math.clamp(math.floor(value * 255 + 0.5), 0, 255)
end

local function destroyImages(images)
	for _, editableImage in images do
		editableImage:Destroy()
	end
end

function TerritoryRenderer.new(config)
	assert(type(config) == "table", "TerritoryRenderer config must be a table")
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer must be a GuiObject")
	assert(type(config.Width) == "number" and config.Width > 0, "Width must be positive")
	assert(type(config.Height) == "number" and config.Height > 0, "Height must be positive")
	assert(typeof(config.Color) == "Color3", "Color must be a Color3")

	local columns = math.ceil(config.Width / MAX_TILE_SIZE)
	local rows = math.ceil(config.Height / MAX_TILE_SIZE)
	local balancedWidth = math.ceil(config.Width / columns)
	local balancedHeight = math.ceil(config.Height / rows)
	local editableImages = {}
	local tiles = {}

	local overlay = Instance.new("Frame")
	overlay.Name = "TerritoryOverlay"
	overlay.AnchorPoint = Vector2.zero
	overlay.Position = UDim2.fromScale(0, 0)
	overlay.Size = UDim2.fromScale(1, 1)
	overlay.BackgroundTransparency = 1
	overlay.BorderSizePixel = 0
	overlay.ClipsDescendants = true
	overlay.Active = false
	overlay.Interactable = false
	overlay.ZIndex = 2

	for row = 0, rows - 1 do
		for column = 0, columns - 1 do
			local originX = column * balancedWidth
			local originY = row * balancedHeight
			local tileWidth = math.min(balancedWidth, config.Width - originX)
			local tileHeight = math.min(balancedHeight, config.Height - originY)
			local ok, editableImage = pcall(function()
				return AssetService:CreateEditableImage({
					Size = Vector2.new(tileWidth, tileHeight),
				})
			end)

			if not ok or editableImage == nil then
				destroyImages(editableImages)
				overlay:Destroy()
				return nil, if ok then "CreateEditableImage returned nil" else tostring(editableImage)
			end

			local accessOk, accessError = pcall(function()
				local transparentPixel = buffer.create(4)
				editableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(1, 1), transparentPixel)
			end)
			if not accessOk then
				editableImage:Destroy()
				destroyImages(editableImages)
				overlay:Destroy()
				return nil, tostring(accessError)
			end

			table.insert(editableImages, editableImage)
			local tileNumber = #tiles + 1
			local label = Instance.new("ImageLabel")
			label.Name = string.format("Tile%03d", tileNumber)
			label.AnchorPoint = Vector2.zero
			label.Position = UDim2.fromScale(originX / config.Width, originY / config.Height)
			label.Size = UDim2.fromScale(tileWidth / config.Width, tileHeight / config.Height)
			label.BackgroundTransparency = 1
			label.BorderSizePixel = 0
			label.Active = false
			label.Interactable = false
			label.ZIndex = 2
			label.ScaleType = Enum.ScaleType.Stretch
			label.ResampleMode = Enum.ResamplerMode.Pixelated
			label.ImageContent = Content.fromObject(editableImage)
			label.Parent = overlay

			table.insert(tiles, {
				originX = originX,
				originY = originY,
				width = tileWidth,
				height = tileHeight,
				editableImage = editableImage,
				dirty = {},
			})
		end
	end

	overlay.Parent = config.MapContainer
	local self = setmetatable({}, TerritoryRenderer)
	self._width = config.Width
	self._height = config.Height
	self._columns = columns
	self._rows = rows
	self._balancedWidth = balancedWidth
	self._balancedHeight = balancedHeight
	self._tiles = tiles
	self._editableImages = editableImages
	self._overlay = overlay
	self._red = colorByte(config.Color.R)
	self._green = colorByte(config.Color.G)
	self._blue = colorByte(config.Color.B)
	self._alpha = math.clamp(math.floor(config.Alpha or 165), 0, 255)
	local borderColor = config.BorderColor or config.Color:Lerp(Color3.new(0, 0, 0), 0.55)
	self._borderRed = colorByte(borderColor.R)
	self._borderGreen = colorByte(borderColor.G)
	self._borderBlue = colorByte(borderColor.B)
	self._borderAlpha = math.clamp(math.floor(config.BorderAlpha or math.min(255, self._alpha + 55)), 0, 255)
	self._nextTile = 1
	self._destroyed = false
	self._renderConnection = RunService.RenderStepped:Connect(function()
		self:_flushOneTile()
	end)
	return self
end

function TerritoryRenderer:_tileForCell(x: number, y: number)
	local column = math.min(math.floor(x / self._balancedWidth), self._columns - 1)
	local row = math.min(math.floor(y / self._balancedHeight), self._rows - 1)
	local tileIndex = row * self._columns + column + 1
	local tile = self._tiles[tileIndex]
	return tile, x - tile.originX, y - tile.originY
end

function TerritoryRenderer:_queuePixel(x: number, y: number, style: number)
	local tile, localX, localY = self:_tileForCell(x, y)
	tile.dirty[localY * tile.width + localX] = style
end

function TerritoryRenderer:QueueOwned(indices, isOwned)
	if self._destroyed then
		return
	end
	local affected = {}
	for _, index in indices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			local x = index % self._width
			local y = math.floor(index / self._width)
			if type(isOwned) ~= "function" then
				self:_queuePixel(x, y, 1)
			else
				affected[index] = true
				if x > 0 then affected[index - 1] = true end
				if x + 1 < self._width then affected[index + 1] = true end
				if y > 0 then affected[index - self._width] = true end
				if y + 1 < self._height then affected[index + self._width] = true end
			end
		end
	end
	if type(isOwned) ~= "function" then return end

	for index in affected do
		local x = index % self._width
		local y = math.floor(index / self._width)
		if isOwned(x, y) then
			local isBorder = x == 0 or y == 0 or x + 1 == self._width or y + 1 == self._height
			if not isBorder then
				isBorder = not isOwned(x - 1, y)
					or not isOwned(x + 1, y)
					or not isOwned(x, y - 1)
					or not isOwned(x, y + 1)
			end
			self:_queuePixel(x, y, if isBorder then 2 else 1)
		end
	end
end

function TerritoryRenderer:_writeRun(tile, y: number, startX: number, endX: number, style: number)
	local length = endX - startX + 1
	local pixels = buffer.create(length * 4)
	local red = if style == 2 then self._borderRed else self._red
	local green = if style == 2 then self._borderGreen else self._green
	local blue = if style == 2 then self._borderBlue else self._blue
	local alpha = if style == 2 then self._borderAlpha else self._alpha
	for pixel = 0, length - 1 do
		local offset = pixel * 4
		buffer.writeu8(pixels, offset, red)
		buffer.writeu8(pixels, offset + 1, green)
		buffer.writeu8(pixels, offset + 2, blue)
		buffer.writeu8(pixels, offset + 3, alpha)
	end
	tile.editableImage:WritePixelsBuffer(Vector2.new(startX, y), Vector2.new(length, 1), pixels)
end

function TerritoryRenderer:_flushTile(tile)
	local indices = {}
	for localIndex in tile.dirty do
		table.insert(indices, localIndex)
	end
	if #indices == 0 then
		return false
	end
	local styles = table.clone(tile.dirty)
	table.clear(tile.dirty)
	table.sort(indices)

	local first = indices[1]
	local runY = math.floor(first / tile.width)
	local runStart = first % tile.width
	local runEnd = runStart
	local runStyle = styles[first]
	for position = 2, #indices do
		local localIndex = indices[position]
		local y = math.floor(localIndex / tile.width)
		local x = localIndex % tile.width
		local style = styles[localIndex]
		if y == runY and x == runEnd + 1 and style == runStyle then
			runEnd = x
		else
			self:_writeRun(tile, runY, runStart, runEnd, runStyle)
			runY = y
			runStart = x
			runEnd = x
			runStyle = style
		end
	end
	self:_writeRun(tile, runY, runStart, runEnd, runStyle)
	return true
end

function TerritoryRenderer:_flushOneTile()
	if self._destroyed then
		return
	end
	for offset = 0, #self._tiles - 1 do
		local tileIndex = ((self._nextTile - 1 + offset) % #self._tiles) + 1
		if self:_flushTile(self._tiles[tileIndex]) then
			self._nextTile = (tileIndex % #self._tiles) + 1
			return
		end
	end
end

function TerritoryRenderer:GetTileCount(): number
	return #self._tiles
end

function TerritoryRenderer:FlushForTesting()
	if self._destroyed then return end
	for _, tile in self._tiles do
		self:_flushTile(tile)
	end
end

function TerritoryRenderer:Destroy()
	if self._destroyed then
		return
	end
	self._destroyed = true
	if self._renderConnection then
		self._renderConnection:Disconnect()
	end
	self._overlay:Destroy()
	destroyImages(self._editableImages)
end

return table.freeze(TerritoryRenderer)
