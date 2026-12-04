-- Hoont.DailyHunt: bot mode that works through the daily mark (Mob Hunt) bills, ARR to Dawntrail (successor of the
-- original DHAM, DailyHuntAssistantMode). Setup mode reads the open Mobhunt bill windows (you page through them), Run mode kills the
-- targets: it teleports to the zone, flies to the spawn, and fights with the bot's own combat task. Bill layout and target
-- names come from the game data (Self.LoadGameData in the host file); spawn positions from the files in positions\ plus the ones the
-- mode sees while it runs ("learned", saved in settings).
-- Pure logic (matching, selection, state, chat) is in Hoont.DailyHunt.Core.lua; this file touches MINION.
-- Install: copy the Hoont.DailyHunt folder into <MINIONAPP>\Bots\FFXIVMinion64\LuaMods and reload Lua; choose the mode
-- Self.MODE_NAME (set in the host file) in the FFXIVMinion window. Elite (weekly) marks are shown, and hunted only with "Include elite marks".

-- ffxivminion keeps flags in g-prefixed globals (gAvoidAOE, ...), which the bot's helpers read.
---@diagnostic disable: lowercase-global
if _G.Hoont == nil then
	Hoont = {}
end
Hoont.DailyHunt = Hoont.DailyHunt or {}
local Self = Hoont.DailyHunt
local Core = Self.Core

Self.version = "0.3.0"
Self.mode = 1 -- 1 setup, 2 run, 3 explore (roam the zone and trace hunt targets, no hunting)
Self.AcceptFailures = {} -- "<board>: <status>" of accept runs that failed (Hoont.DailyHunt API)
Self.targetName = ""

-- Jobs offered by the job switch: names are FFXIV.JOBS keys.
Self.JOBS = { "WARRIOR", "PALADIN", "DARKKNIGHT", "GUNBREAKER", "WHITEMAGE", "SCHOLAR", "ASTROLOGIAN", "SAGE", "BARD", "MACHINIST",
	"DANCER", "BLACKMAGE", "SUMMONER", "REDMAGE", "BLUEMAGE", "PICTOMANCER", "DRAGOON", "REAPER", "VIPER", "MONK", "NINJA", "SAMURAI" }
Self.GCS = { "Adders", "Flames", "Maelstrom" }
Self.COMPANION = { "None", "Fate only", "All hunts" }
Self.LOCATIONS = { [132] = "Gridania", [129] = "Limsa", [130] = "Uldah", [418] = "Foundation", [628] = "Kugane", [819] = "The Crystarium",
	[962] = "Old Sharlayan", [1185] = "Tuliyollal" }
-- Hunt boards: territory, the spot next to the board (HW..EW from the original DHAM, DT measured in game), the board's
-- EObj id (entity contentid; from the game data, DT confirmed in game) and the menu lines of "accept bills" (0-based keys of
-- GetConversationList: one per tier, then "Nothing."). `confirmed` = the menu was seen in game; only those boards get a working
-- "accept bills" button.
-- The menu lines were recorded in game (all boards but Kugane, where the interact from 4.9 y got no menu;
-- the StB menu is the one seen at Rhalgr's Reach, the same board type).
local TIER_LINES = { [1] = 0, [2] = 1, [3] = 2, [4] = 3, nothing = 4 } -- level 1-3 + elite + "Nothing."
Self.BOARDS = {
	{ label = "ARR", gc = true, confirmed = true, lines = { [1] = 0, [4] = 1, nothing = 2 }, tip = "your Grand Company's hunt board (ARR)" }, -- regular + elite
	{ label = "HW", mapId = 418, pos = { x = 72.97, y = 23.98, z = 20.28 }, eobj = 2005909, confirmed = true, lines = TIER_LINES, tip = "the hunt board in Foundation (HW)" },
	{ label = "StB", mapId = 628, pos = { x = -30.26, y = 0.10, z = -43.22 }, eobj = 2008655, confirmed = true, lines = TIER_LINES, tip = "the hunt board in Kugane (StB)" },
	{ label = "ShB", mapId = 819, pos = { x = -84.60, y = 0.20, z = -90.72 }, eobj = 2010340, confirmed = true, lines = TIER_LINES, tip = "the hunt board in The Crystarium (ShB)" },
	{ label = "EW", mapId = 962, pos = { x = 29.58, y = -15.65, z = 100.22 }, eobj = 2012236, confirmed = true, lines = TIER_LINES, tip = "the hunt board in Old Sharlayan (EW)" },
	{ label = "DT", mapId = 1185, pos = { x = 24.31, y = -14.00, z = 134.19 }, eobj = 2014155, confirmed = true, lines = TIER_LINES, tip = "the hunt board in Tuliyollal (DT)" },
}
Self.GC_BOARDS = {
	[1] = { mapId = 132, pos = { x = -76.35, y = -0.50, z = 1.44 }, eobj = 2004439 },
	[2] = { mapId = 130, pos = { x = -150.89, y = 4.10, z = -93.64 }, eobj = 2004440 },
	[3] = { mapId = 128, pos = { x = 93.19, y = 40.25, z = 61.89 }, eobj = 2004438 },
}

local DEFAULTS = {
	IdleLocation = 130, GC = 1, MoveTimeout = 300, SaveHuntsState = true, FateLast = false, IncludeElite = false,
	JobSwitchEnabled = false, JobForFates = 13, JobForNonFatesHigh = 13, JobForNonFatesLow = 13, JobSwitchLevelBorder = 1,
	SummonCompanionMode = 1, LearnPositions = true, Debug = false,
	RoamTimeout = 600, ExploreMinutes = 15, TracePositions = true, ReplaceBills = false,
	EliteSearchTimeout = 600, FateWaitTimeout = 900, -- seconds, 0 = wait forever
	SpawnSpread = 80, PointDwell = 10, -- Dev Settings: y between spawn points learned in game; seconds to look at each point
	Expansions = {}, -- [ARR|HW|StB|ShB|EW|DT] = false switches one off; a missing key counts as on
}

-- Settings ------------------------------------------------------------------------------------------------------------------
-- Self.Settings (a table of the declared settings, saved as Settings.Hoont["DailyHunt" .. key]) comes from the host file, which is
-- loaded before this one. State (the hunts read from the bills) and Learned (spawn points seen in game) are data, not preferences:
-- Self.Saved / Self.Save keep them in the same store under the same prefix.
Self.HostInit(DEFAULTS)

local function savedStore()
	if Settings.Hoont == nil then
		Settings.Hoont = {}
	end
	return Settings.Hoont
end

function Self.Saved(key)
	return savedStore()["DailyHunt" .. key]
end

function Self.Save(key, value)
	savedStore()["DailyHunt" .. key] = value
end

-- Elite marks spawn on one of several points of a map. A target can have several spawn points (from the traces and learned
-- in game) and the mode searches them in turn, so elite hunting is on. With ELITE_SUPPORTED false the setting is greyed out and ignored.
Self.ELITE_SUPPORTED = true
function Self.IncludeElite() return Self.ELITE_SUPPORTED and Self.Settings.IncludeElite or false end

-- Expansions to hunt: { ARR = true, HW = true, StB = true, ShB = true, EW = true, DT = true }. A missing key or a
-- missing table counts as on, so existing users keep hunting everything.
function Self.Expansions()
	local saved = Self.Settings.Expansions
	local out = Core.allExpansions()
	if type(saved) == "table" then
		for key in pairs(out) do
			if saved[key] == false then
				out[key] = false
			end
		end
	end
	return out
end

function Self.SetExpansions(selection)
	Self.Settings.Expansions = selection -- the whole table is reassigned so the store persists it
end

function Self.Log(msg)
	if Self.Settings.Debug then
		d("[DailyHunt] " .. tostring(msg))
	end
end

-- Data ----------------------------------------------------------------------------------------------------------------------
--- Bill orders and target names from the game data (Self.LoadGameData in the host file), loaded once (retried every 10 s while it fails).
function Self.LoadData()
	if Self.orders then
		return true
	end
	if Self.nextDataTry and Now() < Self.nextDataTry then
		return false
	end
	local result, err, retryMs = Self.LoadGameData() -- the host: a load that is still running answers nil with a short retry time
	Self.nextDataTry = Now() + (retryMs or 10000)
	if not result then
		Self.dataError = err or "game data not available"
		return false
	end
	Self.orders, Self.targets, Self.index = result.orders, result.targets, Core.newIndex(result.targets)
	Self.place = Core.placeIndex(result.targets)
	Self.zones = {}
	for cid, info in pairs(Self.place) do Self.zones[cid] = info.territoryId end
	Self.dataError = nil
	Self.Log("data loaded: " .. tostring(Self.CountBills()) .. " bill types")
	return true
end

function Self.CountBills()
	local n = 0
	for _ in pairs(Self.orders or {}) do n = n + 1 end
	return n
end

-- Static positions: every *.lua file in <LuaMods>\Hoont.DailyHunt\positions, each `return { [BNpcName id] = { mapId, pos, ... } }`, loaded in
-- file name order (00_arr.lua ... 05_dt.lua, one per expansion, then 90_manual.lua) and merged; a later file overrides an earlier one for the same id. Drop an export of the position
-- trace (Settings → Export positions) in there as e.g. 80_extra.lua and reload Lua.
function Self.PositionsFolder() return (tostring(GetLuaModsPath()):gsub("[\\/]+$", "")) .. "\\Hoont.DailyHunt\\positions" end

--- Reads the positions folder into Hoont.DailyHunt.StaticPositions. Problems (unreadable files, bad entries) go to the console.
function Self.LoadStaticPositions()
	local folder = Self.PositionsFolder()
	local names = {}
	if FolderExists(folder) then
		for _, name in pairs(FolderList(folder, [[(.*)lua$]]) or {}) do
			if type(name) == "string" and name:lower():find("%.lua$") then
				names[#names + 1] = name:match("[^\\/]+$")
			end
		end
	end
	table.sort(names, function(a, b) return a:lower() < b:lower() end)
	local files = {}
	for _, name in ipairs(names) do
		local f = io.open(folder .. "\\" .. name, "rb")
		if f then
			files[#files + 1] = { name = name, text = f:read("*a") }
			f:close()
		else
			d("[Hoont.DailyHunt] cannot read positions file " .. name)
		end
	end
	local merged, problems = Core.mergePositionFiles(files)
	for _, p in ipairs(problems) do d("[Hoont.DailyHunt] positions: " .. p) end
	Self.StaticPositions = merged
	Self.positionFiles = #files
	Self.Log("static positions: " .. #files .. " file(s) in " .. folder)
	return merged
end

--- Re-reads the positions folder (after dropping in or editing a file). Returns the number of targets with a position and the number of files read.
function Self.ReloadPositions()
	Self.StaticPositions, Self.positions = nil, nil
	local total = 0
	for _ in pairs(Self.Positions()) do total = total + 1 end
	return total, Self.positionFiles or 0
end

local function copyPoint(p) return { x = p.x, y = p.y, z = p.z, n = p.n } end

--- Static + learned positions. A learned record fills a gap (target without a static position; `learned = true`), and its extra spawn
--- points are added to the target's points when they are in the same zone and farther than SpawnSpread from every static one.
--- FATE targets keep their one point.
function Self.Positions()
	if Self.positions then
		return Self.positions
	end
	if Self.StaticPositions == nil then
		Self.LoadStaticPositions()
	end
	local spread = Self.Settings.SpawnSpread or Core.SPAWN_SPREAD
	local merged = {}
	for id, p in pairs(Self.StaticPositions or {}) do merged[id] = p end
	for id, p in pairs(Self.Saved("Learned") or {}) do
		id = tonumber(id)
		if id and type(p) == "table" and type(p.pos) == "table" then
			local cur = merged[id]
			if cur == nil then
				local points = {}
				for _, q in ipairs(type(p.points) == "table" and p.points or {}) do
					if type(q) == "table" and q.x then
						points[#points + 1] = copyPoint(q)
					end
				end
				if points[1] == nil then
					points[1] = copyPoint(p.pos)
				end
				merged[id] = { mapId = p.mapId, pos = { x = p.pos.x, y = p.pos.y, z = p.pos.z }, points = points, learned = true }
			elseif cur.mapId == p.mapId and not cur.fateId and type(p.points) == "table" and p.points[1] then
				local points = {}
				for _, q in ipairs(Core.pointsOf(cur)) do points[#points + 1] = copyPoint(q) end
				for _, q in ipairs(p.points) do
					local far = type(q) == "table" and q.x ~= nil
					for _, k in ipairs(points) do
						if far and Core.dist3(k, q) <= spread then
							far = false
						end
					end
					if far and #points < Core.MAX_POINTS then
						points[#points + 1] = copyPoint(q)
					end
				end
				if #points > #Core.pointsOf(cur) then
					local copy = {}
					for k, v in pairs(cur) do copy[k] = v end
					copy.points, copy.learnedPoints = points, true
					merged[id] = copy
				end
			end
		end
	end
	Self.positions = merged
	return merged
end

--- Is the target (BNpcName id) on an elite bill? From the bill orders; elite points need one sighting, others two.
function Self.IsEliteTarget(contentId)
	if Self.eliteIds == nil and Self.orders and Self.targets then
		local ids = {}
		for billId, meta in pairs(Core.BILLS) do
			local bill = meta.elite and Self.orders[billId]
			for _, entries in pairs(bill and bill.orders or {}) do
				for _, e in ipairs(entries) do
					local t = Self.targets[e.target]
					if t and t.contentId then
						ids[t.contentId] = true
					end
				end
			end
		end
		Self.eliteIds = ids
	end
	return Self.eliteIds ~= nil and Self.eliteIds[contentId] == true
end

-- State ---------------------------------------------------------------------------------------------------------------------
function Self.State()
	if Self.state == nil then
		Self.state = Self.Settings.SaveHuntsState and Core.deserialize(Self.Saved("State")) or Core.newState()
	end
	return Self.state
end

function Self.SaveState()
	if not Self.Settings.SaveHuntsState then
		return
	end
	Self.Save("State", Core.serialize(Self.State())) -- reassigned so the nested table persists
end

--- Learns from a sighting at its spawn: a target without any position gets this one; a target that has positions in this zone gets a new
--- spawn point when the mark is seen farther than SpawnSpread from all of them (after 2 such sightings near each other, 1 for elite marks;
--- Core.learnPoint). FATE targets and other zones are left alone. Saved in Settings.Hoont.DailyHuntLearned.
function Self.Learn(contentId, mapId, pos)
	local learned = Self.Saved("Learned") or {}
	local key = tostring(contentId)
	local entry = Self.Positions()[contentId]
	if entry == nil then
		learned[key] = { mapId = mapId, pos = { x = pos.x, y = pos.y, z = pos.z }, points = { { x = pos.x, y = pos.y, z = pos.z, n = 1 } } }
	elseif entry.mapId ~= mapId or entry.fateId then
		return false
	else
		local L = learned[key]
		if type(L) ~= "table" or L.mapId ~= mapId then
			L = { mapId = mapId, pos = { x = entry.pos.x, y = entry.pos.y, z = entry.pos.z } }
		end
		if L.points == nil and entry.learned then
			L.points = { copyPoint(entry.pos) }
		end -- a record saved before spawn points existed (no points list yet)
		local minN = Self.IsEliteTarget(contentId) and 1 or Core.MIN_POINT_SIGHTINGS
		local added = Core.learnPoint(L, Core.pointsOf(entry), pos, Self.Settings.SpawnSpread, minN, Core.MAX_POINTS)
		learned[key] = L -- also when only a candidate changed
		if added then
			Self.Log("learned spawn point " .. (#Core.pointsOf(entry) + 1) .. " of " .. key .. string.format(" at %.0f %.0f %.0f", pos.x, pos.y, pos.z))
		end
	end
	Self.Save("Learned", learned) -- reassigned so the store persists it
	Self.positions = nil
	return true
end

-- Position trace ------------------------------------------------------------------------------------------
-- Every hunt target seen is appended (deduplicated within 15 y per target and zone) to
-- <LuaMods>\Hoont.DailyHunt\logs\Hoont.DailyHunt_positions_<date>.lua, one Lua table per line. The Settings button
-- "Export positions" turns the current trace into a positions file.
Self.trace = Core.newTrace()
Self.traceBuffer = {}
Self.sightings = {} -- this session's sightings, for the export button
Self.nextTraceFlush = 0

-- Self.LogFolder() and Self.TraceFile() come from the host file.
function Self.ExportFile() return Self.LogFolder() .. "\\Hoont.DailyHunt_positions_export.lua" end

--- The sighting record of an entity: position, level, FATE, name, HP percent and combat flag (a mark that was pulled is not at its spawn).
function Self.SightingOf(e, mapId)
	local hp = type(e.hp) == "table" and e.hp.percent or nil
	return { t = os.time(), id = e.contentid, map = mapId, x = e.pos.x, y = e.pos.y, z = e.pos.z, lv = e.level, fate = e.fateid, n = e.name,
		hp = type(hp) == "number" and hp or nil, combat = e.incombat }
end

function Self.Sighting(e, mapId)
	if not Self.Settings.TracePositions or not e.pos then
		return
	end
	local s = Self.SightingOf(e, mapId)
	if Core.addSighting(Self.trace, s) then
		Self.traceBuffer[#Self.traceBuffer + 1] = Core.formatSighting(s)
		Self.sightings[#Self.sightings + 1] = s
	end
end

-- Learning keeps its own 15 y dedup (independent of the trace setting), so one mark standing in view counts once.
Self.learnSeen = Core.newTrace()
function Self.LearnFrom(e, mapId)
	if not Self.Settings.LearnPositions or not e.pos then
		return
	end
	if e.fateid and e.fateid ~= 0 and Self.Positions()[e.contentid] ~= nil then
		return
	end -- a FATE mark only fills a gap: it never adds spawn points to a target that already has a position
	local s = Self.SightingOf(e, mapId)
	if Core.atSpawn(s) and Core.addSighting(Self.learnSeen, s) then
		Self.Learn(e.contentid, mapId, e.pos)
	end
end

function Self.FlushTrace()
	local buffer = Self.traceBuffer
	if #buffer == 0 or Self.traceFailed then
		return
	end
	Self.traceBuffer = {}
	local ok, err = pcall(function()
		local folder = Self.LogFolder()
		if not FolderExists(folder) then
			FolderCreate(folder)
		end
		local f, openErr = io.open(Self.TraceFile(), "a")
		if not f then
			error(openErr or "cannot open the trace file", 0)
		end
		f:write(table.concat(buffer, "\n"), "\n")
		f:close()
	end)
	if not ok then
		Self.traceFailed = true
		d("[Hoont.DailyHunt] position trace disabled until Lua reloads: " .. tostring(err))
	end
end

--- Writes the positions seen this session plus the learned ones as an export file. Returns the path, or nil and a message.
function Self.ExportPositions()
	local all = {}
	for _, s in ipairs(Self.sightings) do all[#all + 1] = s end
	for id, p in pairs(Self.Saved("Learned") or {}) do
		if type(p) == "table" and type(p.pos) == "table" then
			all[#all + 1] = { id = tonumber(id), map = p.mapId, x = p.pos.x, y = p.pos.y, z = p.pos.z }
		end
	end
	local summary = Core.summarize(all)
	if next(summary) == nil then
		return nil, "nothing to export yet"
	end
	-- mob names for the line comments: the loaded hunt targets (EN), else the name the sighting recorded
	local names = {}
	for _, s in ipairs(Self.sightings) do
		if s.id and type(s.n) == "string" then names[s.id] = s.n end
	end
	for _, t in pairs(Self.targets or {}) do
		if t.contentId and t.name then names[t.contentId] = t.name end
	end
	local ok, err = pcall(function()
		local folder = Self.LogFolder()
		if not FolderExists(folder) then
			FolderCreate(folder)
		end
		local f, openErr = io.open(Self.ExportFile(), "w")
		if not f then
			error(openErr or "cannot open the export file", 0)
		end
		f:write(Core.formatExport(summary, { "Hoont.DailyHunt positions export " .. os.date("%Y-%m-%d %H:%M:%S"), "copy into the mod's positions folder as e.g. 80_extra.lua (loaded in file name order, later wins) and reload Lua" }, names))
		f:close()
	end)
	if not ok then
		return nil, tostring(err)
	end
	return Self.ExportFile()
end

-- Reading the Mobhunt windows -------------------------------------------------------------------------------------------------
--- Reads every open Mobhunt window into the state. Returns the number of entries recorded.
function Self.ReadWindows()
	if not Self.LoadData() then
		return 0
	end
	local controls = GetControls()
	if type(controls) ~= "table" then
		return 0
	end
	local count, changed = 0, false
	for _, c in pairs(controls) do
		local name = tostring(c.name or "")
		local okOpen, isOpen = pcall(c.IsOpen, c)
		if name:lower():find("mobhunt", 1, true) and not (okOpen and isOpen == false) then -- a closed window may keep stale strings
			local strings = c:GetStrings()
			local okRaw, raw = pcall(c.GetRawData, c)
			if not okRaw or type(raw) ~= "table" then
				raw = GetControlRawData and GetControlRawData(name) or nil
			end -- the stock accessor, by name
			local parsed = type(strings) == "table" and Core.parseControl(Self.index, name, strings, raw)
			if parsed then
				local billId, row, ambiguous = Core.resolve(Self.orders, parsed)
				if billId then
					local before = Self.State().bills[billId].tasks[parsed.slot].targetId
					local t = Core.assign(Self.State(), billId, parsed.slot, row, Self.targets[row].contentId, parsed.name, ambiguous)
					if Self.run and Self.run.read then
						Self.run.read[billId .. ":" .. parsed.slot] = true
					end -- Api: slots read in this run
					if before ~= row then
						changed = true
					end
					-- the window's own completion flag beats the chat count: 1 = done, 0 = not (a new day's bill reads 0)
					if parsed.done ~= nil and t.isDone ~= parsed.done then
						t.isDone, changed = parsed.done, true
					end
					t.kills, t.needed = parsed.kills, parsed.needed -- progress for the bill list (not saved; refreshed whenever the window is read)
					count = count + 1
				else
					Self.Log("Mobhunt entry '" .. parsed.name .. "' slot " .. tostring(parsed.slot) .. " is in no known bill")
				end
			end
		end
	end
	if changed then
		Self.SaveState()
	end
	return count
end

-- Chat ----------------------------------------------------------------------------------------------------------------------
--- Marks the current hunt done when chat shows its final kill count. One kill count serves every bill holding the same BNpc.
function Self.CheckDone(hunt)
	local t = hunt and hunt.task
	if not t or t.isDone then
		return t ~= nil and t.isDone
	end
	local names = Core.namesOf(Self.targets, t.contentId, t.name)
	local lines = GetChatLines()
	if type(lines) ~= "table" then
		return false
	end
	for _, l in pairs(lines) do
		if type(l) == "table" and type(l.line) == "string" then
			local n, m = Core.parseKill(l.line, names)
			if n and n == m then
				Core.markDone(Self.State(), t.contentId)
				Self.SaveState()
				return true
			end
		end
	end
	return false
end

-- Mode class -------------------------------------------------------------------------------------------------------------
---@class HoontDailyHuntMode : ml_task
HoontDailyHuntMode = inheritsFrom(ml_task)
HoontDailyHuntMode.name = "HDH"

function HoontDailyHuntMode.Create()
	local newinst = inheritsFrom(HoontDailyHuntMode)
	newinst.valid = true
	newinst.completed = false
	newinst.subtask = nil
	newinst.auxiliary = false
	newinst.process_elements = {}
	newinst.overwatch_elements = {}
	newinst.name = "HDH"
	newinst.currentHunt = nil -- { task, billId, slot, position }
	newinst.huntStart = nil
	newinst.searchStart = nil
	Self.task = newinst
	return newinst
end

local function task() return Self.task end
local function aggroTarget() local _, e = next(EntityList("alive,aggro")); return e end

--- Gives a hunt up for this run: it is no longer chosen, and `why` is what the bill window and the API report.
local function giveUp(hunt, why)
	hunt.isBuggy, hunt.why = true, why
	Self.SaveState()
end

local function isElite(h) return h.billId ~= nil and Core.BILLS[h.billId] ~= nil and Core.BILLS[h.billId].elite == true end

local function fmtSeconds(s) return s % 60 == 0 and (tostring(s / 60) .. " min") or (tostring(s) .. " s") end

--- Adds the time since the last call to the hunt's wait total (a gap over 5 s is another activity, not waiting) and says whether
--- `limit` seconds are used up. limit 0 = never.
local function waitExceeded(hunt, limit)
	local now = os.clock()
	if hunt.waitLast and now - hunt.waitLast <= 5 then
		hunt.waited = (hunt.waited or 0) + (now - hunt.waitLast)
	end
	hunt.waitLast = now
	return limit > 0 and (hunt.waited or 0) > limit
end

--- Hunt marks in view: { [contentId] = entity }. Only entities that really are a hunt target (Core.isHuntMark: the BNpcName in its
--- bill zone; FATE marks in their FATE, others in none) are kept, traced and learned from. Also learns positions.
local function scanVisible()
	if Self.nextScan and Now() < Self.nextScan then
		return Self.visible or {}
	end
	Self.nextScan = Now() + 2000
	local visible = {}
	local list = EntityList("attackable,alive")
	if type(list) == "table" and Self.targets then
		local filter = Self.huntFilter
		if filter == nil then
			filter = Core.huntFilter(Self.targets)
			Self.huntFilter = filter
		end
		local map = Player.localmapid
		for _, e in pairs(list) do
			local cid = e.contentid
			if Core.isHuntMark(filter, cid, map, e.fateid) then
				visible[cid] = e
				Self.Sighting(e, Player.localmapid)
				Self.LearnFrom(e, Player.localmapid)
			end
		end
	end
	Self.visible = visible
	return visible
end

local function context()
	local visible = scanVisible()
	return {
		includeElite = Self.IncludeElite(), fateLast = Self.Settings.FateLast, positions = Self.Positions(), visible = visible,
		expansions = Self.Expansions(), zones = Self.zones,
		mapId = Player.localmapid, pos = Player.pos,
		fateActive = function(fateId, position)
			return fateId ~= nil and GetFateByID(fateId) ~= nil
		end,
	}
end

--- Hunts working: the open hunt currently chosen, re-evaluated when it's done, buggy or nil.
local function currentHunt()
	local t = task()
	local h = t.currentHunt
	if h and (h.task.isDone or h.task.isBuggy) then
		t.currentHunt, h = nil, nil
	end
	return h
end

local function chooseHunt()
	local t = task()
	if not Self.LoadData() then
		return nil
	end
	local h = Core.nextHunt(Self.State(), context())
	if h then
		t.currentHunt = h
		Self.targetName = h.task.name
	end
	return h
end

-- Overwatch: chat, deaths, off-mesh ---------------------------------------------------------------------------------------
local c_hdh_chat = inheritsFrom(ml_cause)
c_hdh_chat.throttle = 500
function c_hdh_chat:evaluate()
	local h = task() and task().currentHunt
	if h and Self.CheckDone(h) then
		local ct = ml_task_hub:CurrentTask()
		if ct and ct.name == "GRIND_COMBAT" and not aggroTarget() then
			ct.valid = false
			Player:ClearTarget()
			Player:Stop()
		end
	end
	return false
end
local e_hdh_chat = inheritsFrom(ml_effect)
function e_hdh_chat:execute() end

local c_hdh_death = inheritsFrom(ml_cause)
c_hdh_death.alive = true
function c_hdh_death:evaluate()
	local alive = Player.alive == true
	if c_hdh_death.alive and not alive then
		local h = task() and task().currentHunt
		if h then
			h.task.deaths = h.task.deaths + 1
			if h.task.deaths >= 2 then
				giveUp(h.task, "died twice")
			end
		end
	end
	c_hdh_death.alive = alive
	return false
end
local e_hdh_death = inheritsFrom(ml_effect)
function e_hdh_death:execute() end

-- Off the navmesh for 90 s: teleport out to the idle location.
local c_hdh_offmesh = inheritsFrom(ml_cause)
c_hdh_offmesh.throttle = 1000
c_hdh_offmesh.seconds = 0
function c_hdh_offmesh:evaluate()
	if Player.onmesh == false then
		c_hdh_offmesh.seconds = c_hdh_offmesh.seconds + 1
	else
		c_hdh_offmesh.seconds = 0
	end
	if c_hdh_offmesh.seconds >= 90 then
		c_hdh_offmesh.seconds = 0
		return true
	end
	return false
end
local e_hdh_offmesh = inheritsFrom(ml_effect)
function e_hdh_offmesh:execute()
	local mover = ffxiv_task_movetomap.Create()
	mover.destMapID = Self.Settings.IdleLocation
	ml_task_hub:Add(mover, REACTIVE_GOAL, TP_IMMEDIATE)
end

-- Giving up on a hunt: stuck while travelling, or no target found after a search.
local function failHunt(reason)
	local t = task()
	local h = t and t.currentHunt
	if not h then
		return
	end
	h.task.attempts = h.task.attempts + 1
	Self.Log("hunt '" .. h.task.name .. "' failed (" .. reason .. "), attempt " .. h.task.attempts)
	if h.task.attempts >= 2 then
		giveUp(h.task, "gave up after 2 attempts: " .. reason)
	end
	t.huntStart, t.searchStart, t.search = nil, nil, nil
	if Player:IsMoving() then
		Player:Stop()
	end
	local ct = ml_task_hub:CurrentTask()
	if ct and ct.name ~= "HDH" then
		ct.completed = true
	end
	e_hdh_offmesh:execute()
end

-- Spawn point route: a hunt whose position has several points visits them nearest-first, looks PointDwell seconds at each,
-- and starts over after the last. t.search = { contentId, mapId, n, current (index), visited = { [index] = true }, arrivedAt, loops }.
-- FATE hunts use their one point.
local function huntPoints(h)
	if h.fate and h.fate ~= 0 then
		return { h.position.pos }
	end
	return Core.pointsOf(h.position)
end

local function searchOf(h)
	local t = task()
	local pts = huntPoints(h)
	local s = t.search
	if s == nil or s.contentId ~= h.task.contentId or s.mapId ~= h.position.mapId or s.n ~= #pts then
		s = { contentId = h.task.contentId, mapId = h.position.mapId, n = #pts, visited = {}, loops = 0 }
		s.current = (Player.localmapid == h.position.mapId and Core.nextPoint(pts, s.visited, Player.pos)) or 1
		t.search = s
	end
	return s, pts
end

--- `p` on the navmesh: the closest mesh point when `p` is more than 2 y off it (a spawn point inside the terrain or a rock, e.g. an
--- older averaged point on a slope), else `p`. Only valid in `p`'s map. Returns the point and whether it moved.
local function meshPoint(p)
	local q = NavigationManager:GetClosestPointOnMesh(p)
	if type(q) == "table" and q.x and Core.dist3(p, q) > 2 then
		return { x = q.x, y = q.y, z = q.z }, true
	end
	return p, false
end

--- The point the hunt is heading for now, moved onto the navmesh (once per point and route).
local function searchPoint(h)
	local s, pts = searchOf(h)
	local p = pts[s.current] or h.position.pos
	if Player.localmapid ~= s.mapId then
		return p
	end
	s.mesh = s.mesh or {}
	local m = s.mesh[s.current]
	if m == nil then
		local moved
		m, moved = meshPoint(p)
		s.mesh[s.current] = m
		if moved then
			Self.Log(string.format("hunt '%s': spawn point %d (%.0f %.0f %.0f) is off the navmesh, using %.0f %.0f %.0f (%.1f y away)",
				h.task.name, s.current, p.x, p.y, p.z, m.x, m.y, m.z, Core.dist3(p, m)))
		end
	end
	return m
end

--- At the current point and nothing in view: after PointDwell seconds pick the next point. Returns "wait", "next" or "done" (every point
--- looked at in this loop; the visited set starts over).
local function stepRoute(h)
	local s, pts = searchOf(h)
	s.arrivedAt = s.arrivedAt or os.time()
	if os.difftime(os.time(), s.arrivedAt) < (Self.Settings.PointDwell or 10) then
		return "wait"
	end
	s.visited[s.current] = true
	s.arrivedAt = nil
	local nxt = Core.nextPoint(pts, s.visited, Player.pos)
	local result = "next"
	if nxt == nil then
		s.loops = s.loops + 1
		s.visited = { [s.current] = true }
		nxt = Core.nextPoint(pts, s.visited, Player.pos) or s.current
		s.visited = {}
		result = "done"
	end
	s.current = nxt
	Self.Log(string.format("hunt '%s': spawn point %d of %d (loop %d)", h.task.name, nxt, #pts, s.loops + 1))
	return result
end

--- "point k/n" of the current hunt for the status line, or nil (one point, no route).
function Self.SearchInfo()
	local t = task()
	local s, h = t and t.search, t and t.currentHunt
	if not s or not h or s.n < 2 or s.contentId ~= h.task.contentId then
		return nil
	end
	local seen = 0
	for _ in pairs(s.visited) do seen = seen + 1 end
	return string.format("spawn point %d/%d, loop %d", math.min(seen + 1, s.n), s.n, s.loops + 1)
end

local c_hdh_timeout = inheritsFrom(ml_cause)
c_hdh_timeout.throttle = 1000
function c_hdh_timeout:evaluate()
	local t = task()
	local h = t and t.currentHunt
	if h and t.huntStart and h.position and Player.localmapid == h.position.mapId and os.difftime(os.time(), t.huntStart) > Self.Settings.MoveTimeout then
		failHunt("move timeout")
	end
	return false
end
local e_hdh_timeout = inheritsFrom(ml_effect)
function e_hdh_timeout:execute() end

-- Process: hunt board, setup, aggro, choose, travel, job, fight ------------------------------------------------------------
local c_hdh_board = inheritsFrom(ml_cause)
function c_hdh_board:evaluate() return Self.mode == 1 and Self.HuntBoard ~= nil end
local e_hdh_board = inheritsFrom(ml_effect)
function e_hdh_board:execute()
	local board = Self.HuntBoard
	local sub
	if Player.localmapid ~= board.mapId then
		sub = ffxiv_task_movetomap.Create()
		sub.destMapID = board.mapId
		sub.pos = board.pos
	elseif board.pos == nil or math.distance2d(Player.pos, board.pos) <= 1.0 then
		Self.HuntBoard = nil
	else
		sub = ffxiv_task_movetopos.Create()
		sub.range = 1
		sub.pos = board.pos
	end
	if sub then
		task():AddSubTask(sub)
		c_useaethernet.used = true
	end
end

-- "Go" (bill window): travel to a mark's known spawn point in any mode, ahead of everything else. Self.GoTo = { name, mapId, pos (first
-- point), points, startedBot }. In the zone the nearest point is taken, moved onto the navmesh; arriving (within 5 y) ends it, and the
-- bot stops again when Go started it.
local c_hdh_goto = inheritsFrom(ml_cause)
function c_hdh_goto:evaluate() return Self.GoTo ~= nil end
local e_hdh_goto = inheritsFrom(ml_effect)
function e_hdh_goto:execute()
	local g = Self.GoTo
	local sub
	if Player.localmapid ~= g.mapId then
		sub = ffxiv_task_movetomap.Create()
		sub.destMapID = g.mapId
		sub.pos = g.pos
	else
		if g.dest == nil then
			local i = Core.nextPoint(g.points, {}, Player.pos) or 1
			g.dest = meshPoint(g.points[i] or g.pos)
			Self.Log(string.format("go: '%s' spawn point %d of %d at %.0f %.0f %.0f", g.name, i, #g.points, g.dest.x, g.dest.y, g.dest.z))
		end
		if Core.dist3(Player.pos, g.dest) <= 5 then
			Self.Log("go: arrived at '" .. g.name .. "'")
			Self.StopGoTo()
			return
		end
		sub = ffxiv_task_movetopos.Create()
		sub.task_fail_eval = function() return not Player.alive or Self.GoTo ~= g end
		sub.pos = g.dest
		sub.range = 3
		sub.noFly = g.noFly == true
		sub.remainMounted = true
	end
	task():AddSubTask(sub)
end

--- Starts the "Go" trip to target `t` (a bill task) with position entry `p`: selects this bot mode and starts the bot when needed.
function Self.StartGoTo(t, p)
	if gBotMode ~= Self.MODE_NAME then
		local index = GetKeyByValue(Self.MODE_NAME, gBotModeList)
		if not index then
			return
		end
		gBotModeIndex, gBotMode = index, Self.MODE_NAME
		ffxivminion.SwitchMode(Self.MODE_NAME) -- stops a running bot
	end
	local running = FFXIV_Common_BotRunning == true
	Self.GoTo = { name = t.name, contentId = t.contentId, mapId = p.mapId, pos = p.pos, points = Core.pointsOf(p), noFly = p.noFly,
		startedBot = not running }
	if running then
		local ct = ml_task_hub:CurrentTask()
		if ct and ct.name ~= "HDH" then
			ct.completed = true
		end
	else
		ml_global_information.ToggleRun()
	end
	Self.Log("go: travelling to '" .. t.name .. "' (map " .. tostring(p.mapId) .. ")")
end

--- Cancels the "Go" trip; stops the bot when Go started it.
function Self.StopGoTo()
	local g = Self.GoTo
	Self.GoTo = nil
	if g and g.startedBot and FFXIV_Common_BotRunning then
		ml_global_information.ToggleRun()
	end
end

-- "Go and accept bills" (button, setup mode): walk to the board, open each tier, read its pages, accept. The state machine is
-- Core.acceptStep; this is its game side.
local function openMobhunt()
	local controls = MGetControls and MGetControls() or GetControls()
	for k, c in pairs(type(controls) == "table" and controls or {}) do
		local name = type(k) == "string" and k or tostring(c.name or "")
		if name:lower():find("mobhunt", 1, true) and c:IsOpen() then
			return c, name
		end
	end
	return nil
end

function Self.AcceptEnv(b)
	return {
		now = os.clock,
		board = function()
			if Player.localmapid ~= b.mapId then
				return nil
			end
			local best
			for _, e in pairs(EntityList("contentid=" .. tostring(b.eobj)) or {}) do
				if best == nil or e.distance < best.distance then
					best = e
				end
			end
			return best
		end,
		near = function(e) return e.distance <= 4.5 end, -- no menu from 4.9 y at Kugane, one from 4.1 y
		travel = function()
			if Self.HuntBoard == nil then
				Self.HuntBoard = { mapId = b.mapId, pos = b.pos }
			end
		end,
		interact = function(e)
			Player:SetTarget(e.id)
			Player:Interact(e.id)
		end,
		menu = function() return IsControlOpen("SelectString") and table.valid(GetConversationList()) end,
		choose = function(line) SelectConversationLine(line) end,
		bill = function() return openMobhunt() ~= nil end,
		slots = function()
			local c = openMobhunt()
			local strings = c and c:GetStrings()
			return type(strings) == "table" and strings[Core.LAYOUT.slot] or nil
		end,
		useItem = function(itemId) Self.UseKeyItem(itemId) end,
		read = function() Self.ReadWindows() end,
		page = function()
			local c = openMobhunt()
			if c then
				c:DoAction(1)
			end
		end,
		accept = function()
			local c = openMobhunt()
			if c then
				c:DoAction(0)
			end
		end,
		yesno = function() return IsControlOpen("SelectYesno") end,
		answer = function(yes) UseControlAction("SelectYesno", yes and "Yes" or "No") end,
		closeBill = function()
			local _, name = openMobhunt()
			if name then
				UseControlAction(name, "Close")
			end
		end,
	}
end

--- The key item ids in the player's key item bag (2004) as a set.
function Self.HeldKeyItems()
	local held = {}
	local bag = Inventory:Get(2004)
	local list = bag and bag:GetList()
	for _, it in pairs(type(list) == "table" and list or {}) do held[it.id] = true end
	return held
end

--- Uses a bill key item: `item:Cast()` opens its Mobhunt window.
function Self.UseKeyItem(itemId)
	local bag = Inventory:Get(2004)
	local list = bag and bag:GetList()
	for _, it in pairs(type(list) == "table" and list or {}) do
		if it.id == itemId then
			return it:Cast()
		end
	end
	return false
end

--- The run for board `b` (an entry of Self.BOARDS): returns the resolved board and the run, or nil and a message when the board's menu
--- is unconfirmed. Bills whose key item is already in the bag are read through the item (no board trip); the others are accepted at
--- the board.
function Self.PlanAccept(b, held)
	if not b.confirmed then
		return nil, b.label .. ": the board's menu has not been seen in game yet, so accepting there is disabled"
	end
	if b.gc then -- ARR: the board of the chosen Grand Company
		local gc = Self.GC_BOARDS[Self.Settings.GC]
		b = { label = b.label, confirmed = true, lines = b.lines, tip = b.tip, mapId = gc.mapId, pos = gc.pos, eobj = gc.eobj }
	end
	held = held or Self.HeldKeyItems()
	local tiers, items = {}, {}
	for _, e in ipairs(Core.billsOfExpansion(b.label, Self.IncludeElite())) do
		if held[e.item] then
			items[#items + 1] = { tier = e.tier, item = e.item, billId = e.billId }
		elseif b.lines[e.tier] ~= nil then
			tiers[#tiers + 1] = e.tier
		end
	end
	return b, Core.newAccept(tiers, b.lines, Self.Settings.ReplaceBills, items)
end

--- Makes the head of the queue the current run.
local function nextAccept()
	local entry = table.remove(Self.AcceptQueue, 1)
	Self.AcceptBoard, Self.Accept, Self.HuntBoard = entry.board, entry.run, nil
	Self.acceptIndex = Self.acceptIndex + 1
end

--- Starts a run at one board (single-board use).
function Self.StartAccept(b)
	local board, run = Self.PlanAccept(b)
	if not board then
		Self.acceptMessage = run
		return false
	end
	Self.AcceptQueue, Self.AcceptSummary, Self.acceptIndex, Self.acceptTotal, Self.acceptMessage = { { board = board, run = run } }, {}, 0, 1, nil
	Self.AcceptFailures = {}
	nextAccept()
	return true
end

--- "Accept all bills": one run per checked expansion, in order. Expansions whose bills are all held as key items need no trip to a
--- board, so they go first.
function Self.StartAcceptAll()
	local held = Self.HeldKeyItems()
	local queue = {}
	for _, b in ipairs(Self.BOARDS) do
		if Core.expansionOn(Self.Expansions(), b.label) then
			local board, run = Self.PlanAccept(b, held)
			if board then
				queue[#queue + 1] = { board = board, run = run, trip = #run.tiers > 0 and 1 or 0, order = #queue }
			end
		end
	end
	if #queue == 0 then
		Self.acceptMessage = "no expansion is checked, so there is nothing to accept"
		return false
	end
	table.sort(queue, function(x, y)
		if x.trip ~= y.trip then
			return x.trip < y.trip
		end
		return x.order < y.order
	end)
	Self.AcceptQueue, Self.AcceptSummary, Self.acceptIndex, Self.acceptTotal, Self.acceptMessage = queue, {}, 0, #queue, nil
	Self.AcceptFailures = {}
	nextAccept()
	return true
end

--- Is every hunt read from this bill done? false when nothing was read from it.
local function billFinished(billId)
	local bill = Self.State().bills[billId]
	local read = 0
	for _, t in ipairs(bill and bill.tasks or {}) do
		if t.targetId then
			if not t.isDone then
				return false
			end
			read = read + 1
		end
	end
	return read > 0
end

--- After a run read held bills from their key items: a bill whose hunts are all done is not in progress (usually yesterday's), so it is
--- taken again at the board, replacing it, and then read once more from its key item (when the board turns the bill down as already
--- accepted today, its window may not carry the done flags; the key item read is the one that counts). Bills with a hunt left are in progress and kept. Queues the two runs first; returns their count.
local function queueFinishedBills(a, board)
	if a.recheck or not board.lines then
		return 0
	end
	local tiers, items = {}, {}
	for _, it in ipairs(a.items) do
		if a.results[it.tier] == "read" and it.billId and board.lines[it.tier] ~= nil and billFinished(it.billId) then
			tiers[#tiers + 1], items[#items + 1] = it.tier, it
		end
	end
	if #tiers == 0 then
		return 0
	end
	local take = Core.newAccept(tiers, board.lines, true, {})
	local reread = Core.newAccept({}, board.lines, false, items)
	take.recheck, reread.recheck = true, true
	table.insert(Self.AcceptQueue, 1, { board = board, run = reread })
	table.insert(Self.AcceptQueue, 1, { board = board, run = take })
	Self.acceptTotal = (Self.acceptTotal or 0) + 2
	Self.Log(board.label .. ": held bills of tier " .. table.concat(tiers, ", ") .. " are finished, taking new ones at the board")
	return 2
end

local c_hdh_accept = inheritsFrom(ml_cause)
c_hdh_accept.throttle = 250
function c_hdh_accept:evaluate() return Self.mode == 1 and Self.Accept ~= nil and Self.HuntBoard == nil end
local e_hdh_accept = inheritsFrom(ml_effect)
function e_hdh_accept:execute()
	local a = Self.Accept
	local ok, err = pcall(Core.acceptStep, a, Self.AcceptEnv(Self.AcceptBoard))
	if not ok then
		a.done, a.failed, a.status = true, true, "error: " .. tostring(err)
	end
	if a.done then
		local parts = {}
		for tier, r in pairs(a.results) do parts[#parts + 1] = "tier " .. tostring(tier) .. " " .. r end
		table.sort(parts)
		local line = Self.AcceptBoard.label .. ": " .. a.status .. (#parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or "")
		Self.Log("accept bills at " .. line)
		if a.failed then
			Self.AcceptFailures[#Self.AcceptFailures + 1] = line
		end
		Self.AcceptSummary[#Self.AcceptSummary + 1] = line
		Self.Accept = nil
		if not a.failed then
			queueFinishedBills(a, Self.AcceptBoard)
		end
		if #Self.AcceptQueue > 0 then
			nextAccept()
		else
			Self.AcceptLast = Self.AcceptSummary
		end
	end
end
local c_hdh_setup = inheritsFrom(ml_cause)
c_hdh_setup.throttle = 1000
function c_hdh_setup:evaluate() return Self.mode == 1 end
local e_hdh_setup = inheritsFrom(ml_effect)
function e_hdh_setup:execute() Self.ReadWindows() end

local c_hdh_aggro = inheritsFrom(ml_cause)
function c_hdh_aggro:evaluate() return Self.mode >= 2 and (aggroTarget() ~= nil or IsPlayerCasting()) end
local e_hdh_aggro = inheritsFrom(ml_effect)
function e_hdh_aggro:execute()
	local id = next(EntityList("alive,aggro"))
	if id == nil then
		-- casting without aggro (teleport channel excepted): jump to cancel
		if IsPlayerCasting() and not IsMounting() and Player.castinginfo.channelingid ~= 5 then
			Player:Jump()
		end
	else
		local fight = ffxiv_task_grindCombat.Create()
		fight.targetid = id
		ml_task_hub:Add(fight, REACTIVE_GOAL, TP_IMMEDIATE)
	end
end

local c_hdh_choose = inheritsFrom(ml_cause)
c_hdh_choose.throttle = 500
function c_hdh_choose:evaluate()
	if Self.mode ~= 2 then
		return false
	end
	local h = currentHunt()
	if h then
		return false
	end
	return Core.nextHunt(Self.State(), context()) ~= nil
end
local e_hdh_choose = inheritsFrom(ml_effect)
function e_hdh_choose:execute() chooseHunt() end

local c_hdh_map = inheritsFrom(ml_cause)
function c_hdh_map:evaluate()
	if Self.mode ~= 2 then
		return false
	end
	local h = currentHunt()
	local zone = h and Core.zoneOf(h)
	return zone ~= nil and Player.localmapid ~= zone and CanAccessMap(zone)
end
local e_hdh_map = inheritsFrom(ml_effect)
function e_hdh_map:execute()
	local h = currentHunt()
	local sub = ffxiv_task_movetomap.Create()
	sub.task_fail_eval = function() return (not Player.alive or next(EntityList("alive,aggro")) ~= nil) end
	sub.pos = h.position and h.position.pos or nil -- a zone-only hunt: just get to the zone
	sub.destMapID = Core.zoneOf(h)
	task():AddSubTask(sub)
end

local function wantedJob(h)
	local S = Self.Settings
	local job = function(i) return FFXIV.JOBS[Self.JOBS[i]] end
	if h.fate and h.fate ~= 0 then
		return job(S.JobForFates)
	end
	local level = h.level -- remembered when the target was first seen
	if level ~= nil and level < S.JobSwitchLevelBorder then
		return job(S.JobForNonFatesLow)
	end
	return job(S.JobForNonFatesHigh)
end

local c_hdh_job = inheritsFrom(ml_cause)
c_hdh_job.job = nil
function c_hdh_job:evaluate()
	if Self.mode ~= 2 or not Self.Settings.JobSwitchEnabled or aggroTarget() then
		return false
	end
	local h = currentHunt()
	if not h then
		return false
	end
	local vis = Self.visible and Self.visible[h.task.contentId]
	if vis and h.level == nil then
		h.level = vis.level
	end
	local want = wantedJob(h)
	if want ~= nil and Player.job ~= want then
		c_hdh_job.job = want
		return true
	end
	return false
end
local e_hdh_job = inheritsFrom(ml_effect)
function e_hdh_job:execute()
	-- a soul crystal in the armoury is equipped first (it picks the job); otherwise switch with the bot's switch-class task
	local bag = Inventory:Get(3400)
	local crystal
	for _, i in pairs(bag and bag:GetList() or {}) do
		if i.canequip then
			crystal = i
		end
	end
	if crystal then
		crystal:Move(1000, 13)
		return
	end
	local sub = ffxiv_misc_switchclass.Create()
	sub.class = c_hdh_job.job
	sub.task_complete_eval = function(s)
		if Player.job ~= s.class then
			if Busy() or Player.incombat then
				return false
			end
			local canSwitch = CanSwitchToClass(s.class)
			if canSwitch then
				return false
			end
		end
		if c_recommendequip:evaluate() then
			e_recommendequip:execute()
			return false
		end
		return true
	end
	gAutoEquip = true
	task():AddSubTask(sub)
end

-- The mark of a non-FATE hunt in view and reachable in its zone (Self.NearestTarget), checked at most every 500 ms. A move to a spawn
-- point or a roaming point stops as soon as this finds one, and the hunt element then fights it.
local sight = { contentId = nil, nextAt = 0, mark = nil }
local function markInSight(h)
	if not h or (h.fate and h.fate ~= 0) then
		return nil
	end
	local zone = Core.zoneOf(h)
	if zone ~= nil and zone ~= Player.localmapid then
		return nil
	end
	local cid, now = h.task.contentId, Now()
	if sight.contentId == cid and now < sight.nextAt then
		return sight.mark
	end
	sight.contentId, sight.nextAt, sight.mark = cid, now + 500, Self.NearestTarget(cid)
	return sight.mark
end

--- A task_fail_eval for a move of hunt `h`: `base()` (the move's own reasons to stop, may be nil) or the mark coming into view.
local function stopOnSight(h, base)
	return function()
		if base and base() then
			return true
		end
		local mark = markInSight(h)
		if mark then
			Self.Log(string.format("hunt '%s': target seen %.0f y away while moving, engaging", h.task.name, mark.distance2d or 0))
			return true
		end
		return false
	end
end

local function aggroOrDead()
	local aggro = aggroTarget()
	return (not Player.alive or (aggro ~= nil and aggro.hp.percent < 100))
end

-- far from the spawn (scanner range ~120) or the FATE has not popped yet: fly there first; not when the mark is already in view
local c_hdh_move = inheritsFrom(ml_cause)
function c_hdh_move:evaluate()
	if Self.mode ~= 2 then
		return false
	end
	local h = currentHunt()
	if not h or not h.position or Player.localmapid ~= h.position.mapId then
		return false
	end
	if markInSight(h) then
		return false
	end
	local p = searchPoint(h)
	local dist = Core.dist3(Player.pos, p)
	local popped = h.fate and h.fate ~= 0 and GetFateByID(h.fate) ~= nil
	return dist > 120 or (h.fate and h.fate ~= 0 and not popped and dist > 20)
end
local e_hdh_move = inheritsFrom(ml_effect)
function e_hdh_move:execute()
	local t, h = task(), currentHunt()
	t.huntStart = os.time()
	local sub = ffxiv_task_movetopos.Create()
	sub.task_fail_eval = stopOnSight(h, aggroOrDead)
	sub.pos = searchPoint(h)
	sub.range = 1
	sub.noFly = h.position.noFly == true
	sub.remainMounted = false
	t:AddSubTask(sub)
end

-- the kill: a FATE hunt hands over to the bot's FATE task; others fight the nearest reachable mark with the combat task
local c_hdh_hunt = inheritsFrom(ml_cause)
function c_hdh_hunt:evaluate()
	if Self.mode ~= 2 then
		return false
	end
	local h = currentHunt()
	if not h then
		return false
	end
	local zone = Core.zoneOf(h)
	return zone == nil or Player.localmapid == zone
end
local e_hdh_hunt = inheritsFrom(ml_effect)
function e_hdh_hunt:execute()
	local t, h = task(), currentHunt()
	t.huntStart = nil
	local pos = h.position
	if h.fate and h.fate ~= 0 and pos then
		local fate = GetFateByID(h.fate) or (pos.chainFateId and GetFateByID(pos.chainFateId)) or (pos.chainFateId2 and GetFateByID(pos.chainFateId2))
		if fate then
			h.task.waited, h.task.waitLast = nil, nil
			local sub = ffxiv_task_fate.Create()
			sub.fateid = fate.id
			sub.fatePos = { x = fate.x, y = fate.y, z = fate.z }
			t:AddSubTask(sub)
		elseif waitExceeded(h.task, Self.Settings.FateWaitTimeout) then
			-- the FATE has not popped within the wait limit: give the hunt up (0 = wait forever)
			giveUp(h.task, "timed out waiting " .. fmtSeconds(Self.Settings.FateWaitTimeout) .. " for its FATE")
			Self.Log("hunt '" .. h.task.name .. "': " .. h.task.why)
			t.currentHunt = nil
		else
			t.currentHunt = nil
			chooseHunt()
		end
		return
	end
	local target = Self.NearestTarget(h.task.contentId)
	if target then
		t.searchStart, h.task.searchSince = nil, nil
		local dist = target.distance2d or 0
		if Player.ismounted and dist < 30 then
			Dismount()
		end
		local fight = ffxiv_task_grindCombat.Create()
		fight.targetid = target.id
		t:AddSubTask(fight)
		return
	end
	-- an elite mark that stays unseen is given up at once after the search limit (0 = search forever): no second attempt
	if isElite(h) then
		h.task.searchSince = h.task.searchSince or os.time()
		local limit = Self.Settings.EliteSearchTimeout
		if limit > 0 and os.difftime(os.time(), h.task.searchSince) > limit then
			giveUp(h.task, "not found after " .. fmtSeconds(limit) .. " of searching (elite)")
			Self.Log("hunt '" .. h.task.name .. "': " .. h.task.why)
			t.currentHunt, t.roam, t.searchStart = nil, nil, nil
			return
		end
	end
	-- nothing in view and no known position: roam the zone (sub-area positions of other targets first, then random navmesh points)
	if not pos and Self.Roam(h) then
		return
	end
	-- nothing in view: go to the spawn point, wait there for a respawn, give up after a while
	local spot = pos and searchPoint(h)
	if spot and Core.dist3(Player.pos, spot) > 8 then
		t.huntStart = os.time()
		local sub = ffxiv_task_movetopos.Create()
		sub.task_fail_eval = stopOnSight(h, function() return not Player.alive end)
		sub.pos = spot
		sub.range = 3
		sub.noFly = pos.noFly == true
		sub.remainMounted = false
		t:AddSubTask(sub)
		return
	end
	t.searchStart = t.searchStart or os.time()
	-- several spawn points: look PointDwell s at each, nearest next; a normal hunt fails once every point was looked at and
	-- 120 s have passed, an elite one loops until the elite search limit above
	if pos and #huntPoints(h) > 1 then
		local step = stepRoute(h)
		if step == "done" and not isElite(h) and os.difftime(os.time(), t.searchStart) > 120 then
			failHunt("no target found at any of " .. #huntPoints(h) .. " spawn points")
			return
		end
		t:SetDelay(step == "wait" and 1000 or 100)
		return
	end
	if isElite(h) then
		t:SetDelay(1000) -- the elite search limit above decides when to stop
	elseif os.difftime(os.time(), t.searchStart) > 120 then
		failHunt("no target found")
	else
		t:SetDelay(1000)
	end
end

-- Roaming ------------------------------------------------------------------------------------------------------------------
local function farFromAll(list, p, dist)
	for _, v in ipairs(list) do
		if Core.dist3(v, p) < dist then
			return false
		end
	end
	return true
end

--- Starts a move to the next place worth looking at: Core.roamPoints, else a random navmesh point 60-140 y around the player.
--- `visited` is the list of places already tried. Returns the point, or nil when the navmesh gives none.
local function nextRoamPoint(visited, want)
	local pts = Core.roamPoints(Self.place or {}, Self.Positions(), want)
	if pts[1] then
		return pts[1]
	end
	local P = Player.pos
	for _ = 1, 8 do
		local p = NavigationManager:GetRandomPointOnCircle(P.x, P.y, P.z, 60, 140)
		if type(p) == "table" and p.x and farFromAll(visited, p, 40) then
			return { x = p.x, y = p.y, z = p.z }
		end
	end
	return nil
end

--- One roaming step for a hunt without a position. Returns true when a move was started or the hunt was given up, false when the
--- caller should fall through to the normal wait.
function Self.Roam(h)
	local t = task()
	local cid = h.task.contentId
	local r = t.roam
	if r == nil or r.contentId ~= cid or r.mapId ~= Player.localmapid then
		r = { contentId = cid, mapId = Player.localmapid, visited = {}, started = os.time() }
		t.roam = r
	end
	if not isElite(h) and os.difftime(os.time(), r.started) > Self.Settings.RoamTimeout then -- elite marks: EliteSearchTimeout
		t.roam = nil
		failHunt("not found while roaming")
		return true
	end
	if #r.visited == 0 or farFromAll(r.visited, Player.pos, 20) then
		r.visited[#r.visited + 1] = { x = Player.pos.x, y = Player.pos.y, z = Player.pos.z }
	end
	local info = Self.place and Self.place[cid]
	local p = nextRoamPoint(r.visited, { mapId = Player.localmapid, placeNameId = info and info.placeNameId, pos = Player.pos, visited = r.visited })
	if not p then
		return false
	end
	r.visited[#r.visited + 1] = p
	Self.Log("roaming for '" .. h.task.name .. "' to " .. string.format("%.0f %.0f %.0f", p.x, p.y, p.z))
	local sub = ffxiv_task_movetopos.Create()
	sub.task_fail_eval = stopOnSight(h, aggroOrDead)
	sub.pos = p
	sub.range = 3
	sub.remainMounted = false
	t:AddSubTask(sub)
	return true
end

--- The nearest reachable living mark with this contentId that is not part of a FATE.
function Self.NearestTarget(contentId)
	local list = EntityList("alive,attackable,contentid=" .. tostring(contentId))
	local best, bestDist = nil, math.huge
	for _, e in pairs(list or {}) do
		if e.distance2d < bestDist and (e.fateid == nil or e.fateid == 0 or GetFateByID(e.fateid) == nil) and NavigationManager:IsReachable(e.pos) then
			best, bestDist = e, e.distance2d
		end
	end
	return best
end

-- Explore mode: roam the current zone on random navmesh points (at least 80 y from earlier ones) for ExploreMinutes, so the position
-- trace sees the hunt targets of the zone. Nothing is hunted; whatever aggroes is fought by the aggro element.
local c_hdh_explore = inheritsFrom(ml_cause)
c_hdh_explore.throttle = 1000
function c_hdh_explore:evaluate() return Self.mode == 3 and aggroTarget() == nil and not IsPlayerCasting() end
local e_hdh_explore = inheritsFrom(ml_effect)
function e_hdh_explore:execute()
	local t = task()
	local x = t.explore
	if x == nil or x.mapId ~= Player.localmapid then
		x = { mapId = Player.localmapid, visited = {}, started = os.time() }
		t.explore = x
		Self.Log("exploring map " .. tostring(x.mapId))
	end
	if os.difftime(os.time(), x.started) > Self.Settings.ExploreMinutes * 60 then
		t.explore = nil
		Self.FlushTrace()
		Self.mode = 1
		ml_global_information.ToggleRun()
		d("[Hoont.DailyHunt] explore finished: " .. tostring(Self.trace.count) .. " positions traced this session")
		return
	end
	local P = Player.pos
	if #x.visited == 0 then
		x.visited[1] = { x = P.x, y = P.y, z = P.z }
	end
	local target
	for _ = 1, 12 do
		local p = NavigationManager:GetRandomPointOnCircle(P.x, P.y, P.z, 80, 200)
		if type(p) == "table" and p.x and farFromAll(x.visited, p, 80) then
			target = { x = p.x, y = p.y, z = p.z } break
		end
	end
	if not target then
		x.visited = { { x = P.x, y = P.y, z = P.z } } -- the nearby navmesh is used up: start over from here
		t:SetDelay(1000)
		return
	end
	x.visited[#x.visited + 1] = target
	local sub = ffxiv_task_movetopos.Create()
	sub.task_fail_eval = function() return not Player.alive end
	sub.pos = target
	sub.range = 5
	sub.remainMounted = false
	t:AddSubTask(sub)
end

-- every hunt done (or none selectable): wait at the idle location, then stop the bot
local c_hdh_idle = inheritsFrom(ml_cause)
function c_hdh_idle:evaluate()
	if Self.mode ~= 2 or currentHunt() then
		return false
	end
	if Core.nextHunt(Self.State(), context()) then
		return false
	end
	if Player.localmapid == Self.Settings.IdleLocation then
		ml_global_information.ToggleRun()
		return false
	end
	return true
end
local e_hdh_idle = inheritsFrom(ml_effect)
function e_hdh_idle:execute()
	local sub = ffxiv_task_movetomap.Create()
	sub.destMapID = Self.Settings.IdleLocation
	task():AddSubTask(sub)
end

function HoontDailyHuntMode:Init()
	Self.HuntBoard = nil
	local function over(name, c, e, prio) self:add(ml_element:create(name, c, e, prio), self.overwatch_elements) end
	local function proc(name, c, e, prio) self:add(ml_element:create(name, c, e, prio), self.process_elements) end
	over("hdhDeathCount", c_hdh_death, e_hdh_death, 500)
	over("hdhDead", c_dead, e_dead, 200)
	over("hdhOffmesh", c_hdh_offmesh, e_hdh_offmesh, 100)
	over("hdhTimeout", c_hdh_timeout, e_hdh_timeout, 80)
	over("hdhChat", c_hdh_chat, e_hdh_chat, 40)
	proc("hdhGoTo", c_hdh_goto, e_hdh_goto, 460)
	proc("hdhBoard", c_hdh_board, e_hdh_board, 450)
	proc("hdhAccept", c_hdh_accept, e_hdh_accept, 440)
	proc("hdhSetup", c_hdh_setup, e_hdh_setup, 400)
	proc("hdhAggro", c_hdh_aggro, e_hdh_aggro, 390)
	proc("hdhChoose", c_hdh_choose, e_hdh_choose, 370)
	proc("hdhMap", c_hdh_map, e_hdh_map, 350)
	proc("hdhJob", c_hdh_job, e_hdh_job, 300)
	proc("hdhMove", c_hdh_move, e_hdh_move, 250)
	proc("hdhExplore", c_hdh_explore, e_hdh_explore, 120)
	proc("hdhHunt", c_hdh_hunt, e_hdh_hunt, 100)
	proc("hdhIdle", c_hdh_idle, e_hdh_idle, 50)
	-- the bot's grind/FATE helpers read these flags
	gAvoidAOE = true
	gGrindFatesOnly = false
	gGrindDoFates = false
	gGrindDoHuntlog = false
	gClaimFirst = false
	gFateKillAggro = true
	gGrindDoBossFates = true
	gGrindFatesNoMaxLevel = true
	gGrindFatesNoMinLevel = true
	gGrindAtmaMode = false
	gGrindLuminousMode = false
	self:AddTaskCheckCEs()
end

function HoontDailyHuntMode:task_complete_eval() return false end

function HoontDailyHuntMode:UIInit()
	return true
end

-- Companion: the stock c_companion is used as is while the mode is not selected; with it selected the summon rule follows the
-- mode's "Summon mode" (Fate only / All hunts). Swapped from Gameloop.Update, restored when another mode is selected.
Self.stockCompanion = c_companion
local c_hdh_companion = inheritsFrom(ml_cause)
function c_hdh_companion:evaluate()
	if Player.ismounted or IsMounting() or IsDismounting() or IsCompanionSummoned() or Player.castinginfo.lastcastid == 851 then
		return false
	end
	local h = task() and task().currentHunt
	local mode = Self.Settings.SummonCompanionMode
	if h and ((h.fate and h.fate ~= 0 and mode >= 2) or ((not h.fate or h.fate == 0) and mode == 3)) then
		local green = GetItem(4868)
		return green ~= nil and green:IsReady()
	end
	return false
end
local nextSwap = 0

--- For Hoont.DailyHunt API: the hunt Run mode would work on next (nil when none is left) and whether one is being worked on.
function Self.NextHunt()
	return Core.nextHunt(Self.State(), context())
end

function Self.HasCurrentHunt()
	local h = task() and task().currentHunt
	return h ~= nil and not (h.task.isDone or h.task.isBuggy)
end

function Self.MonitorMode(_, tick)
	if tick < nextSwap then
		return
	end
	nextSwap = tick + 1000
	local ok, err = pcall(Self.Update) -- the daily run of the public API (Hoont.DailyHunt.Api.lua)
	if not ok then
		Self.Warn("update:" .. tostring(err), "Update failed: %s", tostring(err))
	end
	if Self.stockCompanion == nil then
		Self.stockCompanion = c_companion
	end
	-- a "Go" trip ends when the bot is stopped by hand (once it had been seen running)
	if Self.GoTo then
		if FFXIV_Common_BotRunning then
			Self.GoTo.seenRunning = true
		elseif Self.GoTo.seenRunning then
			Self.GoTo = nil
		end
	end
	if gBotMode == Self.MODE_NAME then
		c_companion = c_hdh_companion
	elseif Self.stockCompanion then
		c_companion = Self.stockCompanion
	end
	-- passive recording: the position trace runs whatever bot mode is selected and even while the bot is stopped, so walking or
	-- flying a zone yourself (or running another bot mode) records the hunt targets seen. Setting "Trace positions" turns it off.
	if Self.Settings.TracePositions and Player and (Player.localmapid or 0) > 0 and Self.LoadData() then
		scanVisible()
	end
	if tick >= Self.nextTraceFlush then
		Self.nextTraceFlush = tick + 30000
		Self.FlushTrace()
	end
end
RegisterEventHandler("Gameloop.Update", Self.MonitorMode, "Hoont.DailyHunt.MonitorMode")

-- GUI -----------------------------------------------------------------------------------------------------------------------
local function setting(label, key, kind, a, b, tip)
	local S = Self.Settings
	local v, changed
	if kind == "check" then
		v, changed = GUI:Checkbox(label, S[key])
	elseif kind == "slider" then
		v, changed = GUI:SliderInt(label, S[key], a, b)
	elseif kind == "combo" then
		v, changed = GUI:Combo(label, S[key], a)
	end
	if changed then
		Self.Settings[key] = v
	end
	if tip and GUI:IsItemHovered() then
		GUI:SetTooltip(tip)
	end
	return changed
end

-- A header of the settings page; `section` (from Self.OpenSettings(name)) opens that one.
local function header(name, section, defaultOpen)
	if section == name then
		GUI:SetNextTreeNodeOpened(true, GUI.SetCond_Always)
	elseif defaultOpen then
		GUI:SetNextTreeNodeOpened(true, GUI.SetCond_Once)
	end
	return GUI:CollapsingHeader(name .. "##HDHset")
end

-- The settings page: General, Job Switch, Companion, Dev Settings. The host file shows it in the settings window, and the
-- mode's own Settings button opens it (Self.OpenSettings).
---@param section string? "General", "Job Switch", "Companion" or "Dev Settings"
function Self.DrawSettings(section)
	if header("General", section, true) then
		setting("Idle location##HDH", "IdleLocation", "combo", Self.LOCATIONS, nil, "Where to go after all hunts are done.")
		setting("Grand company##HDH", "GC", "combo", Self.GCS, nil, "Which board the ARR button goes to.")
		setting("Move timeout##HDH", "MoveTimeout", "slider", 30, 600, "Seconds of travel to a spawn before the hunt counts as stuck and the bot teleports out for a second try.")
		setting("Save state of hunts##HDH", "SaveHuntsState", "check", nil, nil, "Keep the hunt list across bot/Lua reloads (Reset clears it).")
		setting("Do FATE hunts last##HDH", "FateLast", "check", nil, nil, "Don't wait for a FATE hunt to pop while other hunts on the map are open.")
		if Self.ELITE_SUPPORTED then
			setting("Include elite marks##HDH", "IncludeElite", "check", nil, nil, "Also hunt the elite marks. The mode searches their known spawn points in turn (learned while you play, see Dev Settings), or roams the zone when none is known, up to the elite search limit.")
		else
			GUI:PushStyleColor(GUI.Col_Text, .5, .5, .5, 1)
			GUI:Checkbox("Include elite marks##HDH", false) -- greyed out, changes are ignored
			GUI:PopStyleColor(1)
			if GUI:IsItemHovered() then
				GUI:SetTooltip("Disabled: elite marks spawn on a wide range of points per map and there is no spawn data for them yet.")
			end
		end
		setting("Replace older bills##HDH", "ReplaceBills", "check", nil, nil, "When 'Go and accept bills' asks to replace bills you already hold, answer yes. Off: answer no and keep them.")
		setting("Learn spawn positions##HDH", "LearnPositions", "check", nil, nil, "Remember where hunt targets are seen, for targets without a known position.")
		setting("Roam timeout##HDH", "RoamTimeout", "slider", 60, 1800, "Seconds to search a zone for a mark without a known position before the hunt counts as failed.")
		setting("Elite search limit (s)##HDH", "EliteSearchTimeout", "slider", 0, 3600, "Seconds to look for an elite mark that is not in view before the hunt counts as failed (no second attempt). 0 = search forever.")
		setting("FATE wait limit (s)##HDH", "FateWaitTimeout", "slider", 0, 3600, "Seconds to wait for the FATE of a FATE hunt to appear before the hunt counts as failed. 0 = wait forever.")
		setting("Explore minutes##HDH", "ExploreMinutes", "slider", 1, 60, "How long Explore mode roams one zone before it stops the bot.")
		setting("Trace positions##HDH", "TracePositions", "check", nil, nil, "Write every hunt target sighting to logs\\Hoont.DailyHunt_positions_<date>.lua. Runs in the background whatever bot mode is selected, also while the bot is stopped.")
		if GUI:Button("Export positions##HDH", 150, 20) then
			local path, err = Self.ExportPositions()
			Self.exportMessage = path and ("Wrote " .. path) or ("Export failed: " .. tostring(err))
		end
		if GUI:IsItemHovered() then
			GUI:SetTooltip("Write the positions seen so far (this session's trace plus the learned ones) as a file to copy into the positions folder.")
		end
		GUI:SameLine()
		if GUI:Button("Reload positions##HDH", 150, 20) then
			local total, files = Self.ReloadPositions()
			Self.exportMessage = "Reloaded " .. total .. " positions from " .. files .. " file(s) in positions\\ (plus learned ones)"
		end
		if GUI:IsItemHovered() then
			GUI:SetTooltip("Re-read the *.lua files in the mod's positions folder without reloading Lua. Use it after dropping in an export file.")
		end
		if Self.exportMessage then
			GUI:Text(Self.exportMessage)
		end
		setting("Debug log##HDH", "Debug", "check", nil, nil, "Write the mode's decisions to the console.")
	end
	if header("Job Switch", section) then
		setting("Use job switch##HDH", "JobSwitchEnabled", "check")
		setting("FATE job##HDH", "JobForFates", "combo", Self.JOBS)
		setting("Low/High level##HDH", "JobSwitchLevelBorder", "slider", 1, 100, "Targets below this level use the low-level job.")
		setting("Low level job##HDH", "JobForNonFatesLow", "combo", Self.JOBS)
		setting("High level job##HDH", "JobForNonFatesHigh", "combo", Self.JOBS)
	end
	if header("Companion", section) then
		setting("Summon mode##HDH", "SummonCompanionMode", "combo", Self.COMPANION)
	end
	if header("Dev Settings", section) then
		if setting("Spawn point spread (y)##HDH", "SpawnSpread", "slider", 20, 200, "A mark seen farther than this from every known spawn point of its target becomes a new spawn point (after 2 sightings; 1 for elite marks). Applies to points learned in game; the shipped position files were built with a spread of 80. Keep it below the scan range (about 120 y).") then
			Self.positions = nil
		end
		setting("Wait per spawn point (s)##HDH", "PointDwell", "slider", 0, 60, "Seconds to look around at each spawn point of a target with several points before moving to the next one.")
	end
end

local function drawExpansions()
	local sel = Self.Expansions()
	GUI:Text("Expansions to hunt:")
	local changed = false
	for i, e in ipairs(Core.EXPANSIONS) do
		if i > 1 and i ~= 4 then
			GUI:SameLine()
		end
		local v, c = GUI:Checkbox(e.short .. "##HDHexp" .. e.key, sel[e.key])
		if c then
			sel[e.key], changed = v, true
		end
		if GUI:IsItemHovered() then
			GUI:SetTooltip(e.name)
		end
	end
	if GUI:Button("All##HDHexpall", 40, 20) then
		sel, changed = Core.allExpansions(), true
	end
	GUI:SameLine()
	if GUI:Button("None##HDHexpnone", 40, 20) then
		for key in pairs(sel) do sel[key] = false end
		changed = true
	end
	if changed then
		Self.SetExpansions(sel)
	end
	if not Core.anyExpansion(sel) then
		GUI:TextColored(1, .4, .4, 1, "No expansion selected: the run has nothing to hunt.")
	end
end

local billWindows = {}
local function drawBill(id)
	local meta, bill = Core.BILLS[id], Self.State().bills[id]
	local done, set, total = Core.counts(bill)
	local off = not Core.expansionOn(Self.Expansions(), meta.exp)
	if off then
		GUI:PushStyleColor(GUI.Col_Text, .6, .6, .6, 1)
	end
	local red, green = false, false
	for _, t in ipairs(bill.tasks) do
		if t.isBuggy then
			red = true
		end
	end
	if done > 0 and done == set then
		green = true
	end
	if red then
		GUI:PushStyleColor(GUI.Col_Button, .355, 0, 0, 72)
	end
	if green then
		GUI:PushStyleColor(GUI.Col_Button, 0, .355, 0, 72)
	end
	if GUI:Button(meta.label .. "##HDH" .. id, 280, 20) then
		billWindows[id] = not billWindows[id]
	end
	if red then
		GUI:PopStyleColor(1)
	end
	if green then
		GUI:PopStyleColor(1)
	end
	GUI:SameLine()
	GUI:Text(" " .. done .. " / " .. set .. " / " .. total .. (off and "  skipped (expansion off)" or (set == 0 and "  no bills" or "")))
	if off then
		GUI:PopStyleColor(1)
	end
	if not billWindows[id] then
		return
	end
	GUI:SetNextWindowPosCenter(GUI.SetCond_FirstUseEver)
	local _
	_, billWindows[id] = GUI:Begin(" " .. meta.label .. "##HDH" .. id, billWindows[id], GUI.WindowFlags_NoResize + GUI.WindowFlags_AlwaysAutoResize)
	GUI:Columns(6)
	GUI:SetColumnOffset(1, 20) GUI:SetColumnOffset(2, 220) GUI:SetColumnOffset(3, 285) GUI:SetColumnOffset(4, 340) GUI:SetColumnOffset(5, 395)
	GUI:SetColumnOffset(6, 445)
	for _, h in ipairs({ "#", "Name", "Position", "Done", "Failed", "" }) do GUI:Text(h) GUI:NextColumn() end
	GUI:Separator()
	for i, t in ipairs(bill.tasks) do
		GUI:Text(i .. " ") GUI:NextColumn()
		local progress = (t.needed and t.needed > 1 and not t.isDone and t.kills) and (" (" .. t.kills .. "/" .. t.needed .. ")") or ""
		GUI:Text(t.name .. progress .. (t.ambiguous and " ?" or "")) GUI:NextColumn()
		local p = t.contentId and Self.Positions()[t.contentId]
		local np = p and #Core.pointsOf(p) or 0
		GUI:Text(p and ((p.learned and " learned" or "  Yes ") .. (np > 1 and (" x" .. np) or "")) or (t.targetId and "  No  " or ""))
		if p and np > 1 and GUI:IsItemHovered() then
			GUI:SetTooltip(np .. " spawn points")
		end
		GUI:NextColumn()
		local v, changed = GUI:Checkbox("##HDHdone" .. id .. i, t.isDone)
		if changed and t.targetId then
			t.isDone = v
			Self.SaveState()
		end
		GUI:NextColumn()
		v, changed = GUI:Checkbox("##HDHbuggy" .. id .. i, t.isBuggy)
		if changed and t.targetId then
			t.isBuggy = v
			if not v then
				t.attempts, t.deaths, t.why = 0, 0, nil
			end
			Self.SaveState()
		end
		GUI:NextColumn()
		if p and t.targetId then
			local going = Self.GoTo ~= nil and Self.GoTo.contentId == t.contentId
			if GUI:Button((going and "Stop" or "Go") .. "##HDHgo" .. id .. i, 40, 20) then
				if going then
					Self.StopGoTo()
				else
					Self.StartGoTo(t, p)
				end
			end
			if GUI:IsItemHovered() then
				GUI:SetTooltip(going and "Stop travelling to this mark." or ("Travel to the known spawn point of " .. t.name
					.. (np > 1 and " (the nearest of " .. np .. " points once in the zone)" or "")
					.. ". Selects the Daily Hunt bot mode and starts the bot if needed; it stops again on arrival."))
			end
		end
		GUI:NextColumn()
	end
	GUI:Columns(1)
	GUI:Separator()
	if GUI:Button("Close##HDHclose" .. id, 445, 20) then
		billWindows[id] = false
	end
	GUI:End()
end

function HoontDailyHuntMode:Draw()
	if GUI:RadioButton("Setup##HDH", Self.mode == 1) then
		Self.mode = 1
	end
	if GUI:IsItemHovered() then
		GUI:SetTooltip("Click Setup and start, then page through your open hunt bills so the mode learns the targets.")
	end
	GUI:SameLine(100)
	if GUI:RadioButton("Run##HDH", Self.mode == 2) then
		Self.mode = 2
	end
	if GUI:IsItemHovered() then
		GUI:SetTooltip("Click Run, then start to hunt the marks.")
	end
	GUI:SameLine(160)
	if GUI:RadioButton("Explore##HDH", Self.mode == 3) then
		Self.mode = 3
	end
	if GUI:IsItemHovered() then
		GUI:SetTooltip("Click Explore, then start: the bot roams the current zone and records where the hunt targets are (no hunting). One pass per zone.")
	end
	GUI:SameLine(240)
	if GUI:Button("Settings##HDH", 70, 20) then
		Self.OpenSettings()
	end
	GUI:SameLine()
	if GUI:Button("Reset##HDH", 72, 20) then
		Core.resetState(Self.State())
		Self.SaveState()
	end
	if GUI:IsItemHovered() then
		GUI:SetTooltip("Forget all hunts that were read from the bills.")
	end
	GUI:Separator()
	if Self.mode == 1 and FFXIV_Common_BotRunning then
		GUI:Text("Teleport to hunt board:")
		for i, b in ipairs(Self.BOARDS) do
			if i > 1 then
				GUI:SameLine()
			end
			if GUI:Button(b.label .. "##HDHboard", 40, 20) then
				Self.HuntBoard = b.mapId and { mapId = b.mapId, pos = b.pos } or Self.GC_BOARDS[Self.Settings.GC]
				local ct = ml_task_hub:CurrentTask()
				if ct and ct.name ~= "HDH" then
					ct.completed = true
				end
			end
			if GUI:IsItemHovered() then
				GUI:SetTooltip("Move to " .. b.tip)
			end
		end
		GUI:Separator()
		if GUI:Button("Accept all bills##HDHaccept", 140, 20) then
			if Self.StartAcceptAll() then
				local ct = ml_task_hub:CurrentTask()
				if ct and ct.name ~= "HDH" then
					ct.completed = true
				end
			end
		end
		if GUI:IsItemHovered() then
			GUI:SetTooltip("For every checked expansion: bills you already hold are opened through their key item and read; a held bill whose marks are all done is taken again at the board (replacing it), one with a mark left is kept. The missing ones are accepted at that expansion's hunt board (walking there). Older bills are kept unless 'Replace older bills' is on (Settings).")
		end
		if Self.Accept then
			local a = Self.Accept
			local inItems = a.state == "item" or a.state == "itemread" or a.state == "itemclose" or a.state == "itemsdone"
			GUI:Text("Bills " .. Self.AcceptBoard.label .. " (" .. tostring(Self.acceptIndex) .. "/" .. tostring(Self.acceptTotal) .. "): " .. a.status
				.. (inItems and (" (key item " .. tostring(math.min(a.j, #a.items)) .. "/" .. tostring(#a.items) .. ")")
				or (" (tier " .. tostring(math.min(a.i, #a.tiers)) .. "/" .. tostring(#a.tiers) .. ")")))
			if GUI:Button("Cancel##HDHaccept", 60, 20) then
				Self.Accept, Self.AcceptQueue, Self.HuntBoard = nil, {}, nil
			end
		elseif Self.acceptMessage then
			GUI:Text(Self.acceptMessage)
		elseif Self.AcceptLast then
			GUI:Text("Last accept run:")
			for _, line in ipairs(Self.AcceptLast) do GUI:Text("  " .. line) end
		end		GUI:Separator()
	end
	drawExpansions()
	GUI:Separator()
	if not Self.orders then
		Self.LoadData()
		if Self.dataError then
			GUI:TextColored(1, .4, .4, 1, "Game data: " .. tostring(Self.dataError))
		end
	end
	local info = Self.SearchInfo()
	GUI:Text("Current hunt: " .. Self.targetName .. (info and ("  (" .. info .. ")") or ""))
	GUI:Text("Positions traced this session: " .. tostring(Self.trace.count))
	GUI:Separator()
	local seals = Inventory:Get(2000):GetList()[9]
	local centurio = Inventory:GetSpecialCurrencies()[10307]
	local nuts = Inventory:GetSpecialCurrencies()[26533]
	GUI:Text("Allied Seals: " .. tostring(seals ~= nil and seals.count or "no info") .. "/4000")
	GUI:Text("Centurio Seals: " .. tostring(centurio ~= nil and centurio.count or "no info") .. "/4000")
	GUI:Text("Sacks of Nuts: " .. tostring(nuts ~= nil and nuts.count or "no info") .. "/4000")
	GUI:Separator()
	for _, id in ipairs(Core.BILL_ORDER) do
		local meta = Core.BILLS[id]
		local processed = Core.expansionOn(Self.Expansions(), meta.exp) and (not meta.elite or Self.IncludeElite())
		if processed and (Self.orders == nil or Self.orders[id] ~= nil) then
			drawBill(id)
		end
	end
	GUI:Separator()
	GUI:Text("Version: " .. Self.version)
end

function HoontDailyHuntMode.ModuleInit()
	if not ffxivminion.modes[Self.MODE_NAME] then
		ffxivminion.AddMode(Self.MODE_NAME, HoontDailyHuntMode)
	end
	Self.RegisterHost()
end

RegisterEventHandler("Module.Initalize", HoontDailyHuntMode.ModuleInit, "Hoont.DailyHunt.ModuleInit")
