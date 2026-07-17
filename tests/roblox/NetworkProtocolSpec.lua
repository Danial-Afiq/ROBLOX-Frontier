local Spec = {}

local function readRecords(encoded)
	local records = {}
	local ok, decodeError = require(game.ReplicatedStorage.OpenFrontShared.NetworkProtocol).DecodeOwnershipRuns(
		encoded,
		function(startIndex, length, ownerId)
			table.insert(records, { startIndex, length, ownerId })
		end
	)
	assert(ok and decodeError == nil, "test run payload must decode")
	return records
end

function Spec.Run()
	local NetworkProtocol = require(game.ReplicatedStorage.OpenFrontShared.NetworkProtocol)

	do
		local owners = { [1] = 2, [2] = 2, [3] = 2, [7] = 4, [8] = 4 }
		local encoded, runCount = NetworkProtocol.EncodeOwnershipRuns(
			{ 8, 2, 1, 3, 7, 2 },
			function(index) return owners[index] or 0 end
		)
		local records = readRecords(encoded)
		assert(runCount == 2 and #records == 2, "deltas deduplicate, sort, and coalesce changed indices")
		assert(records[1][1] == 1 and records[1][2] == 3 and records[1][3] == 2, "first delta run")
		assert(records[2][1] == 7 and records[2][2] == 2 and records[2][3] == 4, "second delta run")
		assert(buffer.len(encoded) == 14, "each run occupies seven bytes")
	end

	do
		local owners = { [1] = 2, [2] = 2, [3] = 2, [7] = 4, [8] = 4 }
		local encoded, count = NetworkProtocol.EncodeOwnershipTransitions(
			{ 8, 2, 1, 3, 7, 2 },
			function(index) return owners[index] or 0 end
		)
		assert(count == 5 and buffer.len(encoded) == 25, "presentation transitions deduplicate without sorting")
		local decoded = {}
		local ok = NetworkProtocol.DecodeOwnershipTransitions(encoded, function(index, ownerId)
			table.insert(decoded, { index, ownerId })
		end, 10)
		assert(ok and decoded[1][1] == 8 and decoded[2][1] == 2, "capture order survives encoding")
		assert(decoded[5][1] == 7 and decoded[5][2] == 4, "transition owner survives encoding")
		assert(not NetworkProtocol.ValidateOwnershipTransitions(buffer.create(1), 10), "partial transitions are rejected")
		local outOfBounds = buffer.create(5)
		buffer.writeu32(outOfBounds, 0, 10)
		assert(not NetworkProtocol.ValidateOwnershipTransitions(outOfBounds, 10), "out-of-bounds transitions are rejected")
	end

	do
		local ownerValues = { 0, 0, 1, 1, 1, 2, 2, 0 }
		local encoded, runCount = NetworkProtocol.EncodeFullOwnershipRuns(#ownerValues, function(index)
			return ownerValues[index + 1]
		end)
		assert(runCount == 4, "full snapshot coalesces owner runs")
		assert(NetworkProtocol.ValidateFullOwnershipRuns(encoded, #ownerValues), "full snapshot covers every cell exactly once")

		local reconstructed = buffer.create(#ownerValues)
		local decoded, decodeError = NetworkProtocol.DecodeOwnershipRuns(encoded, function(startIndex, length, ownerId)
			buffer.fill(reconstructed, startIndex, ownerId, length)
		end, #ownerValues)
		assert(decoded and decodeError == nil, "valid full snapshot decodes")
		for index, expectedOwner in ownerValues do
			assert(buffer.readu8(reconstructed, index - 1) == expectedOwner, "snapshot owner round trip")
		end
	end

	do
		local malformed = buffer.create(14)
		buffer.writeu32(malformed, 0, 1)
		buffer.writeu16(malformed, 4, 2)
		buffer.writeu8(malformed, 6, 5)
		buffer.writeu32(malformed, 7, 2) -- overlaps the preceding [1, 2]
		buffer.writeu16(malformed, 11, 1)
		buffer.writeu8(malformed, 13, 6)

		local callbackCount = 0
		local decoded, decodeError = NetworkProtocol.DecodeOwnershipRuns(malformed, function()
			callbackCount += 1
		end, 10)
		assert(not decoded and decodeError ~= nil, "overlapping network runs are rejected")
		assert(callbackCount == 0, "all records are validated before any mutation callback")

		buffer.writeu32(malformed, 7, 9)
		assert(not NetworkProtocol.ValidateOwnershipRuns(malformed, 9), "out-of-bounds runs are rejected")
		assert(not NetworkProtocol.ValidateOwnershipRuns(buffer.create(1), 10), "partial records are rejected")

		local gap = buffer.create(7)
		buffer.writeu32(gap, 0, 1)
		buffer.writeu16(gap, 4, 4)
		buffer.writeu8(gap, 6, 2)
		assert(NetworkProtocol.ValidateOwnershipRuns(gap, 5), "a partial delta may start after zero")
		assert(not NetworkProtocol.ValidateFullOwnershipRuns(gap, 5), "a full snapshot may not contain a gap")
	end

	do
		assert(NetworkProtocol.ValidateNextSequence(nil, 40), "a snapshot establishes an arbitrary sequence")
		assert(NetworkProtocol.ValidateNextSequence(40, 41), "the immediate next delta is valid")
		assert(not NetworkProtocol.ValidateNextSequence(40, 40), "duplicate deltas are rejected")
		assert(not NetworkProtocol.ValidateNextSequence(40, 42), "sequence gaps are rejected")
		assert(NetworkProtocol.ValidateNextSequence(0xffffffff, 0), "u32 sequence wrap is accepted")
	end

	do
		local source = buffer.create(25)
		for index = 0, 24 do buffer.writeu8(source, index, index) end
		local chunks = NetworkProtocol.SplitBuffer(source, 8)
		assert(#chunks == 4, "snapshot buffers split at the configured size")
		assert(buffer.len(chunks[1]) == 8 and buffer.len(chunks[4]) == 1, "final snapshot chunk uses its exact remainder")
		local reconstructed = buffer.create(25)
		local offset = 0
		for _, chunk in chunks do
			buffer.copy(reconstructed, offset, chunk)
			offset += buffer.len(chunk)
		end
		for index = 0, 24 do assert(buffer.readu8(reconstructed, index) == index, "snapshot chunk ordering") end
	end

	print("NetworkProtocol specs passed")
	return true
end

return Spec
