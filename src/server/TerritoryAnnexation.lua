local GameConfig = require(script.Parent:WaitForChild("GameConfig"))

local TerritoryAnnexation = {}
TerritoryAnnexation.__index = TerritoryAnnexation

local PHASE_SCAN = 1
local PHASE_VALIDATE = 2
local PHASE_ANNEX = 3

local DIRECTIONS = {
	Vector2.new(-1, 0),
	Vector2.new(1, 0),
	Vector2.new(0, -1),
	Vector2.new(0, 1),
}

local function isOwnerId(value: any): boolean
	return type(value) == "number" and value % 1 == 0 and value >= 1 and value <= 255
end

function TerritoryAnnexation.new(config)
	assert(type(config) == "table", "TerritoryAnnexation config must be a table")
	assert(config.World, "World is required")
	assert(config.MapData, "MapData is required")
	local self = setmetatable({}, TerritoryAnnexation)
	self._world = config.World
	self._mapData = config.MapData
	self._width = config.MapData.Width
	self._height = config.MapData.Height
	self._owners = {}
	self._maxPocketCells = config.MaxPocketCells or GameConfig.AnnexMaxPocketCells
	self._cellBudget = config.CellBudgetPerStep or GameConfig.AnnexCellBudgetPerTick
	self._timeBudgetSeconds = (config.TimeBudgetMilliseconds or GameConfig.AnnexTimeBudgetMilliseconds) / 1000
	self._jobSliceCells = config.JobSliceCells or GameConfig.AnnexJobSliceCells
	self._maxActiveJobs = config.MaxActiveJobs or GameConfig.AnnexMaxActiveJobs
	self._maxQueuedCandidates = config.MaxQueuedCandidates or GameConfig.AnnexMaxQueuedCandidates
	self._immediateMaxPocketCells = config.ImmediateMaxPocketCells
		or GameConfig.AnnexImmediateMaxPocketCells
	self._immediateWorkCells = config.ImmediateWorkCellsPerTick
		or GameConfig.AnnexImmediateWorkCellsPerTick
	self._candidateQueue = {}
	self._candidateHead = 1
	self._queuedCandidateCount = 0
	self._queuedSeeds = {}
	self._activeJobs = {}
	self._roundRobinIndex = 1
	self._lastWorkCount = 0
	return self
end

function TerritoryAnnexation:RegisterOwner(ownerId: number, simulation)
	assert(isOwnerId(ownerId), "Owner ID must be an integer from 1 to 255")
	assert(simulation ~= nil, "Owner simulation is required")
	self._owners[ownerId] = simulation
end

function TerritoryAnnexation:_inBounds(x: number, y: number): boolean
	return x >= 0 and x < self._width and y >= 0 and y < self._height
end

function TerritoryAnnexation:_isLand(x: number, y: number): boolean
	local terrain = self._mapData.GetTerrainType(x, y)
	return terrain ~= nil and terrain >= 1 and terrain <= 3
end

function TerritoryAnnexation:_ownedNeighborCount(ownerId: number, x: number, y: number): number
	local count = 0
	for _, direction in DIRECTIONS do
		if self._world:GetOwnerId(x + direction.X, y + direction.Y) == ownerId then count += 1 end
	end
	return count
end

function TerritoryAnnexation:_isSeedActive(ownerId: number, startIndex: number): boolean
	for _, job in self._activeJobs do
		if job.ownerId == ownerId and job.visited[startIndex] then return true end
	end
	return false
end

function TerritoryAnnexation:_queueCandidate(ownerId: number, startIndex: number): boolean
	local ownerSeeds = self._queuedSeeds[ownerId]
	if ownerSeeds == nil then
		ownerSeeds = {}
		self._queuedSeeds[ownerId] = ownerSeeds
	end
	if ownerSeeds[startIndex] or self:_isSeedActive(ownerId, startIndex) then return false end
	if self._queuedCandidateCount >= self._maxQueuedCandidates then return false end
	ownerSeeds[startIndex] = true
	self._queuedCandidateCount += 1
	table.insert(self._candidateQueue, { ownerId = ownerId, startIndex = startIndex })
	return true
end

function TerritoryAnnexation:QueueChanges(changedIndices): number
	local unique = {}
	for _, index in changedIndices do
		if type(index) == "number" and index % 1 == 0 and index >= 0 and index < self._width * self._height then
			unique[index] = true
		end
	end
	local sorted = {}
	for index in unique do table.insert(sorted, index) end
	table.sort(sorted)

	local enqueued = 0
	for _, changedIndex in sorted do
		local surroundingOwnerId = self._world:GetOwnerIdByIndex(changedIndex)
		if not isOwnerId(surroundingOwnerId) or self._owners[surroundingOwnerId] == nil then continue end
		local x, y = changedIndex % self._width, math.floor(changedIndex / self._width)
		-- A new orthogonal cell can only close a pocket when it joins at least two sides.
		if self:_ownedNeighborCount(surroundingOwnerId, x, y) < 2 then continue end
		for _, direction in DIRECTIONS do
			local nx, ny = x + direction.X, y + direction.Y
			if self:_inBounds(nx, ny) and self:_isLand(nx, ny)
				and self._world:GetOwnerId(nx, ny) ~= surroundingOwnerId then
				if self:_queueCandidate(surroundingOwnerId, ny * self._width + nx) then enqueued += 1 end
			end
		end
	end
	return enqueued
end

function TerritoryAnnexation:_newJob(candidate)
	if self._owners[candidate.ownerId] == nil then return nil end
	local x, y = candidate.startIndex % self._width, math.floor(candidate.startIndex / self._width)
	if not self:_isLand(x, y) or self._world:GetOwnerIdByIndex(candidate.startIndex) == candidate.ownerId then
		return nil
	end
	return {
		ownerId = candidate.ownerId,
		phase = PHASE_SCAN,
		queue = { candidate.startIndex },
		queueHead = 1,
		visited = { [candidate.startIndex] = true },
		region = {},
		validationCursor = 1,
		annexCursor = 1,
	}
end

function TerritoryAnnexation:_popCandidate()
	while self._candidateHead <= #self._candidateQueue do
		local candidate = self._candidateQueue[self._candidateHead]
		self._candidateHead += 1
		self._queuedCandidateCount = math.max(0, self._queuedCandidateCount - 1)
		local ownerSeeds = self._queuedSeeds[candidate.ownerId]
		if ownerSeeds then ownerSeeds[candidate.startIndex] = nil end
		if not self:_isSeedActive(candidate.ownerId, candidate.startIndex) then return candidate end
	end
	self._candidateQueue = {}
	self._candidateHead = 1
	return nil
end

function TerritoryAnnexation:_compactCandidateQueue()
	if self._candidateHead <= 1024 or self._candidateHead <= #self._candidateQueue / 2 then return end
	local compacted = {}
	for index = self._candidateHead, #self._candidateQueue do
		table.insert(compacted, self._candidateQueue[index])
	end
	self._candidateQueue = compacted
	self._candidateHead = 1
end

function TerritoryAnnexation:_activateJobs()
	while #self._activeJobs < self._maxActiveJobs do
		local candidate = self:_popCandidate()
		if candidate == nil then break end
		local job = self:_newJob(candidate)
		if job then table.insert(self._activeJobs, job) end
	end
end

function TerritoryAnnexation:_scanOne(job): boolean
	if job.queueHead > #job.queue then
		if #job.region == 0 then return true end
		job.phase = PHASE_VALIDATE
		return false
	end
	local index = job.queue[job.queueHead]
	job.queueHead += 1
	local x, y = index % self._width, math.floor(index / self._width)
	if self._world:GetOwnerIdByIndex(index) == job.ownerId then return false end
	if not self:_isLand(x, y) then return true end
	table.insert(job.region, index)
	if #job.region > self._maxPocketCells then return true end

	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		if not self:_inBounds(nx, ny) or not self:_isLand(nx, ny) then
			-- Like OpenFront, shore- and map-edge-connected land is never auto-annexed.
			return true
		end
		if self._world:GetOwnerId(nx, ny) ~= job.ownerId then
			local neighborIndex = ny * self._width + nx
			if not job.visited[neighborIndex] then
				job.visited[neighborIndex] = true
				table.insert(job.queue, neighborIndex)
			end
		end
	end
	return false
end

function TerritoryAnnexation:_validateOne(job): boolean
	if job.validationCursor > #job.region then
		job.phase = PHASE_ANNEX
		return false
	end
	local index = job.region[job.validationCursor]
	job.validationCursor += 1
	if self._world:GetOwnerIdByIndex(index) == job.ownerId then return false end
	local x, y = index % self._width, math.floor(index / self._width)
	if not self:_isLand(x, y) then return true end
	for _, direction in DIRECTIONS do
		local nx, ny = x + direction.X, y + direction.Y
		if not self:_inBounds(nx, ny) or not self:_isLand(nx, ny) then return true end
		if self._world:GetOwnerId(nx, ny) ~= job.ownerId then
			local neighborIndex = ny * self._width + nx
			if not job.visited[neighborIndex] then return true end
		end
	end
	return false
end

function TerritoryAnnexation:_annexOne(job, annexed): boolean
	if job.annexCursor > #job.region then return true end
	local index = job.region[job.annexCursor]
	job.annexCursor += 1
	local currentOwnerId = self._world:GetOwnerIdByIndex(index)
	if currentOwnerId == job.ownerId then return false end
	local x, y = index % self._width, math.floor(index / self._width)
	local transferred = false
	if currentOwnerId == 0 then
		transferred = self._world:TryClaim(job.ownerId, x, y)
	elseif currentOwnerId ~= nil then
		transferred = self._world:TryTransfer(currentOwnerId, job.ownerId, x, y)
		if transferred then
			local previousSimulation = self._owners[currentOwnerId]
			if previousSimulation then previousSimulation:LoseConqueredCell(x, y) end
		end
	end
	if transferred then
		local simulation = self._owners[job.ownerId]
		if simulation then simulation:GainConqueredCell(x, y) end
		table.insert(annexed, index)
	end
	return false
end

function TerritoryAnnexation:_transferRegion(ownerId: number, region, annexed)
	local simulation = self._owners[ownerId]
	if simulation == nil then return end
	for _, index in region do
		local currentOwnerId = self._world:GetOwnerIdByIndex(index)
		if currentOwnerId == ownerId then continue end
		local x, y = index % self._width, math.floor(index / self._width)
		local transferred = false
		if currentOwnerId == 0 then
			transferred = self._world:TryClaim(ownerId, x, y)
		elseif currentOwnerId ~= nil then
			transferred = self._world:TryTransfer(currentOwnerId, ownerId, x, y)
			if transferred then
				local previousSimulation = self._owners[currentOwnerId]
				if previousSimulation then previousSimulation:LoseConqueredCell(x, y) end
			end
		end
		if transferred then
			simulation:GainConqueredCell(x, y)
			table.insert(annexed, index)
		end
	end
end

-- Combat can close one-to-few-cell pockets faster than the incremental annexation
-- queue can scan them. Resolve only small, nearby, unquestionably enclosed regions
-- synchronously so clients never receive transient enemy speckles. Large or open
-- regions remain on the normal budgeted path.
function TerritoryAnnexation:ResolveMicroPocketsAround(
	changedIndices,
	maxPocketCells: number?,
	workBudget: number?
): ({ number }, number)
	local pocketLimit = math.max(1, math.floor(maxPocketCells or self._immediateMaxPocketCells))
	local remainingWork = math.max(1, math.floor(workBudget or self._immediateWorkCells))
	local cellCount = self._width * self._height
	local candidateSet = {}
	local candidates = {}

	for _, changedIndex in changedIndices do
		if type(changedIndex) ~= "number" or changedIndex % 1 ~= 0
			or changedIndex < 0 or changedIndex >= cellCount then
			continue
		end
		local ownerId = self._world:GetOwnerIdByIndex(changedIndex)
		if not isOwnerId(ownerId) or self._owners[ownerId] == nil then continue end
		local x, y = changedIndex % self._width, math.floor(changedIndex / self._width)
		for _, direction in DIRECTIONS do
			local nx, ny = x + direction.X, y + direction.Y
			if not self:_inBounds(nx, ny) or not self:_isLand(nx, ny) then continue end
			local index = ny * self._width + nx
			if self._world:GetOwnerIdByIndex(index) == ownerId then continue end
			local key = ownerId * cellCount + index
			if not candidateSet[key] then
				candidateSet[key] = true
				table.insert(candidates, { ownerId = ownerId, index = index, key = key })
			end
		end
	end
	table.sort(candidates, function(a, b) return a.key < b.key end)

	local checkedByOwner = {}
	local annexed = {}
	local used = 0
	for _, candidate in candidates do
		if remainingWork <= 0 then break end
		local ownerId = candidate.ownerId
		local checked = checkedByOwner[ownerId]
		if checked == nil then
			checked = {}
			checkedByOwner[ownerId] = checked
		end
		if checked[candidate.index] or self._world:GetOwnerIdByIndex(candidate.index) == ownerId then
			continue
		end

		local queue = { candidate.index }
		local queueHead = 1
		local visited = { [candidate.index] = true }
		local region = {}
		local enclosed = true
		while queueHead <= #queue do
			if remainingWork <= 0 then
				enclosed = false
				break
			end
			local index = queue[queueHead]
			queueHead += 1
			remainingWork -= 1
			used += 1
			checked[index] = true
			if self._world:GetOwnerIdByIndex(index) == ownerId then continue end
			local x, y = index % self._width, math.floor(index / self._width)
			if not self:_isLand(x, y) then
				enclosed = false
				break
			end
			table.insert(region, index)
			if #region > pocketLimit then
				enclosed = false
				break
			end
			for _, direction in DIRECTIONS do
				local nx, ny = x + direction.X, y + direction.Y
				if not self:_inBounds(nx, ny) or not self:_isLand(nx, ny) then
					enclosed = false
					break
				end
				local neighborIndex = ny * self._width + nx
				if self._world:GetOwnerIdByIndex(neighborIndex) ~= ownerId
					and not visited[neighborIndex] then
					visited[neighborIndex] = true
					table.insert(queue, neighborIndex)
				end
			end
			if not enclosed then break end
		end

		if enclosed and queueHead > #queue and #region > 0 then
			self:_transferRegion(ownerId, region, annexed)
		end
	end
	table.sort(annexed)
	return annexed, used
end

function TerritoryAnnexation:_advanceJob(job, budget: number, annexed): (number, boolean)
	local used = 0
	while used < budget do
		local complete
		if job.phase == PHASE_SCAN then
			complete = self:_scanOne(job)
		elseif job.phase == PHASE_VALIDATE then
			complete = self:_validateOne(job)
		else
			complete = self:_annexOne(job, annexed)
		end
		used += 1
		if complete then return used, true end
	end
	return used, false
end

function TerritoryAnnexation:Step(cellBudget: number?, respectTimeBudget: boolean?): ({ number }, number)
	local budget = math.max(1, math.floor(cellBudget or self._cellBudget))
	local useTimeBudget = cellBudget == nil or respectTimeBudget == true
	local deadline = os.clock() + self._timeBudgetSeconds
	local annexed = {}
	local used = 0
	debug.profilebegin("TerritoryAnnexationStep")
	self:_activateJobs()
	while used < budget and #self._activeJobs > 0
		and (not useTimeBudget or used == 0 or os.clock() < deadline) do
		if self._roundRobinIndex > #self._activeJobs then self._roundRobinIndex = 1 end
		local job = self._activeJobs[self._roundRobinIndex]
		local slice = math.min(self._jobSliceCells, budget - used)
		local jobUsed, complete = self:_advanceJob(job, slice, annexed)
		used += jobUsed
		if complete then
			table.remove(self._activeJobs, self._roundRobinIndex)
			self:_activateJobs()
		else
			self._roundRobinIndex += 1
		end
	end
	self:_compactCandidateQueue()
	debug.profileend()
	self._lastWorkCount = used
	if #annexed > 0 then self:QueueChanges(annexed) end
	table.sort(annexed)
	return annexed, used
end

function TerritoryAnnexation:HasPendingWork(): boolean
	return #self._activeJobs > 0 or self._queuedCandidateCount > 0
end

function TerritoryAnnexation:GetPendingJobCount(): number
	return #self._activeJobs + self._queuedCandidateCount
end

function TerritoryAnnexation:GetLastWorkCount(): number return self._lastWorkCount end

-- Test/build compatibility helper. Runtime code must use QueueChanges plus budgeted Step.
function TerritoryAnnexation:ResolveAround(changedIndices): { number }
	self:QueueChanges(changedIndices)
	local annexed = {}
	local guard = 0
	while self:HasPendingWork() and guard < self._maxQueuedCandidates * 4 do
		guard += 1
		local batch = self:Step(math.max(self._cellBudget, self._maxPocketCells * 3 + 16))
		for _, index in batch do table.insert(annexed, index) end
	end
	table.sort(annexed)
	return annexed
end

return table.freeze(TerritoryAnnexation)
