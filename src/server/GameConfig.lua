-- Authoritative match tuning. Clients may mirror these values for presentation only.
return table.freeze({
	StartingTroops = 10000,

	-- OpenFront-style reserve growth, evaluated once per 0.10-second simulation tick.
	-- Land raises max troops; current reserve drives replenishment until that cap is reached.
	TroopGrowthBasePerTick = 10,
	TroopGrowthReserveExponent = 0.73,
	TroopGrowthReserveDivisor = 4,

	-- Global land-expansion multiplier; 0.80 is 20% below the original prototype rate.
	LandExpansionRateScale = 0.85,

	-- Terrain resistance. The current mask uses highland/mountain for harder desert-like regions.
	TerrainPriority = table.freeze({ [1] = 0.50, [2] = 2.25, [3] = 4.50 }),
	TerrainSpeed = table.freeze({ [1] = 10.0, [2] = 26.0, [3] = 48.0 }),
	TerrainTroopCost = table.freeze({ [1] = 10, [2] = 22, [3] = 40 }),
	TerrainMinimumTileBudgetCost = 1,

	-- OpenFront-style player combat: frontier width supplies the per-tick attack budget,
	-- while terrain and the live troop ratio determine each captured tile's cost and losses.
	CombatRetreatSurvivorFraction = 0.75,
	CombatTickIntervalSeconds = 0.10,
	-- Attack pressure scales linearly with the live committed/defending troop
	-- ratio until the safety ceiling. A 10x army therefore advances much faster
	-- than an even fight, while the global scheduler still bounds total work.
	CombatAttackRatioScale = 0.40,
	CombatAttackBudgetMin = 0.02,
	-- Preserve overwhelming advantages up to roughly 40:1. The global world
	-- budget below remains the hard performance guard for crowded matches.
	CombatAttackBudgetMax = 16.00,
	-- A massive army must not be bottlenecked by a tiny geographic contact line.
	-- Each full ratio point above even strength contributes virtual frontier
	-- width, while captures still originate from valid connected border cells.
	CombatOverwhelmingFrontierPerRatio = 2.00,
	CombatOverwhelmingFrontierMax = 256,
	CombatFrontierBudgetMultiplier = 3,
	CombatFrontierRandomBonusMax = 4,
	CombatTerrainPriority = table.freeze({ [1] = 1.0, [2] = 1.5, [3] = 2.0 }),
	CombatTerrainMagnitude = table.freeze({ [1] = 80, [2] = 100, [3] = 120 }),
	CombatTerrainSpeed = table.freeze({ [1] = 16.5, [2] = 20.0, [3] = 25.0 }),
	CombatHumanVsBotDefenseMultiplier = 0.70,
	CombatMaxCapturesPerTick = 512,
	-- All simultaneous attacks share this capture budget. A small per-attack
	-- slice keeps a crowded 100-bot match fair instead of letting the first
	-- attacker consume the whole server frame.
	CombatGlobalCapturesPerTick = 1024,
	CombatCapturesPerAttackSlice = 32,
	CombatDefeatTileThreshold = 100,
	CombatCompactnessWeight = 0.50,
	CombatFrontNoisePriority = 24,

	-- Annexation scans and transfers are shared across ticks so bots cannot stall a frame.
	AnnexMaxPocketCells = 16000,
	AnnexCellBudgetPerTick = 500,
	AnnexTimeBudgetMilliseconds = 0.75,
	AnnexJobSliceCells = 32,
	AnnexMaxActiveJobs = 8,
	AnnexMaxQueuedCandidates = 2048,
	-- Resolve tiny combat-created islands before ownership deltas are broadcast. The
	-- strict per-tick work cap prevents this fast path from becoming a map scan.
	AnnexImmediateMaxPocketCells = 256,
	AnnexImmediateWorkCellsPerTick = 1024,

	-- Expansion, combat, and annexation all mutate the same world. These caps
	-- bound the total authoritative work produced by one 0.10-second tick.
	GlobalTerritoryWorkPerTick = 2048,
	NeutralGlobalCapturesPerTick = 768,
	NeutralCapturesPerOwnerSlice = 16,

	-- Replication is change-only. Ownership remains tick-rate responsive while
	-- status text and combat metadata use slower, human-readable cadences.
	OwnerStatusIntervalSeconds = 0.50,
	CombatVisualIntervalSeconds = 0.25,

	BotCount = 100,
	-- IDs 1..128 are reserved for players; bots live in the upper half of the byte.
	BotFirstOwnerId = 129,
	BotSpawnMinDistance = 55,
	BotPreviewMoveCheckSeconds = 1.25,
	BotPreviewMoveChance = 0.32,
	BotAttackFractionMin = 0.08,
	BotAttackFractionMax = 0.24,
	BotAggressionMin = 0.45,
	BotAggressionMax = 0.95,
	BotThinkMinSeconds = 1.6,
	BotThinkMaxSeconds = 5.0,

	-- OpenFront-style per-tribe decision ranges. Percent values are inclusive integers.
	BotAttackTickMin = 40,
	BotAttackTickMax = 80,
	BotMaxDecisionsPerTick = 4,
	BotTriggerRatioMinPercent = 50,
	BotTriggerRatioMaxPercent = 60,
	BotReserveRatioMinPercent = 30,
	BotReserveRatioMaxPercent = 40,
	BotExpandRatioMinPercent = 10,
	BotExpandRatioMaxPercent = 20,
	BotHumanAttackChance = 0.25,
	BotVictimIncomingRatio = 0.50,
	BotVeryWeakMaxTroopRatio = 0.15,
	BotMaximumTargetStrengthRatio = 1.20,
	-- AI readiness uses a calibrated slice of prototype max troops because the current max-capacity curve is intentionally large.
	BotStrategicMaxTroopScale = 0.10,
	BotOpportunityReserveFraction = 0.35,
	BotOpportunityStrengthAdvantage = 1.50,
	BotOpportunityAttackChance = 0.45,
	BotMinimumOpportunityTroops = 1000,
	BotFullSendChance = 0.08,

	-- Bots are intentionally muted; the player uses higher saturation and value.
	BotSaturationMin = 0.26,
	BotSaturationMax = 0.46,
	BotValueMin = 0.62,
	BotValueMax = 0.78,
})
