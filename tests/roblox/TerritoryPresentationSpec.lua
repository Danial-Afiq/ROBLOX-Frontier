local Spec = {}

function Spec.Run()
	local Presentation = require(game.StarterPlayer.StarterPlayerScripts.TerritoryPresentation)
	local owners = buffer.create(20)
	local revealFrames = {}
	local presentation = Presentation.new({
		MaxCellsPerFrame = 2,
		CatchUpCellsPerFrame = 2,
		CatchUpThreshold = 100,
		ApplyCell = function(index, ownerId)
			local previous = buffer.readu8(owners, index)
			if previous == ownerId then return false end
			buffer.writeu8(owners, index, ownerId)
			return true
		end,
		OnReveal = function(indices) table.insert(revealFrames, table.clone(indices)) end,
	})

	presentation:Queue({
		{ index = 5, ownerId = 1 },
		{ index = 6, ownerId = 1 },
		{ index = 7, ownerId = 1 },
		{ index = 8, ownerId = 1 },
		{ index = 9, ownerId = 1 },
	}, 0.10)
	assert(presentation:Step(0.04) == 2, "a tick is revealed progressively under the frame cap")
	assert(buffer.readu8(owners, 5) == 1 and buffer.readu8(owners, 7) == 0, "only the due prefix is visible")
	assert(presentation:GetPendingCount() == 3, "unrevealed cells remain queued")
	presentation:Step(0.06)
	presentation:Step(0)
	assert(presentation:GetPendingCount() == 0, "later frames finish the authoritative tick")
	for index = 5, 9 do assert(buffer.readu8(owners, index) == 1, "capture order remains complete") end

	presentation:Queue({ { index = 10, ownerId = 1 } }, 0.10)
	presentation:Queue({ { index = 10, ownerId = 2 } }, 0.10)
	presentation:Step(0.10)
	assert(buffer.readu8(owners, 10) == 2, "a newer authoritative transition supersedes stale queued work")

	local packed = buffer.create(10)
	buffer.writeu32(packed, 0, 11)
	buffer.writeu8(packed, 4, 3)
	buffer.writeu32(packed, 5, 12)
	buffer.writeu8(packed, 9, 4)
	local packedOk, packedError = presentation:QueueEncodedTransitions(packed, 0.05, 20)
	assert(packedOk, packedError)
	presentation:Step(0.05)
	assert(buffer.readu8(owners, 11) == 3 and buffer.readu8(owners, 12) == 4,
		"packed transitions reveal without per-cell input tables")
	assert(not presentation:QueueEncodedTransitions(buffer.create(1), 0.1, 20),
		"malformed packed transitions are rejected")
	assert(#revealFrames >= 2, "reveals are delivered in render-sized groups")

	print("TerritoryPresentation specs passed")
	return true
end

return Spec
