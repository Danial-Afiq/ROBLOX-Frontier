local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local NetworkProtocol = require(ReplicatedStorage:WaitForChild("OpenFrontShared"):WaitForChild("NetworkProtocol"))
local MapData = require(ReplicatedStorage:WaitForChild("MapData"):WaitForChild("World"))
local GameConfig = require(script.Parent:WaitForChild("GameConfig"))
local TerritoryWorld = require(script.Parent:WaitForChild("TerritoryWorld"))
local TerritorySimulation = require(script.Parent:WaitForChild("TerritorySimulation"))
local CombatManager = require(script.Parent:WaitForChild("CombatManager"))
local BotCombatAI = require(script.Parent:WaitForChild("BotCombatAI"))
local TerritoryAnnexation = require(script.Parent:WaitForChild("TerritoryAnnexation"))

local TICK_SECONDS = TerritorySimulation.PrototypeConfig.TickIntervalSeconds
local STATUS_INTERVAL_SECONDS = GameConfig.OwnerStatusIntervalSeconds
local COMBAT_VISUAL_INTERVAL_SECONDS = GameConfig.CombatVisualIntervalSeconds
local MAX_CATCHUP_TICKS = 5
local MAX_PLAYER_OWNER_ID = 128
local VALID_SPEEDS = { [1] = true, [2] = true, [3] = true }
local VALID_ACTIONS = {}
for _, action in NetworkProtocol.Intent do VALID_ACTIONS[action] = true end

local remotes = ReplicatedStorage:FindFirstChild(NetworkProtocol.RemotesFolderName)
if remotes == nil then
	remotes = Instance.new("Folder")
	remotes.Name = NetworkProtocol.RemotesFolderName
	remotes.Parent = ReplicatedStorage
end

local function getOrCreateRemote(className, name)
	local existing = remotes:FindFirstChild(name)
	if existing then
		assert(existing.ClassName == className, name .. " has the wrong class")
		return existing
	end
	local remote = Instance.new(className)
	remote.Name = name
	remote.Parent = remotes
	return remote
end

local bootstrapRemote = getOrCreateRemote("RemoteFunction", NetworkProtocol.BootstrapFunctionName)
local commandRemote = getOrCreateRemote("RemoteEvent", NetworkProtocol.CommandEventName)
local stateRemote = getOrCreateRemote("RemoteEvent", NetworkProtocol.StateEventName)

local prepared, prepareError = pcall(MapData.PrepareRuntimeData)
assert(prepared, "Unable to prepare server terrain data: " .. tostring(prepareError))

local world = TerritoryWorld.new(MapData.Width, MapData.Height)
local combat = CombatManager.new({ World = world, MapData = MapData, Seed = os.time() })
local annexation = TerritoryAnnexation.new({
	World = world,
	MapData = MapData,
	CombatManager = combat,
})

local owners = {}
local ownerOrder = {}
local playerContexts = {}
local playerByOwnerId = {}
local bots = {}
local botDescriptors = {}
local botRandom = Random.new(os.time() % 2147483647)
local botsCreated = false
local sequence = 0
local simulationTick = 0
local accumulatedTime = 0
local paused = false
local gameSpeed = 1
local hostUserId = 0
local pendingChangeSet = {}
local pendingChangeOrder = {}
local lastStatusBroadcast = 0
local lastStatusSignatures = {}
local lastCombatVisualBroadcast = 0
local lastCombatVisualRevision = -1
local neutralRoundRobinCursor = 1
local botThinkCursor = 1
local snapshotCacheSequence = -1
local snapshotCache = nil
local bootstrapCache = {}

local NAME_PREFIXES = {
	"Xeno", "New", "Iron", "Ashen", "Northern", "Silent", "Solar", "Crimson",
	"Verdant", "Outer", "Free", "Obsidian", "Nomad", "Eastern", "Frontier",
}
local NAME_SUFFIXES = {
	"Insurgency", "Frontier", "Collective", "Covenant", "Republic", "League",
	"Dominion", "Tribes", "Alliance", "Order", "Federation", "Host", "Realm",
}

local function addChanges(indices)
	for _, index in indices do
		if not pendingChangeSet[index] then
			pendingChangeSet[index] = true
			table.insert(pendingChangeOrder, index)
		end
	end
end

local function consumeChanges()
	local result = pendingChangeOrder
	pendingChangeOrder = {}
	table.clear(pendingChangeSet)
	return result
end

local function nextPlayerOwnerId()
	for ownerId = 1, MAX_PLAYER_OWNER_ID do
		if owners[ownerId] == nil then return ownerId end
	end
	return nil
end

local function getPlayerOwner(player)
	local current = playerContexts[player]
	if current then return current end
	for _, owner in owners do
		if not owner.isBot and owner.userId == player.UserId and owner.player == nil then
			owner.player = player
			playerContexts[player] = owner
			playerByOwnerId[owner.ownerId] = player
			return owner
		end
	end
	return nil
end

local function brightPlayerColor(ownerId)
	local hue = (ownerId * 0.61803398875 + os.clock() * 0.013) % 1
	return Color3.fromHSV(hue, 0.82, 0.95)
end

local function ownerMetadata(owner)
	return {
		ownerId = owner.ownerId,
		name = owner.name,
		isBot = owner.isBot,
		color = owner.color,
		spawnX = owner.spawnX,
		spawnY = owner.spawnY,
		userId = owner.userId or 0,
	}
end

local function botPreviewMetadata()
	local result = {}
	for _, descriptor in botDescriptors do
		table.insert(result, {
			ownerId = descriptor.ownerId,
			name = descriptor.name,
			isBot = true,
			color = descriptor.color,
			spawnX = descriptor.spawnX,
			spawnY = descriptor.spawnY,
		})
	end
	return result
end

local function allOwnerMetadata()
	local ids = {}
	for ownerId in owners do table.insert(ids, ownerId) end
	table.sort(ids)
	local result = {}
	for _, ownerId in ids do table.insert(result, ownerMetadata(owners[ownerId])) end
	return result
end

local function ownerStatus(owner)
	local simulation = owner.simulation
	local centroid = simulation:GetOwnedCentroid()
	local combatTargetId = combat:GetTargetOwnerId(owner.ownerId)
	local phase
	if world:GetOwnedCount(owner.ownerId) <= 0 then
		phase = "Defeated"
	elseif combatTargetId ~= nil then
		phase = "Combat"
	elseif simulation:IsAttackActive() then
		phase = "Expanding"
	else
		phase = "Idle"
	end
	return {
		ownerId = owner.ownerId,
		availableTroops = simulation:GetAvailableTroops(),
		maxTroops = simulation:GetMaxTroops(),
		neutralCommittedTroops = simulation:GetActiveAttackTroops(),
		combatCommittedTroops = combat:GetCommittedTroops(owner.ownerId),
		replenishPerSecond = simulation:GetTroopReplenishPerSecond(),
		liveFrontierCount = simulation:GetLiveFrontierCount(),
		phase = phase,
		targetOwnerId = combatTargetId,
		targetName = if combatTargetId and owners[combatTargetId] then owners[combatTargetId].name else nil,
		ownedCells = world:GetOwnedCount(owner.ownerId),
		centroidX = if centroid then centroid.X else owner.spawnX,
		centroidY = if centroid then centroid.Y else owner.spawnY,
		defeated = world:GetOwnedCount(owner.ownerId) <= 0,
	}
end

local function allOwnerStatuses()
	local ids = {}
	for ownerId in owners do table.insert(ids, ownerId) end
	table.sort(ids)
	local result = {}
	for _, ownerId in ids do table.insert(result, ownerStatus(owners[ownerId])) end
	return result
end

local function matchState()
	return {
		sequence = sequence,
		serverTime = workspace:GetServerTimeNow(),
		paused = paused,
		speed = gameSpeed,
		hostUserId = hostUserId,
	}
end

local function buildSnapshot(localOwnerId)
	if snapshotCacheSequence ~= sequence or snapshotCache == nil then
		local ownerBuffer = world:GetOwnersBuffer()
		snapshotCache = NetworkProtocol.EncodeFullOwnershipRuns(
			MapData.Width * MapData.Height,
			function(index) return buffer.readu8(ownerBuffer, index) end
		)
		snapshotCacheSequence = sequence
	end
	return {
		protocolVersion = 1,
		width = MapData.Width,
		height = MapData.Height,
		sequence = sequence,
		serverTime = workspace:GetServerTimeNow(),
		paused = paused,
		speed = gameSpeed,
		hostUserId = hostUserId,
		localOwnerId = localOwnerId,
		owners = allOwnerMetadata(),
		botPreviews = if botsCreated then {} else botPreviewMetadata(),
		ownerStatuses = allOwnerStatuses(),
		ownershipRuns = snapshotCache,
	}
end

local function sendChunkedSnapshot(player, localOwnerId)
	local snapshot = buildSnapshot(localOwnerId)
	local encoded = snapshot.ownershipRuns
	local chunks = NetworkProtocol.SplitBuffer(encoded)
	stateRemote:FireClient(player, NetworkProtocol.State.SnapshotBegin, {
		protocolVersion = 1,
		sequence = snapshot.sequence,
		width = snapshot.width,
		height = snapshot.height,
		localOwnerId = localOwnerId,
		totalChunks = #chunks,
		totalBytes = buffer.len(encoded),
		owners = snapshot.owners,
		botPreviews = snapshot.botPreviews,
		ownerStatuses = snapshot.ownerStatuses,
		match = matchState(),
	})
	for ordinal, chunk in chunks do
		stateRemote:FireClient(player, NetworkProtocol.State.SnapshotChunk, {
			sequence = snapshot.sequence,
			ordinal = ordinal,
			data = chunk,
		})
	end
	stateRemote:FireClient(player, NetworkProtocol.State.SnapshotEnd, {
		sequence = snapshot.sequence,
		totalChunks = #chunks,
	})
end

local function makeSimulation(ownerId, spawnX, spawnY, seed)
	return TerritorySimulation.new({
		Width = MapData.Width,
		Height = MapData.Height,
		SpawnX = spawnX,
		SpawnY = spawnY,
		GetTerrainType = MapData.GetTerrainType,
		GetLandComponentId = MapData.GetLandComponentId,
		CanClaimCell = function(x, y) return world:IsNeutral(x, y) end,
		ClaimCell = function(x, y) return world:TryClaim(ownerId, x, y) end,
		OwnerId = ownerId,
		GetCellOwnerId = function(x, y) return world:GetOwnerId(x, y) end,
		Seed = seed,
	})
end

local function registerOwner(owner)
	owners[owner.ownerId] = owner
	table.insert(ownerOrder, owner.ownerId)
	table.sort(ownerOrder)
	combat:RegisterOwner(owner.ownerId, owner.simulation, { name = owner.name, isBot = owner.isBot })
	annexation:RegisterOwner(owner.ownerId, owner.simulation)
end

local function isSpawnFarEnough(x, y, minimumDistance)
	local minimumSquared = minimumDistance * minimumDistance
	for _, owner in owners do
		local dx, dy = x - owner.spawnX, y - owner.spawnY
		if dx * dx + dy * dy < minimumSquared then return false end
	end
	if not botsCreated then
		for _, descriptor in botDescriptors do
			local dx, dy = x - descriptor.spawnX, y - descriptor.spawnY
			if dx * dx + dy * dy < minimumSquared then return false end
		end
	end
	return true
end

local function findBotSpawn()
	for attempt = 1, 6000 do
		local x = botRandom:NextInteger(0, MapData.Width - 1)
		local y = botRandom:NextInteger(0, MapData.Height - 1)
		if MapData.IsSpawnable(x, y) and world:IsNeutral(x, y)
			and (attempt > 5000 or isSpawnFarEnough(x, y, GameConfig.BotSpawnMinDistance)) then
			return x, y
		end
	end
	return nil
end

local function uniqueBotName(used, ordinal)
	for _ = 1, 200 do
		local name = NAME_PREFIXES[botRandom:NextInteger(1, #NAME_PREFIXES)] .. " "
			.. NAME_SUFFIXES[botRandom:NextInteger(1, #NAME_SUFFIXES)]
		if not used[name] then used[name] = true return name end
	end
	return "Neutral Tribe " .. tostring(ordinal)
end

local function prepareBotDescriptors()
	if #botDescriptors > 0 then return end
	local usedNames = {}
	local baseHue = botRandom:NextNumber()
	for ordinal = 1, GameConfig.BotCount do
		local ownerId = GameConfig.BotFirstOwnerId + ordinal - 1
		if ownerId > 255 then break end
		local spawnX, spawnY
		for attempt = 1, 6000 do
			local x = botRandom:NextInteger(0, MapData.Width - 1)
			local y = botRandom:NextInteger(0, MapData.Height - 1)
			if MapData.IsSpawnable(x, y) then
				local farEnough = true
				for _, descriptor in botDescriptors do
					local dx, dy = x - descriptor.spawnX, y - descriptor.spawnY
					if dx * dx + dy * dy < GameConfig.BotSpawnMinDistance * GameConfig.BotSpawnMinDistance then
						farEnough = false
						break
					end
				end
				if farEnough or attempt > 5000 then spawnX, spawnY = x, y break end
			end
		end
		if spawnX == nil then warn("Server could not prepare a valid bot spawn", ordinal) break end
		local hue = (baseHue + (ordinal - 1) * 0.61803398875) % 1
		table.insert(botDescriptors, {
			ordinal = ordinal,
			ownerId = ownerId,
			name = uniqueBotName(usedNames, ordinal),
			color = Color3.fromHSV(
				hue,
				botRandom:NextNumber(GameConfig.BotSaturationMin, GameConfig.BotSaturationMax),
				botRandom:NextNumber(GameConfig.BotValueMin, GameConfig.BotValueMax)
			),
			spawnX = spawnX,
			spawnY = spawnY,
			attackFraction = botRandom:NextNumber(GameConfig.BotAttackFractionMin, GameConfig.BotAttackFractionMax),
		})
	end
end

local function createBots()
	if botsCreated then return end
	assert(GameConfig.BotFirstOwnerId > MAX_PLAYER_OWNER_ID, "Bot owner IDs overlap the player range")
	assert(GameConfig.BotFirstOwnerId + #botDescriptors - 1 <= 255, "Bot owner IDs exceed one byte")
	botsCreated = true
	for _, descriptor in botDescriptors do
		local ownerId = descriptor.ownerId
		assert(owners[ownerId] == nil, "Bot owner ID is already occupied")
		local x, y = descriptor.spawnX, descriptor.spawnY
		if not MapData.IsSpawnable(x, y) or not world:IsNeutral(x, y) then
			x, y = findBotSpawn()
		end
		if x == nil then warn("Server could not find a valid spawn for bot", descriptor.ordinal) break end
		local simulation = makeSimulation(ownerId, x, y, ownerId * 7919 + y * MapData.Width + x)
		simulation:SetAttackFraction(descriptor.attackFraction)
		local owner = {
			ownerId = ownerId,
			name = descriptor.name,
			isBot = true,
			color = descriptor.color,
			spawnX = x,
			spawnY = y,
			simulation = simulation,
			nextThinkTick = simulationTick + botRandom:NextInteger(GameConfig.BotAttackTickMin, GameConfig.BotAttackTickMax),
		}
		registerOwner(owner)
		owner.ai = BotCombatAI.new({
			CombatManager = combat,
			Simulation = simulation,
			OwnerId = ownerId,
			Seed = ownerId * 104729 + y * MapData.Width + x,
		})
		table.insert(bots, owner)
		addChanges(simulation:ClaimSpawn())
	end
	stateRemote:FireAllClients(NetworkProtocol.State.OwnerMetadata, { owners = allOwnerMetadata() })
end

-- Previews are server-authored and stable for every client in this match.
prepareBotDescriptors()

local function fireIntentResult(player, action, ok, reason, extra)
	local payload = extra or {}
	payload.action = action
	payload.ok = ok
	payload.reason = reason
	stateRemote:FireClient(player, NetworkProtocol.State.IntentResult, payload)
end

local function confirmSpawn(player, payload)
	if getPlayerOwner(player) ~= nil then return false, "Spawn is already confirmed" end
	if type(payload) ~= "table" or not NetworkProtocol.IsCellCoordinate(payload.x)
		or not NetworkProtocol.IsCellCoordinate(payload.y) then
		return false, "Invalid spawn coordinates"
	end
	local x, y = payload.x, payload.y
	if x >= MapData.Width or y >= MapData.Height or not MapData.IsSpawnable(x, y) or not world:IsNeutral(x, y) then
		return false, "Spawn location is unavailable"
	end
	if not isSpawnFarEnough(x, y, 12) then return false, "Spawn location is too close to another territory" end
	local ownerId = nextPlayerOwnerId()
	if ownerId == nil then return false, "No player owner IDs are available" end
	local simulation = makeSimulation(ownerId, x, y, player.UserId + y * MapData.Width + x)
	local owner = {
		ownerId = ownerId,
		name = player.DisplayName,
		isBot = false,
		color = brightPlayerColor(ownerId),
		spawnX = x,
		spawnY = y,
		userId = player.UserId,
		player = player,
		simulation = simulation,
	}
	registerOwner(owner)
	playerContexts[player] = owner
	playerByOwnerId[ownerId] = player
	bootstrapCache[player] = nil
	if hostUserId == 0 then hostUserId = player.UserId end
	addChanges(simulation:ClaimSpawn())
	createBots()
	sequence += 1
	local changes = consumeChanges()
	if #changes > 0 then
		local runs = NetworkProtocol.EncodeOwnershipRuns(changes, function(index) return world:GetOwnerIdByIndex(index) end)
		local transitions = NetworkProtocol.EncodeOwnershipTransitions(
			changes,
			function(index) return world:GetOwnerIdByIndex(index) end
		)
		stateRemote:FireAllClients(NetworkProtocol.State.OwnershipDelta, {
			sequence = sequence,
			runs = runs,
			transitions = transitions,
			presentationDuration = TICK_SECONDS,
		})
	end
	stateRemote:FireAllClients(NetworkProtocol.State.OwnerMetadata, { owners = allOwnerMetadata() })
	stateRemote:FireAllClients(NetworkProtocol.State.MatchState, matchState())
	fireIntentResult(player, NetworkProtocol.Intent.ConfirmSpawn, true, nil, {
		localOwnerId = ownerId,
		color = owner.color,
		spawnX = x,
		spawnY = y,
		owners = allOwnerMetadata(),
	})
	return true
end

local function commandCooldown(action)
	if action == NetworkProtocol.Intent.RequestSnapshot then return 3 end
	if action == NetworkProtocol.Intent.ConfirmSpawn then return 1 end
	if action == NetworkProtocol.Intent.AttackCell then return 0.075 end
	return 0.05
end

local lastCommands = {}
local function rateLimited(player, action)
	local perPlayer = lastCommands[player]
	if perPlayer == nil then perPlayer = {} lastCommands[player] = perPlayer end
	local now = os.clock()
	if now - (perPlayer._general or -math.huge) < 0.02 then return true end
	if now - (perPlayer[action] or -math.huge) < commandCooldown(action) then return true end
	perPlayer._general = now
	perPlayer[action] = now
	return false
end

local function handleAttack(owner, payload)
	if type(payload) ~= "table" or not NetworkProtocol.IsCellCoordinate(payload.x)
		or not NetworkProtocol.IsCellCoordinate(payload.y) then
		return false, "Invalid attack coordinates"
	end
	local x, y = payload.x, payload.y
	if x >= MapData.Width or y >= MapData.Height then return false, "Attack is outside the map" end
	local fraction = payload.fraction
	if fraction ~= nil and not NetworkProtocol.IsFraction(fraction) then return false, "Invalid attack fraction" end
	if fraction then owner.simulation:SetAttackFraction(fraction) end
	local targetId = world:GetOwnerId(x, y)
	if targetId == 0 then
		if combat:IsAttacking(owner.ownerId) then return false, "Cancel combat before expanding" end
		return owner.simulation:StartOrReinforceAttack(x, y)
	end
	if targetId == owner.ownerId then return false, "Cannot attack your own territory" end
	return combat:StartOrReinforceAt(owner.ownerId, x, y, fraction)
end

commandRemote.OnServerEvent:Connect(function(player, action, payload)
	if type(action) ~= "string" or not VALID_ACTIONS[action] or rateLimited(player, action) then return end
	if action == NetworkProtocol.Intent.ConfirmSpawn then
		local ok, reason = confirmSpawn(player, payload)
		if not ok then fireIntentResult(player, action, false, reason) end
		return
	end
	if action == NetworkProtocol.Intent.RequestSnapshot then
		local owner = getPlayerOwner(player)
		task.defer(sendChunkedSnapshot, player, if owner then owner.ownerId else nil)
		return
	end
	local owner = getPlayerOwner(player)
	if owner == nil then fireIntentResult(player, action, false, "Confirm a spawn first") return end

	local ok, reason = false, "Unknown command"
	if action == NetworkProtocol.Intent.AttackCell then
		ok, reason = handleAttack(owner, payload)
	elseif action == NetworkProtocol.Intent.CancelAttack then
		local cancelledCombat = combat:CancelAttack(owner.ownerId)
		local cancelledNeutral = owner.simulation:CancelAttack()
		ok = cancelledCombat or cancelledNeutral
		reason = if ok then nil else "No active attack"
	elseif action == NetworkProtocol.Intent.SetAttackFraction then
		if type(payload) == "table" and NetworkProtocol.IsFraction(payload.fraction) then
			owner.simulation:SetAttackFraction(payload.fraction)
			ok = true
		else
			reason = "Invalid attack fraction"
		end
	elseif action == NetworkProtocol.Intent.SetPaused then
		if player.UserId ~= hostUserId then reason = "Only the match host can pause"
		elseif type(payload) ~= "table" or type(payload.paused) ~= "boolean" then reason = "Invalid pause state"
		else
			paused, ok = payload.paused, true
			stateRemote:FireAllClients(NetworkProtocol.State.MatchState, matchState())
		end
	elseif action == NetworkProtocol.Intent.SetSpeed then
		if player.UserId ~= hostUserId then reason = "Only the match host can change speed"
		elseif type(payload) ~= "table" or not VALID_SPEEDS[payload.speed] then reason = "Invalid game speed"
		else
			gameSpeed, ok = payload.speed, true
			stateRemote:FireAllClients(NetworkProtocol.State.MatchState, matchState())
		end
	elseif action == NetworkProtocol.Intent.DebugAddTroops then
		if not RunService:IsStudio() or not GameConfig.DeveloperCheatsEnabled then
			reason = "Developer cheats are disabled"
		else
			ok = owner.simulation:DebugGrantAvailableTroops(GameConfig.DeveloperTroopGrant) > 0
			reason = if ok then nil else "Unable to grant troops"
		end
	end
	fireIntentResult(player, action, ok, reason)
end)

bootstrapRemote.OnServerInvoke = function(player)
	local now = os.clock()
	local cached = bootstrapCache[player]
	if cached and now - cached.time < 3 then return cached.response end
	local owner = getPlayerOwner(player)
	local response = buildSnapshot(if owner then owner.ownerId else nil)
	bootstrapCache[player] = { time = now, response = response }
	return response
end

local function broadcastCombatVisuals()
	local activePairs = combat:GetActivePairs()
	for player, owner in playerContexts do
		if player.Parent ~= Players then continue end
		local visuals = combat:GetCombatVisuals(owner.ownerId, false)
		stateRemote:FireClient(player, NetworkProtocol.State.CombatVisuals, {
			sequence = sequence,
			activePairs = activePairs,
			engagements = visuals.engagements,
		})
	end
	lastCombatVisualRevision = combat:GetVisualRevision()
	lastCombatVisualBroadcast = os.clock()
end

local function statusSignature(status)
	-- Labels display compact values, so sub-visible changes do not need a remote
	-- packet. The payload still contains the newest exact value when a bucket
	-- changes, and snapshots always carry a complete exact status set.
	local function bucket(value, size) return math.floor((value or 0) / size) end
	return table.concat({
		status.phase or "",
		tostring(status.targetOwnerId or 0),
		tostring(bucket(status.availableTroops, 50)),
		tostring(bucket(status.maxTroops, 100)),
		tostring(bucket(status.neutralCommittedTroops, 50)),
		tostring(bucket(status.combatCommittedTroops, 50)),
		tostring(bucket(status.replenishPerSecond, 1)),
		tostring(status.ownedCells or 0),
		tostring(bucket(status.centroidX, 2)),
		tostring(bucket(status.centroidY, 2)),
	}, "|")
end

local function broadcastStatuses()
	local statuses = {}
	for _, ownerId in ownerOrder do
		local owner = owners[ownerId]
		if owner == nil then continue end
		local status = ownerStatus(owner)
		local signature = statusSignature(status)
		if lastStatusSignatures[ownerId] ~= signature then
			lastStatusSignatures[ownerId] = signature
			table.insert(statuses, status)
		end
	end
	if #statuses == 0 then return end
	stateRemote:FireAllClients(NetworkProtocol.State.OwnerStatus, {
		sequence = sequence,
		owners = statuses,
	})
end

local function simulationStep()
	simulationTick += 1
	world:SetCurrentTick(simulationTick)
	local changed = {}
	-- OpenFront evaluates each owner's disconnected border clusters before the
	-- current tick's expansion and combat executions. This ordering matters: if
	-- an attacker closes a neutral gap later in this tick, that surrounding
	-- change must not retroactively wake a victim whose own tiles did not change.
	local annexed = annexation:Step(simulationTick)
	for _, index in annexed do table.insert(changed, index) end
	local remainingWork = GameConfig.GlobalTerritoryWorkPerTick
	local neutralBudget = math.min(GameConfig.NeutralGlobalCapturesPerTick, remainingWork)
	local ownerCount = #ownerOrder
	local neutralStart = if ownerCount > 0 then ((neutralRoundRobinCursor - 1) % ownerCount) + 1 else 1
	local lastAllocatedOrdinal = nil
	for offset = 0, ownerCount - 1 do
		local ordinal = ((neutralStart - 1 + offset) % ownerCount) + 1
		local ownerId = ownerOrder[ordinal]
		local owner = owners[ownerId]
		if world:GetOwnedCount(ownerId) > 0 then
			local slice = if neutralBudget > 0 and owner.simulation:IsAttackActive()
				then math.min(GameConfig.NeutralCapturesPerOwnerSlice, neutralBudget)
				else 0
			if slice > 0 then lastAllocatedOrdinal = ordinal end
			local claims = owner.simulation:Step(slice)
			neutralBudget -= #claims
			remainingWork -= #claims
			for _, index in claims do table.insert(changed, index) end
		end
	end
	if ownerCount > 0 then
		neutralRoundRobinCursor = (((lastAllocatedOrdinal or neutralStart) - 1 + 1) % ownerCount) + 1
	end

	local decisions = 0
	local botCount = #bots
	local inspected = 0
	while botCount > 0 and inspected < botCount and decisions < GameConfig.BotMaxDecisionsPerTick do
		local ordinal = ((botThinkCursor - 1) % botCount) + 1
		botThinkCursor = (ordinal % botCount) + 1
		inspected += 1
		local bot = bots[ordinal]
		if world:GetOwnedCount(bot.ownerId) > 0 and simulationTick >= bot.nextThinkTick then
			bot.ai:Think()
			decisions += 1
			bot.nextThinkTick = simulationTick + botRandom:NextInteger(
				GameConfig.BotAttackTickMin,
				GameConfig.BotAttackTickMax
			)
		end
	end
	local combatBudget = math.min(GameConfig.CombatGlobalCapturesPerTick, math.max(0, remainingWork))
	local combatChanged = combat:Step(combatBudget)
	remainingWork -= #combatChanged
	for _, index in combatChanged do table.insert(changed, index) end
	addChanges(changed)
end

RunService.Heartbeat:Connect(function(deltaTime)
	if paused or next(owners) == nil then return end
	accumulatedTime += deltaTime * gameSpeed
	local steps = 0
	while accumulatedTime >= TICK_SECONDS and steps < MAX_CATCHUP_TICKS do
		accumulatedTime -= TICK_SECONDS
		steps += 1
		simulationStep()
	end
	if steps == MAX_CATCHUP_TICKS then accumulatedTime = math.min(accumulatedTime, TICK_SECONDS) end
	if next(pendingChangeSet) ~= nil then
		sequence += 1
		local changes = consumeChanges()
		local runs = NetworkProtocol.EncodeOwnershipRuns(changes, function(index) return world:GetOwnerIdByIndex(index) end)
		local transitions = NetworkProtocol.EncodeOwnershipTransitions(
			changes,
			function(index) return world:GetOwnerIdByIndex(index) end
		)
		stateRemote:FireAllClients(NetworkProtocol.State.OwnershipDelta, {
			sequence = sequence,
			runs = runs,
			transitions = transitions,
			presentationDuration = math.clamp(TICK_SECONDS * math.max(steps, 1) / gameSpeed, 1 / 60, 0.12),
		})
	end
	local now = os.clock()
	local visualRevision = combat:GetVisualRevision()
	if visualRevision ~= lastCombatVisualRevision
		or now - lastCombatVisualBroadcast >= COMBAT_VISUAL_INTERVAL_SECONDS then
		broadcastCombatVisuals()
	end
	if now - lastStatusBroadcast >= STATUS_INTERVAL_SECONDS then
		lastStatusBroadcast = now
		broadcastStatuses()
	end
end)

Players.PlayerRemoving:Connect(function(player)
	lastCommands[player] = nil
	bootstrapCache[player] = nil
	local owner = playerContexts[player]
	if owner == nil then return end
	owner.player = nil
	playerContexts[player] = nil
	playerByOwnerId[owner.ownerId] = nil
	if player.UserId == hostUserId then
		hostUserId = 0
		for remainingPlayer in playerContexts do hostUserId = remainingPlayer.UserId break end
		stateRemote:FireAllClients(NetworkProtocol.State.MatchState, matchState())
	end
end)

print(string.format("OpenFront authoritative server ready (%dx%d)", MapData.Width, MapData.Height))
