local Spec = {}

function Spec.Run()
	local Renderer = require(game.StarterPlayer.StarterPlayerScripts.TerritoryRenderer)
	local width, height = 1772, 10
	local container = Instance.new("Frame")
	container.Name = "RendererSpecContainer"
	container.Size = UDim2.fromOffset(width, height)

	local renderer, createError = Renderer.new({
		MapContainer = container,
		Width = width,
		Height = height,
		Color = Color3.fromRGB(230, 70, 90),
		Alpha = 165,
	})
	assert(renderer ~= nil, createError)

	local requestedCoordinates = {
		Vector2.new(0, 0),
		Vector2.new(3, 0),
		Vector2.new(12, 2),
		Vector2.new(885, 4),
		Vector2.new(886, 4),
		Vector2.new(1000, 7),
		Vector2.new(1771, 9),
	}
	local expected = {}
	local indices = {}
	for _, coordinate in requestedCoordinates do
		local index = coordinate.Y * width + coordinate.X
		expected[index] = true
		table.insert(indices, index)
	end

	renderer:QueueOwned(indices)
	renderer:FlushForTesting()
	assert(renderer:GetTileCount() == 2, "world-width renderer must use two tiles")

	local painted = {}
	for _, tile in renderer._tiles do
		local pixels = tile.editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(tile.width, tile.height))
		for localY = 0, tile.height - 1 do
			for localX = 0, tile.width - 1 do
				local localIndex = localY * tile.width + localX
				if buffer.readu8(pixels, localIndex * 4 + 3) > 0 then
					local globalX = tile.originX + localX
					local globalY = tile.originY + localY
					painted[globalY * width + globalX] = true
				end
			end
		end
	end

	local paintedCount = 0
	for index in painted do
		paintedCount += 1
		assert(expected[index], "renderer painted an unrequested cell")
	end
	assert(paintedCount == #indices, "renderer must paint exactly the requested sparse cells")
	for index in expected do assert(painted[index], "renderer omitted a requested cell") end

	local overlay = container.TerritoryOverlay
	assert(overlay.Tile001.ResampleMode == Enum.ResamplerMode.Pixelated)
	assert(overlay.Tile002.ResampleMode == Enum.ResamplerMode.Pixelated)
	assert(overlay.Tile001.Size == UDim2.fromScale(0.5, 1))
	assert(overlay.Tile002.Position == UDim2.fromScale(0.5, 0))
	assert(overlay.Tile002.Size == UDim2.fromScale(0.5, 1))

	renderer:Destroy()
	container:Destroy()

	local Simulation = require(game.StarterPlayer.StarterPlayerScripts.TerritorySimulation)
	local simulationWidth, simulationHeight = 41, 41
	local simulation = Simulation.new({
		Width = simulationWidth,
		Height = simulationHeight,
		SpawnX = 20,
		SpawnY = 20,
		Seed = 9876,
		EnableDiagnostics = true,
		GetTerrainType = function() return 1 end,
		GetLandComponentId = function() return 1 end,
	})
	simulation:ClaimSpawn()
	simulation:StartOrReinforceAttack(0, 0)
	for _ = 1, 5 do simulation:Step() end
	local diagnostics = simulation:GetDiagnostics()

	local simulationContainer = Instance.new("Frame")
	local simulationRenderer, simulationRendererError = Renderer.new({
		MapContainer = simulationContainer,
		Width = simulationWidth,
		Height = simulationHeight,
		Color = Color3.fromRGB(40, 180, 220),
		Alpha = 165,
		BorderColor = Color3.fromRGB(12, 54, 66),
		BorderAlpha = 225,
	})
	assert(simulationRenderer ~= nil, simulationRendererError)
	simulationRenderer:QueueOwned(diagnostics.claimedIndices, function(x, y)
		return simulation:GetState(x, y) == 2
	end)
	simulationRenderer:FlushForTesting()
	local simulationTile = simulationRenderer._tiles[1]
	local simulationPixels = simulationTile.editableImage:ReadPixelsBuffer(
		Vector2.zero,
		Vector2.new(simulationWidth, simulationHeight)
	)
	local simulationPainted = 0
	for index = 0, simulationWidth * simulationHeight - 1 do
		local isPainted = buffer.readu8(simulationPixels, index * 4 + 3) > 0
		local x, y = index % simulationWidth, math.floor(index / simulationWidth)
		local isOwned = simulation:GetState(x, y) == 2
		assert(isPainted == isOwned, "renderer pixels must exactly match simulation ownership")
		if isPainted then
			simulationPainted += 1
			local isBorder = x == 0 or y == 0 or x + 1 == simulationWidth or y + 1 == simulationHeight
			if not isBorder then
				isBorder = simulation:GetState(x - 1, y) ~= 2
					or simulation:GetState(x + 1, y) ~= 2
					or simulation:GetState(x, y - 1) ~= 2
					or simulation:GetState(x, y + 1) ~= 2
			end
			assert(buffer.readu8(simulationPixels, index * 4) == (if isBorder then 12 else 40), "border color must match ownership edge")
			assert(buffer.readu8(simulationPixels, index * 4 + 3) == (if isBorder then 225 else 165), "border alpha must match ownership edge")
		end
	end
	assert(simulationPainted == simulation:GetOwnedCount())
	simulationRenderer:Destroy()
	simulationContainer:Destroy()

	local transitionContainer = Instance.new("Frame")
	local transitionRenderer = assert(Renderer.new({
		MapContainer = transitionContainer,
		Width = 3,
		Height = 3,
		Color = Color3.fromRGB(200, 100, 50),
		Alpha = 165,
		BorderColor = Color3.fromRGB(60, 30, 15),
		BorderAlpha = 225,
	}))
	local owned = { [4] = true }
	local function isOwnedAt(x, y) return owned[y * 3 + x] == true end
	transitionRenderer:QueueOwned({ 4 }, isOwnedAt)
	transitionRenderer:FlushForTesting()
	local transitionTile = transitionRenderer._tiles[1]
	local firstPixels = transitionTile.editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(3, 3))
	assert(buffer.readu8(firstPixels, 4 * 4) == 60, "isolated territory cell must use border color")
	for _, index in { 1, 3, 5, 7 } do owned[index] = true end
	transitionRenderer:QueueOwned({ 1, 3, 5, 7 }, isOwnedAt)
	transitionRenderer:FlushForTesting()
	local secondPixels = transitionTile.editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(3, 3))
	assert(buffer.readu8(secondPixels, 4 * 4) == 200, "former border cell must return to fill color")
	transitionRenderer:Destroy()
	transitionContainer:Destroy()

	local WorldRenderer = require(game.StarterPlayer.StarterPlayerScripts.WorldTerritoryRenderer)
	local seamContainer = Instance.new("Frame")
	local seamRenderer = assert(WorldRenderer.new({ MapContainer = seamContainer, Width = 6, Height = 3 }))
	seamRenderer:RegisterOwner(1, Color3.fromRGB(20, 120, 220), 165, Color3.fromRGB(5, 30, 60), 225)
	seamRenderer:RegisterOwner(2, Color3.fromRGB(220, 100, 70), 165, Color3.fromRGB(60, 20, 10), 225)
	local seamOwners, seamIndices = {}, {}
	for index = 0, 17 do
		seamOwners[index] = if index % 6 < 3 then 1 else 2
		table.insert(seamIndices, index)
	end
	local function seamOwnerAt(x, y) return seamOwners[y * 6 + x] or 0 end
	seamRenderer:QueueClaims(seamIndices, seamOwnerAt)
	seamRenderer:FlushForTesting()
	local seamPixels = seamRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(6, 3))
	local leftEdgeOffset = (1 * 6 + 2) * 4
	local rightEdgeOffset = (1 * 6 + 3) * 4
	assert(buffer.readu8(seamPixels, leftEdgeOffset) == 20, "lower owner side of a shared seam keeps its fill color")
	assert(buffer.readu8(seamPixels, rightEdgeOffset) == 60, "higher owner side paints the single-pixel shared seam")
	seamRenderer:Destroy()
	seamContainer:Destroy()

	local combatContainer = Instance.new("Frame")
	local combatRenderer = assert(WorldRenderer.new({ MapContainer = combatContainer, Width = 3, Height = 1 }))
	combatRenderer:RegisterOwner(1, Color3.fromRGB(20, 120, 220), 165, Color3.fromRGB(5, 30, 60), 225)
	combatRenderer:RegisterOwner(2, Color3.fromRGB(220, 100, 70), 165, Color3.fromRGB(60, 20, 10), 225)
	local combatOwners = { [0] = 1, [1] = 2, [2] = 2 }
	local combatOwnerBuffer = buffer.create(3)
	for index = 0, 2 do buffer.writeu8(combatOwnerBuffer, index, combatOwners[index]) end
	local function combatOwnerAt(x, y) return combatOwners[y * 3 + x] or 0 end
	combatRenderer:SetOwnershipBuffer(combatOwnerBuffer)
	combatRenderer:QueueClaims({ 0, 1, 2 }, combatOwnerAt)
	combatRenderer:UpdateCombatPairs({ { attackerId = 1, defenderId = 2 } }, combatOwnerAt)
	combatRenderer:FlushForTesting()
	local combatPixels = combatRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(3, 1))
	assert(buffer.readu8(combatPixels, 0) == 176, "attacker border uses muted red")
	assert(buffer.readu8(combatPixels, 1) == 42 and buffer.readu8(combatPixels, 2) == 47, "attacker red is not pink")
	assert(buffer.readu8(combatPixels, 3) == 225, "attacker border remains clearly visible")
	assert(buffer.readu8(combatPixels, 4) == 112, "defender border uses dull red")
	assert(buffer.readu8(combatPixels, 7) == 72, "defender border is strongly translucent")
	combatOwners[1] = 1
	buffer.writeu8(combatOwnerBuffer, 1, 1)
	-- The active owner pair stays stable while ownership moves. Incremental
	-- membership derives the new two-sided combat edge without a server pixel list.
	combatRenderer:QueueClaims({ 1 }, combatOwnerAt)
	combatRenderer:FlushForTesting()
	local capturedPixels = combatRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(3, 1))
	assert(buffer.readu8(capturedPixels, 4) == 176, "ownership presentation preserves the current attacker combat border")
	assert(buffer.readu8(capturedPixels, 8) == 112, "ownership presentation preserves the current defender combat border")
	combatRenderer:UpdateCombatPairs({}, combatOwnerAt)
	combatRenderer:FlushForTesting()
	local restoredPixels = combatRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(3, 1))
	assert(buffer.readu8(restoredPixels, 0) ~= 255 and buffer.readu8(restoredPixels, 4) ~= 255, "finished combat restores ownership borders")
	combatRenderer:Destroy()
	combatContainer:Destroy()

	-- Rendering is atomic at the 16x16 dirty-chunk level. A frame may defer
	-- complete chunks, but it must never expose a partially painted row.
	local budgetContainer = Instance.new("Frame")
	local budgetRenderer = assert(WorldRenderer.new({
		MapContainer = budgetContainer,
		Width = 65,
		Height = 1,
		MaxPixelsPerFrame = 32,
		MaxRunsPerFrame = 1,
		MaxRenderMilliseconds = 1000,
	}))
	budgetRenderer:RegisterOwner(1, Color3.fromRGB(20, 120, 220), 165, Color3.fromRGB(5, 30, 60), 225)
	budgetRenderer:RegisterOwner(2, Color3.fromRGB(220, 100, 70), 165, Color3.fromRGB(60, 20, 10), 225)
	local budgetOwners = {}
	local budgetIndices = {}
	for index = 0, 64 do
		budgetOwners[index] = 1
		table.insert(budgetIndices, index)
	end
	local function budgetOwnerAt(x, y) return budgetOwners[y * 65 + x] or 0 end
	budgetRenderer:QueueClaims(budgetIndices, budgetOwnerAt)
	budgetRenderer:_flushOneTile()
	local firstBudgetPixels = budgetRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(65, 1))
	local firstFramePainted = 0
	for index = 0, 64 do
		if buffer.readu8(firstBudgetPixels, index * 4 + 3) > 0 then firstFramePainted += 1 end
	end
	assert(firstFramePainted == 16, "one frame renders exactly one complete dirty chunk")

	budgetOwners[64] = 2
	budgetRenderer:QueueClaims({ 64 }, budgetOwnerAt)
	budgetRenderer:FlushForTesting()
	local finalBudgetPixels = budgetRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(65, 1))
	for index = 0, 64 do
		assert(buffer.readu8(finalBudgetPixels, index * 4 + 3) > 0, "budgeted renderer lost a queued pixel")
	end
	assert(buffer.readu8(finalBudgetPixels, 64 * 4) == 60, "dirty chunks must render the latest owner style")
	budgetRenderer:Destroy()
	budgetContainer:Destroy()

	-- High-resolution work outside the viewport stays queued until the camera
	-- reaches it. This prevents off-screen wars from consuming the local paint
	-- budget while preserving the authoritative ownership state.
	local viewportContainer = Instance.new("Frame")
	local viewportRenderer = assert(WorldRenderer.new({
		MapContainer = viewportContainer,
		Width = 64,
		Height = 16,
		MaxPixelsPerFrame = 4096,
		MaxRunsPerFrame = 64,
		MaxRenderMilliseconds = 1000,
	}))
	viewportRenderer:RegisterOwner(1, Color3.fromRGB(40, 180, 220), 165, Color3.fromRGB(12, 54, 66), 225)
	local viewportOwners = buffer.create(64 * 16)
	buffer.writeu8(viewportOwners, 8 * 64 + 2, 1)
	buffer.writeu8(viewportOwners, 8 * 64 + 50, 1)
	viewportRenderer:SetOwnershipBuffer(viewportOwners)
	viewportRenderer:SetZoom(2)
	viewportRenderer:SetVisibleRegion(0, 0, 15, 15)
	viewportRenderer:QueueClaims({ 8 * 64 + 2, 8 * 64 + 50 }, function(x, y)
		return buffer.readu8(viewportOwners, y * 64 + x)
	end)
	viewportRenderer:_flushOneTile()
	local viewportPixels = viewportRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(64, 16))
	assert(buffer.readu8(viewportPixels, (8 * 64 + 2) * 4 + 3) > 0, "visible dirty territory paints immediately")
	assert(buffer.readu8(viewportPixels, (8 * 64 + 50) * 4 + 3) == 0, "off-screen dirty territory remains deferred")
	assert(viewportRenderer:GetDeferredChunkCount() > 0, "off-screen work remains represented in the deferred queue")
	viewportRenderer:SetVisibleRegion(48, 0, 63, 15)
	viewportRenderer:_flushOneTile()
	viewportPixels = viewportRenderer._tiles[1].editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(64, 16))
	assert(buffer.readu8(viewportPixels, (8 * 64 + 50) * 4 + 3) > 0, "panning promotes deferred chunks to visible priority")
	assert(viewportRenderer:_scratchBuffer(64) == viewportRenderer:_scratchBuffer(64), "temporary pixel buffers are reused")
	viewportRenderer:Destroy()
	viewportContainer:Destroy()

	-- Overview zoom uses the two-times downsampled image. Zooming in swaps to
	-- the full-resolution viewport renderer without changing ownership data.
	local lodContainer = Instance.new("Frame")
	local lodRenderer = assert(WorldRenderer.new({ MapContainer = lodContainer, Width = 8, Height = 4 }))
	lodRenderer:RegisterOwner(1, Color3.fromRGB(100, 210, 120), 165, Color3.fromRGB(20, 70, 30), 225)
	local lodOwners, lodIndices = buffer.create(8 * 4), {}
	for index = 0, 8 * 4 - 1 do
		buffer.writeu8(lodOwners, index, 1)
		table.insert(lodIndices, index)
	end
	lodRenderer:SetOwnershipBuffer(lodOwners)
	lodRenderer:QueueClaims(lodIndices, function(x, y) return buffer.readu8(lodOwners, y * 8 + x) end)
	assert(lodRenderer._lod ~= nil, "overview LOD image is created")
	assert(not lodRenderer._lodOverlay.Visible and not lodRenderer._overlay.Visible, "incomplete LOD stays hidden")
	lodRenderer:FlushForTesting()
	assert(lodRenderer._lodOverlay.Visible and not lodRenderer._overlay.Visible, "completed overview selects the LOD overlay")
	local lodPixels = lodRenderer._lod.editableImage:ReadPixelsBuffer(Vector2.zero, Vector2.new(4, 2))
	assert(buffer.readu8(lodPixels, 3) > 0, "LOD renderer paints authoritative ownership")
	buffer.writeu8(lodOwners, 0, 0)
	lodRenderer:QueueClaims({ 0 }, function(x, y) return buffer.readu8(lodOwners, y * 8 + x) end)
	lodRenderer:SetZoom(2)
	assert(lodRenderer._lodOverlay.Visible and not lodRenderer._overlay.Visible, "LOD remains visible while high resolution warms")
	lodRenderer:FlushForTesting()
	assert(not lodRenderer._lodOverlay.Visible and lodRenderer._overlay.Visible, "zooming in swaps after high-resolution warmup")
	lodRenderer:Destroy()
	lodContainer:Destroy()
	print("Milestone 3 TerritoryRenderer specs passed")
	return true
end

return Spec
