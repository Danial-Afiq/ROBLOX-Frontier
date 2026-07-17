local Spec = {}

local function newOwners(values)
	local owners = buffer.create(#values)
	for index, ownerId in values do
		buffer.writeu8(owners, index - 1, ownerId)
	end
	return owners
end

local function readOwners(owners)
	local values = {}
	for index = 0, buffer.len(owners) - 1 do
		table.insert(values, buffer.readu8(owners, index))
	end
	return table.concat(values, ",")
end

function Spec.Run()
	local TerritoryCodec = require(game.ReplicatedStorage.OpenFrontShared.TerritoryCodec)

	do
		local source = newOwners({ 0, 1, 1, 2, 255, 0 })
		local packet = TerritoryCodec.EncodeSnapshot(3, 2, 17, source)
		local decoded, decodeError = TerritoryCodec.DecodeSnapshot(packet)
		assert(decoded ~= nil and decodeError == nil, "a valid snapshot must decode")
		assert(decoded.width == 3 and decoded.height == 2 and decoded.sequence == 17, "snapshot metadata round trip")
		assert(readOwners(decoded.owners) == "0,1,1,2,255,0", "snapshot owner bytes round trip")

		buffer.writeu8(source, 1, 99)
		assert(buffer.readu8(decoded.owners, 1) == 1, "decoded snapshots must own a copy of their payload")
		buffer.writeu8(packet, 24, 88)
		assert(buffer.readu8(decoded.owners, 0) == 0, "decoded snapshots must not alias packet memory")
	end

	do
		local packet = TerritoryCodec.EncodeDelta(10, 2, 18, {
			{ index = 8, ownerId = 3 },
			{ index = 2, ownerId = 4 },
			{ index = 1, ownerId = 4 },
			{ index = 3, ownerId = 4 },
			{ index = 8, ownerId = 9 }, -- last duplicate wins
			{ index = 9, ownerId = 9 },
		})
		local decoded, decodeError = TerritoryCodec.DecodeDelta(packet)
		assert(decoded ~= nil and decodeError == nil, "a valid delta must decode")
		assert(decoded.sequence == 18 and decoded.changeCount == 5, "delta metadata and deduplication")
		assert(#decoded.runs == 2, "adjacent cells with the same owner must be coalesced")
		assert(decoded.runs[1].startIndex == 1 and decoded.runs[1].length == 3 and decoded.runs[1].ownerId == 4, "first sorted run")
		assert(decoded.runs[2].startIndex == 8 and decoded.runs[2].length == 2 and decoded.runs[2].ownerId == 9, "last-write-wins run")
		assert(buffer.len(packet) == 24 + 2 * 7, "delta uses the compact seven-byte run layout")
	end

	do
		local owners = newOwners({ 0, 0, 0, 0, 0, 0 })
		local packet = TerritoryCodec.EncodeDelta(3, 2, 6, {
			{ index = 1, ownerId = 7 },
			{ index = 2, ownerId = 7 },
			{ index = 5, ownerId = 2 },
		})
		local sequence, applyError = TerritoryCodec.ApplyDelta(owners, 3, 2, 5, packet)
		assert(sequence == 6 and applyError == nil, "the next delta sequence must apply")
		assert(readOwners(owners) == "0,7,7,0,0,2", "applying a delta updates only its runs")

		local beforeNoSnapshot = newOwners({ 0, 0, 0, 0, 0, 0 })
		local noSnapshotSequence, noSnapshotError = TerritoryCodec.ApplyDelta(beforeNoSnapshot, 3, 2, nil, packet)
		assert(noSnapshotSequence == nil and noSnapshotError ~= nil, "a client must receive a snapshot before deltas")
		assert(readOwners(beforeNoSnapshot) == "0,0,0,0,0,0", "a pre-snapshot delta must not mutate ownership")

		local beforeRejectedPacket = readOwners(owners)
		local duplicateSequence, duplicateError = TerritoryCodec.ApplyDelta(owners, 3, 2, 6, packet)
		assert(duplicateSequence == nil and duplicateError ~= nil, "duplicate delta sequences must be rejected")
		assert(readOwners(owners) == beforeRejectedPacket, "a rejected duplicate must not mutate ownership")

		local gapPacket = TerritoryCodec.EncodeDelta(3, 2, 9, { { index = 0, ownerId = 8 } })
		local gapSequence, gapError = TerritoryCodec.ApplyDelta(owners, 3, 2, 6, gapPacket)
		assert(gapSequence == nil and gapError ~= nil, "sequence gaps must request resynchronization")
		assert(readOwners(owners) == beforeRejectedPacket, "a sequence gap must not mutate ownership")

		local wrongSizePacket = TerritoryCodec.EncodeDelta(2, 3, 7, { { index = 0, ownerId = 8 } })
		local wrongSizeSequence = TerritoryCodec.ApplyDelta(owners, 3, 2, 6, wrongSizePacket)
		assert(wrongSizeSequence == nil, "dimension-mismatched deltas must be rejected")
		assert(readOwners(owners) == beforeRejectedPacket, "a dimension mismatch must not mutate ownership")
	end

	do
		local valid, validationError = TerritoryCodec.ValidateNextSequence(nil, 120)
		assert(valid and validationError == nil, "a snapshot may establish any initial sequence")
		assert(TerritoryCodec.ValidateNextSequence(120, 121), "the immediate next sequence is valid")
		assert(not TerritoryCodec.ValidateNextSequence(120, 120), "a duplicate sequence is invalid")
		assert(not TerritoryCodec.ValidateNextSequence(120, 122), "a skipped sequence is invalid")
		assert(TerritoryCodec.ValidateNextSequence(0xffffffff, 0), "u32 sequence wrap is valid")
	end

	do
		local malformed = TerritoryCodec.EncodeDelta(4, 1, 1, { { index = 2, ownerId = 3 } })
		buffer.writeu16(malformed, 24 + 4, 3) -- run [2, 4] exceeds the four-cell grid
		local decoded, decodeError = TerritoryCodec.DecodeDelta(malformed)
		assert(decoded == nil and decodeError ~= nil, "out-of-bounds runs must be rejected")

		local short = buffer.create(8)
		assert(TerritoryCodec.DecodeSnapshot(short) == nil, "short packets must be rejected")
		assert(TerritoryCodec.DecodeDelta("not a buffer") == nil, "non-buffer packets must be rejected")
	end

	do
		local changes = table.create(65536)
		for index = 0, 65535 do
			table.insert(changes, { index = index, ownerId = 5 })
		end
		local packet = TerritoryCodec.EncodeDelta(65536, 1, 2, changes)
		local decoded = TerritoryCodec.DecodeDelta(packet)
		assert(decoded and #decoded.runs == 2, "runs longer than u16 must split")
		assert(decoded.runs[1].length == 65535 and decoded.runs[2].length == 1, "u16 run split boundary")
	end

	print("TerritoryCodec specs passed")
	return true
end

return Spec
