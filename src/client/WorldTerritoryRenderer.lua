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
local DEFAULT_MAX_RENDER_MILLISECONDS = 2.0
local SPARSE_CHUNK_CELL_LIMIT = 32
local LOD_SCALE = 2
local LOD_ZOOM_THRESHOLD = 1.35
local ATTACKER_COMBAT_STYLE = -1
local DEFENDER_COMBAT_STYLE = -2
local ATTACKER_COMBAT_STYLE_U16 = 0xffff
local DEFENDER_COMBAT_STYLE_U16 = 0xfffe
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
				visibleChunks = {},
				visibleChunkSet = {},
				visibleChunkHead = 1,
				deferredChunks = {},
				deferredChunkSet = {},
				deferredChunkHead = 1,
				dirtyCellsByChunk = {},
				dirtyCellCountByChunk = {},
			})
		end
	end

	local lodWidth, lodHeight = math.ceil(config.Width / LOD_SCALE), math.ceil(config.Height / LOD_SCALE)
	local lodOverlay, lodImage = nil, nil
	local lodOk, lodResult = pcall(function()
		return AssetService:CreateEditableImage({ Size = Vector2.new(lodWidth, lodHeight) })
	end)
	if lodOk and lodResult ~= nil then
		lodImage = lodResult
		local accessOk = pcall(function()
			lodImage:WritePixelsBuffer(Vector2.zero, Vector2.new(1, 1), buffer.create(4))
		end)
		if accessOk then
			table.insert(editableImages, lodImage)
			lodOverlay = Instance.new("Frame")
			lodOverlay.Name = "TerritoryLodOverlay"
			lodOverlay.Size = UDim2.fromScale(1, 1)
			lodOverlay.BackgroundTransparency = 1
			lodOverlay.BorderSizePixel = 0
			lodOverlay.ClipsDescendants = true
			lodOverlay.Active = false
			lodOverlay.Interactable = false
			lodOverlay.ZIndex = 2
			local label = Instance.new("ImageLabel")
			label.Name = "WorldLod"
			label.Size = UDim2.fromScale(1, 1)
			label.BackgroundTransparency = 1
			label.BorderSizePixel = 0
			label.Active = false
			label.Interactable = false
			label.ZIndex = 2
			label.ScaleType = Enum.ScaleType.Stretch
			label.ResampleMode = Enum.ResamplerMode.Pixelated
			label.ImageContent = Content.fromObject(lodImage)
			label.Parent = lodOverlay
		else
			lodImage:Destroy()
			lodImage = nil
		end
	end
	overlay.Parent = config.MapContainer
	if lodOverlay then lodOverlay.Parent = config.MapContainer end
	local self = setmetatable({}, WorldTerritoryRenderer)
	self._width, self._height = config.Width, config.Height
	self._columns, self._rows = columns, rows
	self._balancedWidth, self._balancedHeight = balancedWidth, balancedHeight
	self._tiles, self._editableImages, self._overlay = tiles, editableImages, overlay
	self._lodOverlay = lodOverlay
	self._lod = if lodImage then {
		width = lodWidth,
		height = lodHeight,
		chunkColumns = math.ceil(lodWidth / DIRTY_CHUNK_SIZE),
		editableImage = lodImage,
		ownerBuffer = buffer.create(lodWidth * lodHeight),
		styleBuffer = buffer.create(lodWidth * lodHeight * 2),
		dirtyCellsByChunk = {},
		dirtyCellCountByChunk = {},
		pendingChunks = {},
		pendingChunkSet = {},
		pendingChunkHead = 1,
	} else nil
	self._zoom = 1
	self._useLod = lodImage ~= nil
	self._warmingHighResolution = false
	self._lodInitialized = lodImage == nil
	overlay.Visible = not self._useLod
	if lodOverlay then lodOverlay.Visible = false end
	self._palettes = {}
	self._combatStyles = {}
	self._activeCombatPairs = {}
	self._pairKeysByCell = {}
	self._cellsByPair = {}
	self._getOwnerId = nil
	self._ownerBuffer = nil
	self._styleBuffer = buffer.create(config.Width * config.Height * 2)
	self._scratchBuffers = {}
	self._lodMarkedCells = {}
	self._visibleMinX, self._visibleMinY = 0, 0
	self._visibleMaxX, self._visibleMaxY = config.Width - 1, config.Height - 1
	self._maxPixelsPerFrame = maxPixelsPerFrame
	self._maxWritesPerFrame = maxWritesPerFrame
	self._maxRenderMilliseconds = maxRenderMilliseconds
	self._nextTile = 1
	self._destroyed = false
	self._renderConnection = RunService.RenderStepped:Connect(function()
		if self._useLod then
			self:_flushLodFrame()
			self:_finishLodInitialization()
		else
			local paintedHighResolution = self:_flushFrame()
			if self._warmingHighResolution then self:_finishHighResolutionWarmup() end
			if not self._lodInitialized and self:_hasPendingLodChunks() then
				-- Complete the first coherent overview in the background even while
				-- high-resolution combat is busy. It remains hidden until complete.
				self:_flushLodFrame(4096, 16, 0.35)
				self:_finishLodInitialization()
			elseif not paintedHighResolution and not self._warmingHighResolution and self:_hasPendingLodChunks() then
				-- Keep the overview image warm only when the visible high-resolution
				-- queue has no work. This costs no paint time during an active front.
				self:_flushLodFrame(4096, 16, 0.35)
			end
		end
	end)
	return self
end

function WorldTerritoryRenderer:SetOwnershipBuffer(owners: buffer)
	assert(typeof(owners) == "buffer" and buffer.len(owners) == self._width * self._height, "Ownership buffer size mismatch")
	self._ownerBuffer = owners
	self._lodInitialized = self._lod == nil
	buffer.fill(self._styleBuffer, 0, 0)
	if self._lod then
		buffer.fill(self._lod.ownerBuffer, 0, 0)
		buffer.fill(self._lod.styleBuffer, 0, 0)
	end
	table.clear(self._pairKeysByCell)
	table.clear(self._cellsByPair)
	if self._useLod then
		self._overlay.Visible = false
		if self._lodOverlay then self._lodOverlay.Visible = false end
	else
		self._warmingHighResolution = true
		self._overlay.Visible = false
		if self._lodOverlay then self._lodOverlay.Visible = false end
	end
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

function WorldTerritoryRenderer:_chunkIsVisible(tile, key): boolean
	local localX, localY, width, height = self:_chunkBounds(tile, key)
	local minX, minY = tile.originX + localX, tile.originY + localY
	return minX <= self._visibleMaxX and minX + width - 1 >= self._visibleMinX
		and minY <= self._visibleMaxY and minY + height - 1 >= self._visibleMinY
end

local function appendQueuedChunk(queue, set, key)
	if set[key] then return end
	set[key] = true
	table.insert(queue, key)
end

function WorldTerritoryRenderer:_classifyQueuedChunk(tile, key)
	if self:_chunkIsVisible(tile, key) then
		tile.deferredChunkSet[key] = nil
		appendQueuedChunk(tile.visibleChunks, tile.visibleChunkSet, key)
	else
		tile.visibleChunkSet[key] = nil
		appendQueuedChunk(tile.deferredChunks, tile.deferredChunkSet, key)
	end
end

function WorldTerritoryRenderer:_queueChunkForCell(x, y)
	local tile, localX, localY = self:_tileForCell(x, y)
	local chunkX = math.floor(localX / DIRTY_CHUNK_SIZE)
	local chunkY = math.floor(localY / DIRTY_CHUNK_SIZE)
	local key = chunkY * tile.chunkColumns + chunkX
	local dirty = tile.dirtyCellsByChunk[key]
	if dirty == nil then
		dirty = {}
		tile.dirtyCellsByChunk[key] = dirty
		tile.dirtyCellCountByChunk[key] = 0
	end
	local localIndex = localY * tile.width + localX
	if not dirty[localIndex] then
		dirty[localIndex] = true
		tile.dirtyCellCountByChunk[key] += 1
	end
	if not tile.visibleChunkSet[key] and not tile.deferredChunkSet[key] then
		self:_classifyQueuedChunk(tile, key)
	end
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

local function encodeStyle(style: number): number
	if style == ATTACKER_COMBAT_STYLE then return ATTACKER_COMBAT_STYLE_U16 end
	if style == DEFENDER_COMBAT_STYLE then return DEFENDER_COMBAT_STYLE_U16 end
	return style
end

local function decodeStyle(style: number): number
	if style == ATTACKER_COMBAT_STYLE_U16 then return ATTACKER_COMBAT_STYLE end
	if style == DEFENDER_COMBAT_STYLE_U16 then return DEFENDER_COMBAT_STYLE end
	return style
end

function WorldTerritoryRenderer:_refreshCachedStyle(index): number
	local style = self:_styleForCell(index)
	buffer.writeu16(self._styleBuffer, index * 2, encodeStyle(style))
	return style
end

function WorldTerritoryRenderer:_cachedStyle(index): number
	return decodeStyle(buffer.readu16(self._styleBuffer, index * 2))
end

function WorldTerritoryRenderer:_ownerAt(x: number, y: number): number
	if x < 0 or y < 0 or x >= self._width or y >= self._height then return 0 end
	local index = y * self._width + x
	if self._ownerBuffer then return buffer.readu8(self._ownerBuffer, index) end
	if self._getOwnerId then return self._getOwnerId(x, y) or 0 end
	return 0
end

function WorldTerritoryRenderer:_sampleLodOwnerAt(lodX: number, lodY: number): number
	local sourceX = lodX * LOD_SCALE
	local sourceY = lodY * LOD_SCALE
	local counts = {}
	local centerOwner = 0
	for offsetY = 0, LOD_SCALE - 1 do
		local y = sourceY + offsetY
		if y >= self._height then break end
		for offsetX = 0, LOD_SCALE - 1 do
			local x = sourceX + offsetX
			if x >= self._width then break end
			local ownerId = self:_ownerAt(x, y)
			counts[ownerId] = (counts[ownerId] or 0) + 1
			if x == math.min(sourceX + 1, self._width - 1) and y == math.min(sourceY + 1, self._height - 1) then
				centerOwner = ownerId
			end
		end
	end
	local bestOwner, bestCount = centerOwner, counts[centerOwner] or 0
	for ownerId, count in counts do
		if count > bestCount or (count == bestCount and ownerId == centerOwner) then
			bestOwner, bestCount = ownerId, count
		end
	end
	return bestOwner
end

function WorldTerritoryRenderer:_lodOwnerAt(lodX: number, lodY: number): (number, number)
	local lod = self._lod
	if lod == nil or lodX < 0 or lodY < 0 or lodX >= lod.width or lodY >= lod.height then return 0, 0 end
	local centerX = math.min(lodX * LOD_SCALE + 1, self._width - 1)
	local centerY = math.min(lodY * LOD_SCALE + 1, self._height - 1)
	return buffer.readu8(lod.ownerBuffer, lodY * lod.width + lodX), centerY * self._width + centerX
end

function WorldTerritoryRenderer:_lodStyleForCell(index: number): number
	local lod = self._lod
	if lod == nil then return 0 end
	local x, y = index % lod.width, math.floor(index / lod.width)
	local ownerId, sourceIndex = self:_lodOwnerAt(x, y)
	if ownerId == 0 then return 0 end
	local legacyCombatStyle = self._combatStyles[sourceIndex]
	if legacyCombatStyle ~= nil then return legacyCombatStyle end
	local defenderStyle = nil
	local border = x == 0 or y == 0 or x + 1 == lod.width or y + 1 == lod.height
	local function inspectNeighbor(neighborOwnerId: number)
		if neighborOwnerId == ownerId then return end
		border = border or bordersNeighbor(ownerId, neighborOwnerId)
		local key = ownerPairKey(ownerId, neighborOwnerId)
		local pair = if key then self._activeCombatPairs[key] else nil
		if pair then
			if ownerId == pair.attackerId then
				defenderStyle = ATTACKER_COMBAT_STYLE
			elseif defenderStyle == nil and ownerId == pair.defenderId then
				defenderStyle = DEFENDER_COMBAT_STYLE
			end
		end
	end
	if x > 0 then inspectNeighbor(self:_lodOwnerAt(x - 1, y)) end
	if x + 1 < lod.width then inspectNeighbor(self:_lodOwnerAt(x + 1, y)) end
	if y > 0 then inspectNeighbor(self:_lodOwnerAt(x, y - 1)) end
	if y + 1 < lod.height then inspectNeighbor(self:_lodOwnerAt(x, y + 1)) end
	if defenderStyle ~= nil then return defenderStyle end
	return ownerId * 2 + if border then 1 else 0
end

function WorldTerritoryRenderer:_refreshCachedLodStyle(index: number): number
	local style = self:_lodStyleForCell(index)
	buffer.writeu16(self._lod.styleBuffer, index * 2, encodeStyle(style))
	return style
end

function WorldTerritoryRenderer:_queueLodCell(x: number, y: number)
	local lod = self._lod
	if lod == nil or x < 0 or y < 0 or x >= lod.width or y >= lod.height then return end
	local chunkX, chunkY = math.floor(x / DIRTY_CHUNK_SIZE), math.floor(y / DIRTY_CHUNK_SIZE)
	local key = chunkY * lod.chunkColumns + chunkX
	local dirty = lod.dirtyCellsByChunk[key]
	if dirty == nil then
		dirty = {}
		lod.dirtyCellsByChunk[key] = dirty
		lod.dirtyCellCountByChunk[key] = 0
	end
	local index = y * lod.width + x
	buffer.writeu8(lod.ownerBuffer, index, self:_sampleLodOwnerAt(x, y))
	if not dirty[index] then
		dirty[index] = true
		lod.dirtyCellCountByChunk[key] += 1
	end
	appendQueuedChunk(lod.pendingChunks, lod.pendingChunkSet, key)
end

function WorldTerritoryRenderer:_markLodCellsForSourceCell(marked, x: number, y: number)
	local lod = self._lod
	if lod == nil then return end
	local lodX, lodY = math.floor(x / LOD_SCALE), math.floor(y / LOD_SCALE)
	local function mark(candidateX: number, candidateY: number)
		if candidateX >= 0 and candidateY >= 0 and candidateX < lod.width and candidateY < lod.height then
			marked[candidateY * lod.width + candidateX] = true
		end
	end
	mark(lodX, lodY)
	mark(lodX - 1, lodY)
	mark(lodX + 1, lodY)
	mark(lodX, lodY - 1)
	mark(lodX, lodY + 1)
end

function WorldTerritoryRenderer:_queueMarkedLodCells(marked)
	if self._lod == nil then return end
	for index in marked do self:_queueLodCell(index % self._lod.width, math.floor(index / self._lod.width)) end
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
	local lodAffected = self._lodMarkedCells
	table.clear(lodAffected)
	for index in affected do
		self:_refreshPairMembership(index)
		local x, y = index % self._width, math.floor(index / self._width)
		self:_queueChunkForCell(x, y)
		self:_markLodCellsForSourceCell(lodAffected, x, y)
	end
	self:_queueMarkedLodCells(lodAffected)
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
	local lodAffected = self._lodMarkedCells
	table.clear(lodAffected)
	for key in changedPairs do
		local cells = self._cellsByPair[key]
		if cells then
			for index in cells do
				local x, y = index % self._width, math.floor(index / self._width)
				self:_queueChunkForCell(x, y)
				self:_markLodCellsForSourceCell(lodAffected, x, y)
			end
		end
	end
	self:_queueMarkedLodCells(lodAffected)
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
	local lodAffected = self._lodMarkedCells
	table.clear(lodAffected)
	for index in affected do
		local x, y = index % self._width, math.floor(index / self._width)
		self:_queueChunkForCell(x, y)
		self:_markLodCellsForSourceCell(lodAffected, x, y)
	end
	self:_queueMarkedLodCells(lodAffected)
end

function WorldTerritoryRenderer:_chunkBounds(tile, key)
	local chunkX = key % tile.chunkColumns
	local chunkY = math.floor(key / tile.chunkColumns)
	local x = chunkX * DIRTY_CHUNK_SIZE
	local y = chunkY * DIRTY_CHUNK_SIZE
	return x, y, math.min(DIRTY_CHUNK_SIZE, tile.width - x), math.min(DIRTY_CHUNK_SIZE, tile.height - y)
end

function WorldTerritoryRenderer:_scratchBuffer(byteLength: number): buffer
	local scratch = self._scratchBuffers[byteLength]
	if scratch == nil then
		scratch = buffer.create(byteLength)
		self._scratchBuffers[byteLength] = scratch
	end
	return scratch
end

local function writeRgba(pixels: buffer, offset: number, rgba)
	buffer.writeu8(pixels, offset, rgba[1])
	buffer.writeu8(pixels, offset + 1, rgba[2])
	buffer.writeu8(pixels, offset + 2, rgba[3])
	buffer.writeu8(pixels, offset + 3, rgba[4])
end

function WorldTerritoryRenderer:_prepareChunkWork(tile, key)
	local dirty = tile.dirtyCellsByChunk[key]
	local count = tile.dirtyCellCountByChunk[key] or 0
	if dirty == nil or count == 0 then return "none", 0, 0 end
	if count > SPARSE_CHUNK_CELL_LIMIT then
		local _, _, width, height = self:_chunkBounds(tile, key)
		return "full", width * height, 1
	end
	local sorted = self._sortedDirtyCells
	if sorted == nil then sorted = {} self._sortedDirtyCells = sorted else table.clear(sorted) end
	for localIndex in dirty do table.insert(sorted, localIndex) end
	table.sort(sorted)
	local runs = 0
	local previous = nil
	for _, localIndex in sorted do
		if previous == nil or localIndex ~= previous + 1
			or math.floor(localIndex / tile.width) ~= math.floor(previous / tile.width)
		then
			runs += 1
		end
		previous = localIndex
	end
	if runs > 8 then
		local _, _, width, height = self:_chunkBounds(tile, key)
		return "full", width * height, 1
	end
	return "sparse", count, runs
end

function WorldTerritoryRenderer:_writeSparseChunk(tile, key): (number, number)
	local sorted = self._sortedDirtyCells
	self:_prepareChunkWork(tile, key)
	local pixelsWritten, writes = 0, 0
	local ordinal = 1
	while ordinal <= #sorted do
		local first = sorted[ordinal]
		local row = math.floor(first / tile.width)
		local startX = first % tile.width
		local last = first
		while ordinal + 1 <= #sorted do
			local candidate = sorted[ordinal + 1]
			if candidate ~= last + 1 or math.floor(candidate / tile.width) ~= row then break end
			ordinal += 1
			last = candidate
		end
		local length = last - first + 1
		local pixels = self:_scratchBuffer(length * 4)
		for offsetX = 0, length - 1 do
			local localIndex = first + offsetX
			local globalIndex = (tile.originY + row) * self._width + tile.originX + localIndex % tile.width
			writeRgba(pixels, offsetX * 4, self:_rgbaForStyle(self:_refreshCachedStyle(globalIndex)))
		end
		tile.editableImage:WritePixelsBuffer(Vector2.new(startX, row), Vector2.new(length, 1), pixels)
		pixelsWritten += length
		writes += 1
		ordinal += 1
	end
	return pixelsWritten, writes
end

function WorldTerritoryRenderer:_writeFullChunk(tile, key): (number, number)
	local localX, localY, width, height = self:_chunkBounds(tile, key)
	local pixels = self:_scratchBuffer(width * height * 4)
	local dirty = tile.dirtyCellsByChunk[key]
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local tileLocalIndex = (localY + y) * tile.width + localX + x
			local globalIndex = (tile.originY + localY + y) * self._width + tile.originX + localX + x
			local style = if dirty and dirty[tileLocalIndex]
				then self:_refreshCachedStyle(globalIndex)
				else self:_cachedStyle(globalIndex)
			writeRgba(pixels, (y * width + x) * 4, self:_rgbaForStyle(style))
		end
	end
	tile.editableImage:WritePixelsBuffer(Vector2.new(localX, localY), Vector2.new(width, height), pixels)
	return width * height, 1
end

function WorldTerritoryRenderer:_writeChunk(tile, key, mode): (number, number)
	local pixels, writes
	if mode == "sparse" then
		pixels, writes = self:_writeSparseChunk(tile, key)
	else
		pixels, writes = self:_writeFullChunk(tile, key)
	end
	tile.dirtyCellsByChunk[key] = nil
	tile.dirtyCellCountByChunk[key] = nil
	return pixels, writes
end

local function compactQueue(tile, kind)
	local queueKey, headKey = kind .. "Chunks", kind .. "ChunkHead"
	local queue, head = tile[queueKey], tile[headKey]
	if head > #queue then
		table.clear(queue)
		tile[headKey] = 1
	elseif head > 1024 and head > #queue / 2 then
		local compacted = table.create(#queue - head + 1)
		for position = head, #queue do table.insert(compacted, queue[position]) end
		tile[queueKey] = compacted
		tile[headKey] = 1
	end
end

local function popQueuedChunk(tile, kind)
	local queueKey, setKey, headKey = kind .. "Chunks", kind .. "ChunkSet", kind .. "ChunkHead"
	local queue, set = tile[queueKey], tile[setKey]
	while tile[headKey] <= #queue do
		local key = queue[tile[headKey]]
		tile[headKey] += 1
		if set[key] then
			set[key] = nil
			compactQueue(tile, kind)
			return key
		end
	end
	compactQueue(tile, kind)
	return nil
end

function WorldTerritoryRenderer:_lodChunkBounds(key: number): (number, number, number, number)
	local lod = self._lod
	local chunkX = key % lod.chunkColumns
	local chunkY = math.floor(key / lod.chunkColumns)
	local x, y = chunkX * DIRTY_CHUNK_SIZE, chunkY * DIRTY_CHUNK_SIZE
	return x, y, math.min(DIRTY_CHUNK_SIZE, lod.width - x), math.min(DIRTY_CHUNK_SIZE, lod.height - y)
end

function WorldTerritoryRenderer:_writeLodChunk(key: number): (number, number)
	local lod = self._lod
	local localX, localY, width, height = self:_lodChunkBounds(key)
	local pixels = self:_scratchBuffer(width * height * 4)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local index = (localY + y) * lod.width + localX + x
			writeRgba(pixels, (y * width + x) * 4, self:_rgbaForStyle(self:_refreshCachedLodStyle(index)))
		end
	end
	lod.editableImage:WritePixelsBuffer(Vector2.new(localX, localY), Vector2.new(width, height), pixels)
	lod.dirtyCellsByChunk[key] = nil
	lod.dirtyCellCountByChunk[key] = nil
	return width * height, 1
end

function WorldTerritoryRenderer:_hasPendingLodChunks(): boolean
	return self._lod ~= nil and next(self._lod.pendingChunkSet) ~= nil
end

function WorldTerritoryRenderer:_finishLodInitialization(): boolean
	if self._lodInitialized or self:_hasPendingLodChunks() then return false end
	self._lodInitialized = true
	if self._useLod then
		self._warmingHighResolution = false
		self._overlay.Visible = false
		if self._lodOverlay then self._lodOverlay.Visible = true end
	end
	return true
end

function WorldTerritoryRenderer:_flushLodFrame(maxPixels, maxWrites, maxMilliseconds)
	if self._destroyed or self._lod == nil then return false end
	maxPixels = maxPixels or self._maxPixelsPerFrame
	maxWrites = maxWrites or self._maxWritesPerFrame
	maxMilliseconds = maxMilliseconds or self._maxRenderMilliseconds
	local started = os.clock()
	local pixels, writes = 0, 0
	while writes < maxWrites do
		local key = popQueuedChunk(self._lod, "pending")
		if key == nil then break end
		local _, _, width, height = self:_lodChunkBounds(key)
		local estimatedPixels = width * height
		if pixels > 0 and pixels + estimatedPixels > maxPixels then
			appendQueuedChunk(self._lod.pendingChunks, self._lod.pendingChunkSet, key)
			break
		end
		local ok, writtenPixels, writtenRuns = pcall(function() return self:_writeLodChunk(key) end)
		if not ok then
			appendQueuedChunk(self._lod.pendingChunks, self._lod.pendingChunkSet, key)
			error(writtenPixels)
		end
		pixels += writtenPixels
		writes += writtenRuns
		if (os.clock() - started) * 1000 >= maxMilliseconds then break end
	end
	return writes > 0
end

function WorldTerritoryRenderer:_popChunk(tile, includeDeferred: boolean?)
	return popQueuedChunk(tile, "visible") or if includeDeferred then popQueuedChunk(tile, "deferred") else nil
end

function WorldTerritoryRenderer:_requeueChunk(tile, key)
	self:_classifyQueuedChunk(tile, key)
end

function WorldTerritoryRenderer:_hasPendingChunks(includeDeferred: boolean?): boolean
	for _, tile in self._tiles do
		if next(tile.visibleChunkSet) ~= nil or (includeDeferred and next(tile.deferredChunkSet) ~= nil) then return true end
	end
	return false
end

function WorldTerritoryRenderer:_finishHighResolutionWarmup(): boolean
	if not self._warmingHighResolution or self:_hasPendingChunks(false) then return false end
	self._warmingHighResolution = false
	self._overlay.Visible = true
	if self._lodOverlay then self._lodOverlay.Visible = false end
	return true
end

function WorldTerritoryRenderer:SetVisibleRegion(minX: number, minY: number, maxX: number, maxY: number)
	if self._destroyed then return end
	self._visibleMinX = math.clamp(math.floor(minX), 0, self._width - 1)
	self._visibleMinY = math.clamp(math.floor(minY), 0, self._height - 1)
	self._visibleMaxX = math.clamp(math.ceil(maxX), self._visibleMinX, self._width - 1)
	self._visibleMaxY = math.clamp(math.ceil(maxY), self._visibleMinY, self._height - 1)
	for _, tile in self._tiles do
		for key in tile.dirtyCellsByChunk do self:_classifyQueuedChunk(tile, key) end
	end
end

function WorldTerritoryRenderer:SetZoom(zoom: number)
	if self._destroyed then return end
	assert(type(zoom) == "number" and zoom > 0, "zoom must be positive")
	self._zoom = zoom
	self._useLod = self._lod ~= nil and zoom <= LOD_ZOOM_THRESHOLD
	if self._useLod then
		self._warmingHighResolution = false
		if self._lodInitialized then
			self._overlay.Visible = false
			if self._lodOverlay then self._lodOverlay.Visible = true end
		else
			-- Keep the previous high-resolution image (or the base map on first
			-- load) until every initial LOD chunk has been painted. Exposing an
			-- incomplete LOD produces visible 32x32-source-pixel rectangles.
			if self._lodOverlay then self._lodOverlay.Visible = false end
		end
	else
		self._warmingHighResolution = self._lod ~= nil and self:_hasPendingChunks(false)
		self._overlay.Visible = not self._warmingHighResolution
		if self._lodOverlay then
			self._lodOverlay.Visible = self._warmingHighResolution and self._lodInitialized
		end
	end
end

function WorldTerritoryRenderer:_flushFrame(maxPixels, maxWrites, maxMilliseconds, includeDeferred: boolean?)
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
			key = self:_popChunk(candidate, includeDeferred)
			if key ~= nil then tileIndex = candidateIndex break end
		end
		if tileIndex == nil then break end
		local tile = self._tiles[tileIndex]
		local mode, estimatedPixels, estimatedWrites = self:_prepareChunkWork(tile, key)
		if mode == "none" then continue end
		if pixels > 0 and (pixels + estimatedPixels > maxPixels or writes + estimatedWrites > maxWrites) then
			self:_requeueChunk(tile, key)
			break
		end
		local ok, writtenPixels, writtenRuns = pcall(function() return self:_writeChunk(tile, key, mode) end)
		if not ok then self:_requeueChunk(tile, key) error(writtenPixels) end
		pixels += writtenPixels
		writes += writtenRuns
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
	if self._useLod and self._lod then
		for _ in self._lod.dirtyCellsByChunk do count += 1 end
	else
		for _, tile in self._tiles do for _ in tile.visibleChunkSet do count += 1 end end
	end
	return count
end

function WorldTerritoryRenderer:GetDeferredChunkCount(): number
	local count = 0
	for _, tile in self._tiles do for _ in tile.deferredChunkSet do count += 1 end end
	return count
end

function WorldTerritoryRenderer:FlushForTesting()
	while self:_hasPendingChunks(true) do self:_flushFrame(math.huge, math.huge, math.huge, true) end
	while self:_hasPendingLodChunks() do self:_flushLodFrame(math.huge, math.huge, math.huge) end
	self:_finishLodInitialization()
	self:_finishHighResolutionWarmup()
end

function WorldTerritoryRenderer:Destroy()
	if self._destroyed then return end
	self._destroyed = true
	if self._renderConnection then self._renderConnection:Disconnect() end
	self._overlay:Destroy()
	if self._lodOverlay then self._lodOverlay:Destroy() end
	destroyImages(self._editableImages)
end

return table.freeze(WorldTerritoryRenderer)
