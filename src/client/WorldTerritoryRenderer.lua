local AssetService = game:GetService("AssetService")
local RunService = game:GetService("RunService")

local WorldTerritoryRenderer = {}
WorldTerritoryRenderer.__index = WorldTerritoryRenderer

local MAX_TILE_SIZE = 1024
-- Smaller dirty blocks avoid repainting 1,024 pixels when a sparse frontier
-- changed only a handful. They remain large enough to keep EditableImage write
-- call counts bounded and deduplicated across neighboring captures.
local DIRTY_CHUNK_SIZE = 16
local DEFAULT_MAX_PIXELS_PER_FRAME = 32768
local DEFAULT_MAX_WRITES_PER_FRAME = 64
local DEFAULT_MAX_RENDER_MILLISECONDS = 4.0
local ATTACKER_COMBAT_STYLE = -1
local DEFENDER_COMBAT_STYLE = -2
local ATTACKER_COMBAT_RGBA = { 176, 42, 47, 225 }
local DEFENDER_COMBAT_RGBA = { 112, 57, 60, 72 }
local TRANSPARENT_RGBA = { 0, 0, 0, 0 }

local function colorByte(value: number): number
	return math.clamp(math.floor(value * 255 + 0.5), 0, 255)
end

local function bordersNeighbor(ownerId: number, neighborOwnerId: number): boolean
	if neighborOwnerId == ownerId then return false end
	return neighborOwnerId == 0 or ownerId > neighborOwnerId
end

local function ownerPairKey(leftOwnerId: number, rightOwnerId: number): string?
	if leftOwnerId <= 0 or rightOwnerId <= 0 or leftOwnerId == rightOwnerId then return nil end
	if leftOwnerId > rightOwnerId then leftOwnerId, rightOwnerId = rightOwnerId, leftOwnerId end
	return tostring(leftOwnerId) .. ":" .. tostring(rightOwnerId)
end

local function destroyImages(images)
	for _, image in images do image:Destroy() end
end

function WorldTerritoryRenderer.new(config)
	assert(config.MapContainer and config.MapContainer:IsA("GuiObject"), "MapContainer must be a GuiObject")
	assert(type(config.Width) == "number" and config.Width > 0, "Width must be positive")
	assert(type(config.Height) == "number" and config.Height > 0, "Height must be positive")
	local maxPixelsPerFrame = config.MaxPixelsPerFrame or DEFAULT_MAX_PIXELS_PER_FRAME
	local maxWritesPerFrame = config.MaxRunsPerFrame or DEFAULT_MAX_WRITES_PER_FRAME
	local maxRenderMilliseconds = config.MaxRenderMilliseconds or DEFAULT_MAX_RENDER_MILLISECONDS
	assert(maxPixelsPerFrame % 1 == 0 and maxPixelsPerFrame >= 1, "MaxPixelsPerFrame must be a positive integer")
	assert(maxWritesPerFrame % 1 == 0 and maxWritesPerFrame >= 1, "MaxRunsPerFrame must be a positive integer")
	assert(type(maxRenderMilliseconds) == "number" and maxRenderMilliseconds > 0, "MaxRenderMilliseconds must be positive")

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
				originX = originX,
				originY = originY,
				width = tileWidth,
				height = tileHeight,
				chunkColumns = math.ceil(tileWidth / DIRTY_CHUNK_SIZE),
				editableImage = image,
				pendingChunks = {},
				pendingChunkSet = {},
				pendingChunkHead = 1,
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
	self._combatStyles = {}
	self._activeCombatPairs = {}
	self._pairKeysByCell = {}
	self._cellsByPair = {}
	self._getOwnerId = nil
	self._ownerBuffer = nil
	self._maxPixelsPerFrame = maxPixelsPerFrame
	self._maxWritesPerFrame = maxWritesPerFrame
	self._maxRenderMilliseconds = maxRenderMilliseconds
	self._nextTile = 1
	self._destroyed = false
	self._renderConnection = RunService.RenderStepped:Connect(function() self:_flushFrame() end)
	return self
end

function WorldTerritoryRenderer:SetOwnershipBuffer(owners: buffer)
	assert(typeof(owners) == "buffer" and buffer.len(owners) == self._width * self._height, "Ownership buffer size mismatch")
	self._ownerBuffer = owners
	table.clear(self._pairKeysByCell)
	table.clear(self._cellsByPair)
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

function WorldTerritoryRenderer:_queueChunkForCell(x, y)
	local tile, localX, localY = self:_tileForCell(x, y)
	local chunkX = math.floor(localX / DIRTY_CHUNK_SIZE)
	local chunkY = math.floor(localY / DIRTY_CHUNK_SIZE)
	local key = chunkY * tile.chunkColumns + chunkX
	if tile.pendingChunkSet[key] then return end
	tile.pendingChunkSet[key] = true
	table.insert(tile.pendingChunks, key)
end

function WorldTerritoryRenderer:_styleForCell(index)
	local combatStyle = self._combatStyles[index]
	if combatStyle ~= nil then return combatStyle end
	local x, y = index % self._width, math.floor(index / self._width)
	local ownerId
	if self._ownerBuffer then
		ownerId = buffer.readu8(self._ownerBuffer, index)
	elseif self._getOwnerId then
		ownerId = self._getOwnerId(x, y) or 0
	else
		return 0
	end
	if ownerId == 0 then return 0 end
	local pairKeys = self._pairKeysByCell[index]
	if pairKeys then
		local defenderStyle = nil
		for pairKey in pairKeys do
			local pair = self._activeCombatPairs[pairKey]
			if pair then
				if ownerId == pair.attackerId then return ATTACKER_COMBAT_STYLE end
				if ownerId == pair.defenderId then defenderStyle = DEFENDER_COMBAT_STYLE end
			end
		end
		if defenderStyle then return defenderStyle end
	end
	local border = x == 0 or y == 0 or x + 1 == self._width or y + 1 == self._height
	if not border then
		-- Both territories used to darken their edge cell, producing a two-pixel
		-- seam. Against another owner, only the higher stable owner ID paints the
		-- shared edge; against unowned terrain, the territory still paints its edge.
		if self._ownerBuffer then
			border = bordersNeighbor(ownerId, buffer.readu8(self._ownerBuffer, index - 1))
				or bordersNeighbor(ownerId, buffer.readu8(self._ownerBuffer, index + 1))
				or bordersNeighbor(ownerId, buffer.readu8(self._ownerBuffer, index - self._width))
				or bordersNeighbor(ownerId, buffer.readu8(self._ownerBuffer, index + self._width))
		else
			border = bordersNeighbor(ownerId, self._getOwnerId(x - 1, y) or 0)
				or bordersNeighbor(ownerId, self._getOwnerId(x + 1, y) or 0)
				or bordersNeighbor(ownerId, self._getOwnerId(x, y - 1) or 0)
				or bordersNeighbor(ownerId, self._getOwnerId(x, y + 1) or 0)
		end
	end
	return ownerId * 2 + if border then 1 else 0
end

function WorldTerritoryRenderer:_refreshPairMembership(index)
	local previous = self._pairKeysByCell[index]
	if previous then
		for key in previous do
			local cells = self._cellsByPair[key]
			if cells then
				cells[index] = nil
				if next(cells) == nil then self._cellsByPair[key] = nil end
			end
		end
		self._pairKeysByCell[index] = nil
	end
	if self._ownerBuffer == nil then return end
	local ownerId = buffer.readu8(self._ownerBuffer, index)
	if ownerId == 0 then return end
	local x, y = index % self._width, math.floor(index / self._width)
	local pairKeys = {}
	local function addNeighbor(neighborIndex)
		local key = ownerPairKey(ownerId, buffer.readu8(self._ownerBuffer, neighborIndex))
		if key then pairKeys[key] = true end
	end
	if x > 0 then addNeighbor(index - 1) end
	if x + 1 < self._width then addNeighbor(index + 1) end
	if y > 0 then addNeighbor(index - self._width) end
	if y + 1 < self._height then addNeighbor(index + self._width) end
	if next(pairKeys) == nil then return end
	self._pairKeysByCell[index] = pairKeys
	for key in pairKeys do
		local cells = self._cellsByPair[key]
		if cells == nil then cells = {} self._cellsByPair[key] = cells end
		cells[index] = true
	end
end

function WorldTerritoryRenderer:_rgbaForStyle(style)
	if style == ATTACKER_COMBAT_STYLE then return ATTACKER_COMBAT_RGBA end
	if style == DEFENDER_COMBAT_STYLE then return DEFENDER_COMBAT_RGBA end
	if style > 0 then
		local palette = self._palettes[math.floor(style / 2)]
		if palette then return if style % 2 == 1 then palette.border else palette.fill end
	end
	return TRANSPARENT_RGBA
end

function WorldTerritoryRenderer:QueueClaims(indices, getOwnerId)
	if self._destroyed then return end
	assert(type(getOwnerId) == "function", "getOwnerId must be a function")
	self._getOwnerId = getOwnerId
	local affected = {}
	for _, index in indices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			affected[index] = true
			local x, y = index % self._width, math.floor(index / self._width)
			if x > 0 then
				affected[index - 1] = true
			end
			if x + 1 < self._width then
				affected[index + 1] = true
			end
			if y > 0 then
				affected[index - self._width] = true
			end
			if y + 1 < self._height then
				affected[index + self._width] = true
			end
		end
	end
	for index in affected do
		self:_refreshPairMembership(index)
		self:_queueChunkForCell(index % self._width, math.floor(index / self._width))
	end
end

function WorldTerritoryRenderer:UpdateCombatPairs(pairs, getOwnerId)
	if self._destroyed then return end
	assert(type(pairs) == "table", "pairs must be a table")
	assert(type(getOwnerId) == "function", "getOwnerId must be a function")
	self._getOwnerId = getOwnerId
	local nextPairs = {}
	for _, pair in pairs do
		if type(pair) ~= "table" then continue end
		local attackerId, defenderId = pair.attackerId, pair.defenderId
		if type(attackerId) ~= "number" or type(defenderId) ~= "number" then continue end
		local key = ownerPairKey(attackerId, defenderId)
		if key then nextPairs[key] = { attackerId = attackerId, defenderId = defenderId } end
	end
	local changedPairs = {}
	for key, oldPair in self._activeCombatPairs do
		local nextPair = nextPairs[key]
		if nextPair == nil or nextPair.attackerId ~= oldPair.attackerId then changedPairs[key] = true end
	end
	for key, nextPair in nextPairs do
		local oldPair = self._activeCombatPairs[key]
		if oldPair == nil or oldPair.attackerId ~= nextPair.attackerId then changedPairs[key] = true end
	end
	self._activeCombatPairs = nextPairs
	for key in changedPairs do
		local cells = self._cellsByPair[key]
		if cells then
			for index in cells do
				self:_queueChunkForCell(index % self._width, math.floor(index / self._width))
			end
		end
	end
end

function WorldTerritoryRenderer:UpdateCombatFront(attackerIndices, defenderIndices, getOwnerId)
	if self._destroyed then return end
	assert(type(getOwnerId) == "function", "getOwnerId must be a function")
	self._getOwnerId = getOwnerId
	local nextStyles = {}
	for _, index in defenderIndices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			nextStyles[index] = DEFENDER_COMBAT_STYLE
		end
	end
	for _, index in attackerIndices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			nextStyles[index] = ATTACKER_COMBAT_STYLE
		end
	end
	local affected = {}
	for index in self._combatStyles do affected[index] = true end
	for index in nextStyles do affected[index] = true end
	self._combatStyles = nextStyles
	for index in affected do self:_queueChunkForCell(index % self._width, math.floor(index / self._width)) end
end

function WorldTerritoryRenderer:_chunkBounds(tile, key)
	local chunkX = key % tile.chunkColumns
	local chunkY = math.floor(key / tile.chunkColumns)
	local x = chunkX * DIRTY_CHUNK_SIZE
	local y = chunkY * DIRTY_CHUNK_SIZE
	return x, y, math.min(DIRTY_CHUNK_SIZE, tile.width - x), math.min(DIRTY_CHUNK_SIZE, tile.height - y)
end

function WorldTerritoryRenderer:_writeChunk(tile, key)
	local localX, localY, width, height = self:_chunkBounds(tile, key)
	local pixels = buffer.create(width * height * 4)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local globalX = tile.originX + localX + x
			local globalY = tile.originY + localY + y
			local rgba = self:_rgbaForStyle(self:_styleForCell(globalY * self._width + globalX))
			local offset = (y * width + x) * 4
			for channel = 1, 4 do buffer.writeu8(pixels, offset + channel - 1, rgba[channel]) end
		end
	end
	tile.editableImage:WritePixelsBuffer(Vector2.new(localX, localY), Vector2.new(width, height), pixels)
	return width * height
end

function WorldTerritoryRenderer:_compactChunkQueue(tile)
	if tile.pendingChunkHead > #tile.pendingChunks then
		table.clear(tile.pendingChunks)
		tile.pendingChunkHead = 1
	elseif tile.pendingChunkHead > 1024 and tile.pendingChunkHead > #tile.pendingChunks / 2 then
		local compacted = table.create(#tile.pendingChunks - tile.pendingChunkHead + 1)
		for position = tile.pendingChunkHead, #tile.pendingChunks do table.insert(compacted, tile.pendingChunks[position]) end
		tile.pendingChunks = compacted
		tile.pendingChunkHead = 1
	end
end

function WorldTerritoryRenderer:_popChunk(tile)
	if tile.pendingChunkHead > #tile.pendingChunks then self:_compactChunkQueue(tile) return nil end
	local key = tile.pendingChunks[tile.pendingChunkHead]
	tile.pendingChunkHead += 1
	tile.pendingChunkSet[key] = nil
	self:_compactChunkQueue(tile)
	return key
end

function WorldTerritoryRenderer:_requeueChunk(tile, key)
	if tile.pendingChunkSet[key] then return end
	tile.pendingChunkSet[key] = true
	table.insert(tile.pendingChunks, key)
end

function WorldTerritoryRenderer:_hasPendingChunks(): boolean
	for _, tile in self._tiles do
		if tile.pendingChunkHead <= #tile.pendingChunks then return true end
	end
	return false
end

function WorldTerritoryRenderer:_flushFrame(maxPixels, maxWrites, maxMilliseconds)
	if self._destroyed then return false end
	maxPixels = maxPixels or self._maxPixelsPerFrame
	maxWrites = maxWrites or self._maxWritesPerFrame
	maxMilliseconds = maxMilliseconds or self._maxRenderMilliseconds
	local started = os.clock()
	local pixels, writes = 0, 0
	while writes < maxWrites do
		local tileIndex, key
		for offset = 0, #self._tiles - 1 do
			local candidateIndex = ((self._nextTile - 1 + offset) % #self._tiles) + 1
			local candidate = self._tiles[candidateIndex]
			key = self:_popChunk(candidate)
			if key ~= nil then tileIndex = candidateIndex break end
		end
		if tileIndex == nil then break end
		local tile = self._tiles[tileIndex]
		local _, _, width, height = self:_chunkBounds(tile, key)
		local area = width * height
		if pixels > 0 and pixels + area > maxPixels then
			self:_requeueChunk(tile, key)
			break
		end
		local ok, result = pcall(function() return self:_writeChunk(tile, key) end)
		if not ok then self:_requeueChunk(tile, key) error(result) end
		pixels += result
		writes += 1
		self._nextTile = (tileIndex % #self._tiles) + 1
		if (os.clock() - started) * 1000 >= maxMilliseconds then break end
	end
	return writes > 0
end

function WorldTerritoryRenderer:_flushOneTile()
	return self:_flushFrame()
end

function WorldTerritoryRenderer:GetTileCount(): number return #self._tiles end

function WorldTerritoryRenderer:GetPendingChunkCount(): number
	local count = 0
	for _, tile in self._tiles do count += #tile.pendingChunks - tile.pendingChunkHead + 1 end
	return count
end

function WorldTerritoryRenderer:FlushForTesting()
	while self:_hasPendingChunks() do self:_flushFrame(math.huge, math.huge, math.huge) end
end

function WorldTerritoryRenderer:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	if self._renderConnection then self._renderConnection:Disconnect() end
	self._overlay:Destroy()
	destroyImages(self._editableImages)
end

return table.freeze(WorldTerritoryRenderer)
