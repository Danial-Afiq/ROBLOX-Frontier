local Spec = {}

function Spec.Run()
	local TerritoryWorld = require(game.ServerScriptService.OpenFrontServer.TerritoryWorld)
	local world = TerritoryWorld.new(5, 4)
	world:SetCurrentTick(7)

	assert(world:GetOwnerId(0, 0) == 0, "new cells must be neutral")
	assert(world:GetOwnerId(-1, 0) == nil and world:GetOwnerId(5, 0) == nil, "invalid coordinates return nil")
	assert(world:TryClaim(1, 2, 1), "first owner must claim neutral land")
	assert(not world:TryClaim(2, 2, 1), "another owner must not overwrite a claim")
	assert(world:GetOwnerId(2, 1) == 1, "owner ID must remain stable")
	assert(world:GetOwnerIdByIndex(7) == 1, "row-major owner lookup")
	assert(world:GetOwnedCount(1) == 1 and world:GetOwnedCount(2) == 0, "owner counts")
	assert(world:GetLastTileChangeTick(1) == 7, "claims record the authoritative change tick")
	assert(world:GetBorderCount(1) == 1 and world:GetBorderSet(1)[7], "isolated claims enter the maintained border set")
	assert(not world:TryTransfer(2, 1, 2, 1), "transfer requires the expected current owner")
	assert(world:TryTransfer(1, 2, 2, 1), "an exact-owner transfer must succeed")
	assert(world:GetOwnerId(2, 1) == 2, "transfer updates the owner byte")
	assert(world:GetOwnedCount(1) == 0 and world:GetOwnedCount(2) == 1, "transfer updates both owner counts")
	assert(world:GetLastTileChangeTick(1) == 7 and world:GetLastTileChangeTick(2) == 7,
		"transfers dirty both previous and new owners")
	assert(not world:IsNeutral(2, 1) and world:IsNeutral(3, 1), "neutral lookup")

	local bulk = TerritoryWorld.new(6, 4)
	bulk:SetCurrentTick(11)
	local component = {}
	for y = 1, 2 do
		for x = 1, 3 do
			assert(bulk:TryClaim(1, x, y))
			table.insert(component, y * 6 + x)
		end
	end
	assert(not bulk:TransferComponent(2, 1, component), "bulk transfer validates every expected owner")
	assert(bulk:TransferComponent(1, 2, component), "bulk transfer changes a validated component atomically")
	assert(bulk:GetOwnedCount(1) == 0 and bulk:GetOwnedCount(2) == 6, "bulk transfer updates exact counts")
	for _, index in component do assert(bulk:GetOwnerIdByIndex(index) == 2, "bulk transfer updates every owner byte") end
	assert(bulk:GetBorderCount(1) == 0 and bulk:GetBorderCount(2) > 0,
		"bulk transfer rebuilds authoritative borders after all writes")

	local dirty = TerritoryWorld.new(7, 7)
	dirty:SetCurrentTick(4)
	assert(dirty:TryClaim(2, 3, 3))
	local victimChangeTick = dirty:GetLastTileChangeTick(2)
	dirty:SetCurrentTick(9)
	assert(dirty:TryClaim(1, 3, 2), "attacker can claim adjacent neutral territory")
	assert(dirty:GetLastTileChangeTick(2) == victimChangeTick,
		"a neighboring owner's neutral claim must not dirty the unchanged victim")

	print("TerritoryWorld specs passed")
	return true
end

return Spec
