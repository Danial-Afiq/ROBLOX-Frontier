-- Central prototype tuning. Keep authoritative multiplayer values on the server later.
return table.freeze({
	StartingTroops = 25000,

	-- Population growth is calculated per second from currently owned land cells.
	TroopGrowthBasePerSecond = 5,
	TroopGrowthPerLandUnit = 9,
	TroopGrowthLandExponent = 0.58,
	TroopGrowthCapacityExponent = 1.20,

	-- 0.70 means territory expands 30% slower than the previous prototype rate.
	LandExpansionRateScale = 0.80,

	BotCount = 15,
	BotFirstOwnerId = 2,
	BotSpawnMinDistance = 55,
	BotPreviewMoveCheckSeconds = 1.25,
	BotPreviewMoveChance = 0.32,
	BotAttackFractionMin = 0.08,
	BotAttackFractionMax = 0.24,
	BotAggressionMin = 0.45,
	BotAggressionMax = 0.95,
	BotThinkMinSeconds = 1.6,
	BotThinkMaxSeconds = 5.0,

	-- Bots are intentionally muted; the player uses higher saturation and value.
	BotSaturationMin = 0.26,
	BotSaturationMax = 0.46,
	BotValueMin = 0.62,
	BotValueMax = 0.78,
})
