local Spec = {}

function Spec.Run()
	local TerritoryWorld = require(game.StarterPlayer.StarterPlayerScripts.TerritoryWorld)
	local world = TerritoryWorld.new(5, 4)

	assert(world:GetOwnerId(0, 0) == 0, "new cells must be neutral")
	assert(world:GetOwnerId(-1, 0) == nil and world:GetOwnerId(5, 0) == nil, "invalid coordinates return nil")
	assert(world:TryClaim(1, 2, 1), "first owner must claim neutral land")
	assert(not world:TryClaim(2, 2, 1), "another owner must not overwrite a claim")
	assert(world:GetOwnerId(2, 1) == 1, "owner ID must remain stable")
	assert(world:GetOwnerIdByIndex(7) == 1, "row-major owner lookup")
	assert(world:GetOwnedCount(1) == 1 and world:GetOwnedCount(2) == 0, "owner counts")
	assert(not world:TryTransfer(2, 1, 2, 1), "transfer requires the expected current owner")
	assert(world:TryTransfer(1, 2, 2, 1), "an exact-owner transfer must succeed")
	assert(world:GetOwnerId(2, 1) == 2, "transfer updates the owner byte")
	assert(world:GetOwnedCount(1) == 0 and world:GetOwnedCount(2) == 1, "transfer updates both owner counts")
	assert(not world:IsNeutral(2, 1) and world:IsNeutral(3, 1), "neutral lookup")

	print("TerritoryWorld specs passed")
	return true
end

return Spec
