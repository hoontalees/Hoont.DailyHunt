-- Hoont.DailyHunt.Core: the game-independent part of the daily hunt mode: bill layout, matching target names read
-- from the Mobhunt window, hunt selection, chat parsing and saved state. No MINION globals are used here.
-- Data comes in as plain tables: the bill orders and the hunt targets read by Hoont.DailyHunt.Data.

if _G.Hoont == nil then
	Hoont = {}
end
Hoont.DailyHunt = Hoont.DailyHunt or {}
local Core = {}
Hoont.DailyHunt.Core = Core

local SLOTS = 5

-- MobHuntOrderType row → label, key item. Rows 0..21 of the sheet: one row per daily bill tier and expansion; `elite` rows
-- are the weekly elite bills (one target each). ARR has a single daily bill with mixed ranks. `item` is the bill's key item id (the sheet's
-- EventItem column; the item names are in the game's EventItem sheet): the stack of bills in the player's key items (bag 2004).
Core.BILLS = {
	[0] = { label = "Mark Bills (ARR)", exp = "ARR", item = 2001361 },
	[1] = { label = "Level 1 Clan Marks (HW)", exp = "HW", item = 2001700 },
	[2] = { label = "Level 2 Clan Marks (HW)", exp = "HW", item = 2001701 },
	[3] = { label = "Level 3 Clan Marks (HW)", exp = "HW", item = 2001702 },
	[4] = { label = "Elite Mark Bills (ARR)", exp = "ARR", elite = true, item = 2001362 },
	[5] = { label = "Elite Clan Marks (HW)", exp = "HW", elite = true, item = 2001703 },
	[6] = { label = "Level 1 Veteran Clan Marks (StB)", exp = "StB", item = 2002113 },
	[7] = { label = "Level 2 Veteran Clan Marks (StB)", exp = "StB", item = 2002114 },
	[8] = { label = "Level 3 Veteran Clan Marks (StB)", exp = "StB", item = 2002115 },
	[9] = { label = "Elite Veteran Clan Marks (StB)", exp = "StB", elite = true, item = 2002116 },
	[10] = { label = "One-nut Clan Marks (ShB)", exp = "ShB", item = 2002628 },
	[11] = { label = "Two-nut Clan Marks (ShB)", exp = "ShB", item = 2002629 },
	[12] = { label = "Three-nut Clan Marks (ShB)", exp = "ShB", item = 2002630 },
	[13] = { label = "Elite Clan Marks (ShB)", exp = "ShB", elite = true, item = 2002631 },
	[14] = { label = "Junior Guildship Marks (EW)", exp = "EW", item = 2003090 },
	[15] = { label = "Associate Guildship Marks (EW)", exp = "EW", item = 2003091 },
	[16] = { label = "Senior Guildship Marks (EW)", exp = "EW", item = 2003092 },
	[17] = { label = "Elite Guildship Marks (EW)", exp = "EW", elite = true, item = 2003093 },
	[18] = { label = "Tier 1 Marks (DT)", exp = "DT", item = 2003509 },
	[19] = { label = "Tier 2 Marks (DT)", exp = "DT", item = 2003510 },
	[20] = { label = "Tier 3 Marks (DT)", exp = "DT", item = 2003511 },
	[21] = { label = "Elite Marks (DT)", exp = "DT", elite = true, item = 2003512 },
}
Core.BILL_ORDER = {}
for id in pairs(Core.BILLS) do Core.BILL_ORDER[#Core.BILL_ORDER + 1] = id end
table.sort(Core.BILL_ORDER)

--- Key item id → bill (MobHuntOrderType row), e.g. 2003509 (beginner Dawn Hunt bills) → 18.
Core.BILL_BY_ITEM = {}
for id, meta in pairs(Core.BILLS) do Core.BILL_BY_ITEM[meta.item] = id end

-- Names ----------------------------------------------------------------------------------------------------------------------

--- Lower-case a window/chat name for comparison. German names in the window carry declension tokens ([a], [p], [t]) that the
--- sheet has in the same form or not at all, so they are dropped on both sides. Names are UTF-8: only ASCII is case-folded.
function Core.normalize(s)
	s = tostring(s or "")
	s = s:gsub("%[[apt]%]", "")
	s = s:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
	return (s:lower())
end

--- `targets` = Data.MobHuntTargets() result. Returns { byName = { [normalized name] = { targetId, ... } }, targets = targets }.
function Core.newIndex(targets)
	local byName = {}
	for id, t in pairs(targets) do
		for _, name in pairs(t.names or {}) do
			local key = Core.normalize(name)
			if key ~= "" then
				local list = byName[key]
				if list == nil then
					list = {}
					byName[key] = list
				end
				local seen = false
				for _, v in ipairs(list) do
					if v == id then
						seen = true
					end
				end
				if not seen then
					list[#list + 1] = id
				end
			end
		end
	end
	for _, list in pairs(byName) do table.sort(list) end
	return { byName = byName, targets = targets }
end

--- The hunt target rows a window string names (usually one; several rows can share a BNpcName).
function Core.findTargets(index, name)
	return index.byName[Core.normalize(name)] or {}
end

-- Bills ----------------------------------------------------------------------------------------------------------------------

--- Which bills contain target row `targetId` in slot `slot` (1..5)? Returns the bill (MobHuntOrderType) ids, ascending.
--- `orders` = Data.MobHuntOrders() result.
function Core.billsFor(orders, targetId, slot)
	local out = {}
	for _, id in ipairs(Core.BILL_ORDER) do
		local bill = orders[id]
		local found = false
		if bill then
			for _, entries in pairs(bill.orders) do
				local e = entries[slot]
				if e and e.target == targetId then
					found = true
					break
				end
			end
		end
		if found then
			out[#out + 1] = id
		end
	end
	return out
end

--- Chooses the bill for a window entry. `hint` = a bill id the window text proves (nil when it doesn't); `candidates` from
--- billsFor. With a hint it must be among the candidates; without one the first candidate is taken and the entry is flagged
--- ambiguous when there were several (the GUI then shows it under the first bill; running only needs the target).
function Core.chooseBill(candidates, hint)
	if #candidates == 0 then
		return nil, false
	end
	if hint then
		for _, id in ipairs(candidates) do
			if id == hint then
				return id, false
			end
		end
	end
	return candidates[1], #candidates > 1
end

-- Mobhunt window -------------------------------------------------------------------------------------------------------------
-- Layout as read by the original DHAM (control strings, 1-based): [3] bill tier text, [4] starts with the slot number, [7] the target
-- name. The control name carries the expansion digit (none = ARR, 2 = HW … 5 = EW, 6 = DT; the layout is the same for DT). The elite
-- bill has an empty [4] (one target). Core.LAYOUT can be changed if the game changes it.
-- `done` is the index of the completion flag in the control's raw data (1 = this mark is complete, 0 = not). It is not in
-- GetStrings. See Core.doneOf.
-- Also raw data: `kills` [9] = kills so far on marks that need several (the current progress on every multi-target mark; stays 0
-- on every single-target one) and `needed` [19] = the "Targets" count.
Core.LAYOUT = { tier = 3, slot = 4, name = 7, done = 11, kills = 9, needed = 19 }
local EXP_OF_DIGIT = { [""] = "ARR", ["2"] = "HW", ["3"] = "StB", ["4"] = "ShB", ["5"] = "EW", ["6"] = "DT" }

local TIER_WORDS = {
	{ "beginner", 1 }, { "intermediate", 2 }, { "advanced", 3 },
	{ "three-nut", 3 }, { "two-nut", 2 }, { "one-nut", 1 }, { "senior", 3 }, { "associate", 2 }, { "junior", 1 },
	{ "avancé", 3 }, { "intermédiaire", 2 }, { "débutant", 1 }, { "上級", 3 }, { "中級", 2 }, { "初級", 1 }, { "상급", 3 }, { "중급", 2 }, { "초급", 1 },
}

--- The tier (1..3) a bill's title text proves, or nil: a digit ("Level 2 Clan Marks"), star glyphs (U+2605, German), or a tier word.
function Core.tierOf(text)
	text = tostring(text or "")
	local digit = text:match("%d+")
	if digit and tonumber(digit) >= 1 and tonumber(digit) <= 3 then
		return tonumber(digit)
	end
	local _, stars = text:gsub("\226\152\133", "")
	if stars >= 1 and stars <= 3 then
		return stars
	end
	local l = text:lower()
	for _, w in ipairs(TIER_WORDS) do
		if l:find(w[1], 1, true) then
			return w[2]
		end
	end
	return nil
end

--- The bill id the control name and tier text prove, or nil. ARR has one daily bill; every other expansion has tiers 1..3.
function Core.hintBill(controlName, tierText, elite)
	local exp = EXP_OF_DIGIT[tostring(controlName or ""):match("%d*$") or ""]
	if exp == nil then
		return nil
	end
	local tiers = {}
	for _, id in ipairs(Core.BILL_ORDER) do
		local meta = Core.BILLS[id]
		if meta.exp == exp and (meta.elite or false) == (elite or false) then
			tiers[#tiers + 1] = id
		end
	end
	if elite then
		return tiers[1]
	end
	if exp == "ARR" then
		return tiers[1]
	end
	local tier = Core.tierOf(tierText)
	return tier and tiers[tier] or nil
end

--- The completion flag of a window: true (1) / false (0), or nil when it can't be read. It is an int in the control's raw data
--- (`control:GetRawData()[11]` = { type = "int", value = 0 or 1 });
--- GetStrings never has an [11], finished or not, so a missing flag is "unknown", not "not done". `strings[11]` is only a fallback.
function Core.doneOf(raw, strings)
	local L = Core.LAYOUT
	local v = type(raw) == "table" and raw[L.done] or nil
	if type(v) == "table" then
		v = v.value
	end
	if v == nil and type(strings) == "table" then
		v = strings[L.done]
	end
	v = tonumber(v)
	if v == 1 then
		return true
	end
	if v == 0 then
		return false
	end
	return nil
end

--- Kills so far and kills needed from a window's raw data (entries numbers or { value = n }); either may be nil.
function Core.progressOf(raw)
	local function int(i)
		local v = type(raw) == "table" and raw[i] or nil
		if type(v) == "table" then
			v = v.value
		end
		return tonumber(v)
	end
	return int(Core.LAYOUT.kills), int(Core.LAYOUT.needed)
end

--- Reads one Mobhunt control: its `strings` (GetStrings), the control name, optionally its raw data (GetRawData, for the completion
--- flag). Returns { slot, name, targets = {rows}, elite, hint, done } or nil when no target name is found. `done` is true/false/nil
--- (see Core.doneOf). When the layout name isn't a hunt target, every string is tried.
function Core.parseControl(index, controlName, strings, raw)
	local L = Core.LAYOUT
	local name = strings[L.name]
	local found = name and Core.findTargets(index, name) or {}
	if #found == 0 then
		name = nil
		for k, s in pairs(strings) do
			if type(s) == "string" then
				local f = Core.findTargets(index, s)
				if #f > 0 and (name == nil or k < name.k) then
					name, found = { k = k, s = s }, f
				end
			end
		end
		name = name and name.s
	end
	if name == nil or #found == 0 then
		return nil
	end
	-- the elite bill has one target and an empty slot string; its title says "Elite" (English; an empty slot is proof enough)
	local slotText = tostring(strings[L.slot] or "")
	local slot = tonumber(slotText:sub(1, 1))
	local elite = (strings[L.slot] ~= nil and slotText:match("^%s*$") ~= nil) or tostring(strings[L.tier] or ""):lower():find("elite", 1, true) ~= nil
	if slot == nil then
		if not elite then
			return nil
		end
		slot = 1
	end
	local kills, needed = Core.progressOf(raw)
	local done = Core.doneOf(raw, strings)
	if needed == 1 and done ~= nil then
		kills = done and 1 or 0
	end -- [9] stays 0 on single-target marks; the flag says it
	return { slot = slot, name = name, targets = found, elite = elite, hint = Core.hintBill(controlName, strings[L.tier], elite), done = done,
		kills = kills, needed = needed }
end

--- Puts a parsed window entry into a bill: the first of its target rows that some bill holds in that slot, then Core.chooseBill.
--- Returns billId, targetRow, ambiguous, or nil when no bill has it (stale data or wrong slot layout).
function Core.resolve(orders, parsed)
	for _, row in ipairs(parsed.targets) do
		local bill, ambiguous = Core.chooseBill(Core.billsFor(orders, row, parsed.slot), parsed.hint)
		if bill then
			return bill, row, ambiguous
		end
	end
	return nil
end

-- State ----------------------------------------------------------------------------------------------------------------------

local function newTask()
	return { targetId = nil, contentId = nil, name = "", isDone = false, isBuggy = false, attempts = 0, deaths = 0, ambiguous = false, why = nil }
end

--- One entry per bill id in Core.BILLS, each with SLOTS empty tasks.
function Core.newState()
	local state = { bills = {} }
	for _, id in ipairs(Core.BILL_ORDER) do
		local tasks = {}
		for i = 1, SLOTS do tasks[i] = newTask() end
		state.bills[id] = { tasks = tasks }
	end
	return state
end

function Core.resetState(state)
	for _, bill in pairs(state.bills) do
		for i = 1, SLOTS do bill.tasks[i] = newTask() end
	end
end

--- Records a target the Mobhunt window showed. A slot whose target changed starts over (new day, new bill).
function Core.assign(state, billId, slot, targetId, contentId, name, ambiguous)
	local bill = state.bills[billId]
	if bill == nil or slot < 1 or slot > SLOTS then
		return nil
	end
	local t = bill.tasks[slot]
	if t.targetId ~= targetId then
		t = newTask()
		bill.tasks[slot] = t
	end
	t.targetId, t.contentId, t.name, t.ambiguous = targetId, contentId, name, ambiguous or false
	return t
end

--- Marks every slot that hunts the same BNpc as done (one kill count serves all bills holding it).
function Core.markDone(state, contentId)
	local n = 0
	for _, bill in pairs(state.bills) do
		for _, t in ipairs(bill.tasks) do
			if t.contentId == contentId and not t.isDone then
				t.isDone = true
				n = n + 1
			end
		end
	end
	return n
end

--- Plain table for Settings: { ["<billId>"] = { ["<slot>"] = { targetId, contentId, name, isDone, isBuggy, ambiguous } } }
--- (empty slots omitted). The keys are strings because the settings store may turn numeric keys into strings on reload;
--- deserialize accepts both.
function Core.serialize(state)
	local out = {}
	for id, bill in pairs(state.bills) do
		local list
		for i, t in ipairs(bill.tasks) do
			if t.targetId then
				list = list or {}
				list[tostring(i)] = { targetId = t.targetId, contentId = t.contentId, name = t.name, isDone = t.isDone, isBuggy = t.isBuggy, ambiguous = t.ambiguous, why = t.why }
			end
		end
		if list then
			out[tostring(id)] = list
		end
	end
	return out
end

function Core.deserialize(saved)
	local state = Core.newState()
	if type(saved) ~= "table" then
		return state
	end
	for id, list in pairs(saved) do
		local bill = state.bills[tonumber(id)]
		if bill and type(list) == "table" then
			for i = 1, SLOTS do
				local s = list[tostring(i)] or list[i]
				if type(s) == "table" and s.targetId then
					local t = newTask()
					t.targetId, t.contentId, t.name = s.targetId, s.contentId, s.name or ""
					t.isDone, t.isBuggy, t.ambiguous = s.isDone == true, s.isBuggy == true, s.ambiguous == true
					t.why = type(s.why) == "string" and s.why or nil
					bill.tasks[i] = t
				end
			end
		end
	end
	return state
end

--- Counters for a bill's GUI button: done, set, total.
function Core.counts(bill)
	local done, set = 0, 0
	for _, t in ipairs(bill.tasks) do
		if t.targetId then
			set = set + 1
			if t.isDone then
				done = done + 1
			end
		end
	end
	return done, set, #bill.tasks
end

-- Selection ------------------------------------------------------------------------------------------------------------------

local function dist3(a, b)
	local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end
Core.dist3 = dist3

--- The expansions the user can tick, in release order. `key` is the `exp` value of Core.BILLS.
Core.EXPANSIONS = {
	{ key = "ARR", short = "ARR", name = "A Realm Reborn" },
	{ key = "HW", short = "HW", name = "Heavensward" },
	{ key = "StB", short = "SB", name = "Stormblood" },
	{ key = "ShB", short = "ShB", name = "Shadowbringers" },
	{ key = "EW", short = "EW", name = "Endwalker" },
	{ key = "DT", short = "DT", name = "Dawntrail" },
}

--- A fresh selection table with every expansion on.
function Core.allExpansions()
	local t = {}
	for _, e in ipairs(Core.EXPANSIONS) do t[e.key] = true end
	return t
end

--- Is the expansion selected? `selection` is { [key] = bool }; nil selects everything, and a key missing from a saved table counts as on.
function Core.expansionOn(selection, key)
	return selection == nil or selection[key] ~= false
end

--- Does the selection hold at least one expansion?
function Core.anyExpansion(selection)
	for _, e in ipairs(Core.EXPANSIONS) do
		if Core.expansionOn(selection, e.key) then
			return true
		end
	end
	return false
end

--- The map (territory) a hunt is in: its position's, or the zone of a hunt that only has a zone. nil when neither is known.
function Core.zoneOf(h)
	return (h.position and h.position.mapId) or h.zoneId
end

--- Open hunts in bill order: { task, billId, slot, position, fate, zoneId, zoneOnly }.
--- ctx: { includeElite, expansions = { [key] = bool } (nil = all), positions = { [contentId] = {mapId, pos, fateId...} },
--- visible = { [contentId] = true }, zones = { [contentId] = territoryId } }. Bills of an unselected expansion are skipped.
--- A hunt is workable when it has a position, when an entity with its contentId is in view (the position is then learned), or when
--- only its zone is known (`zoneOnly`: the bot travels there and roams until the mark is in view).
function Core.openHunts(state, ctx)
	local out = {}
	for _, billId in ipairs(Core.BILL_ORDER) do
		local meta = Core.BILLS[billId]
		if (not meta.elite or ctx.includeElite) and Core.expansionOn(ctx.expansions, meta.exp) then
			for slot, t in ipairs(state.bills[billId].tasks) do
				if t.targetId and not t.isDone and not t.isBuggy then
					local p = ctx.positions[t.contentId]
					local zone = ctx.zones and ctx.zones[t.contentId]
					if p or (ctx.visible and ctx.visible[t.contentId]) then
						out[#out + 1] = { task = t, billId = billId, slot = slot, position = p, fate = p and p.fateId or nil, zoneId = zone }
					elseif zone and zone ~= 0 then
						out[#out + 1] = { task = t, billId = billId, slot = slot, zoneId = zone, zoneOnly = true }
					end
				end
			end
		end
	end
	return out
end

--- Next hunt. Same map first: a popped FATE hunt, then the nearest non-FATE one, then a FATE hunt that has not popped
--- (unless `ctx.fateLast`), then a hunt that only has a zone; otherwise the first open hunt of another map (known position
--- before zone-only). ctx adds `mapId`, `pos`, `fateActive(fateId, position)`.
function Core.nextHunt(state, ctx)
	local open = Core.openHunts(state, ctx)
	local best, bestDist, waiting, roam = nil, math.huge, nil, nil
	for _, h in ipairs(open) do
		if h.zoneOnly then
			if Core.zoneOf(h) == ctx.mapId and roam == nil then
				roam = h
			end
		else
			local here = (h.position and h.position.mapId == ctx.mapId) or (not h.position)
			if here then
				if h.fate and h.fate ~= 0 then
					if ctx.fateActive and ctx.fateActive(h.fate, h.position) then
						return h
					end
					if waiting == nil and not ctx.fateLast then
						waiting = h
					end
				else
					local d = h.position and dist3(ctx.pos, h.position.pos) or 0
					if d < bestDist then
						best, bestDist = h, d
					end
				end
			end
		end
	end
	if best then
		return best
	end
	if waiting then
		return waiting
	end
	for _, h in ipairs(open) do
		if not h.zoneOnly and h.position and h.position.mapId ~= ctx.mapId then
			return h
		end
	end
	if roam then
		return roam
	end
	for _, h in ipairs(open) do
		if h.zoneOnly and Core.zoneOf(h) ~= ctx.mapId then
			return h
		end
	end
	return nil
end

-- Position files --------------------------------------------------------------------------------------------------------------

--- Compiles `text` (data: `return { ... }`) with `loadstring`, in an empty environment where that is possible. MINION's Lua is 5.1 with
--- `setfenv` replaced by a stub that returns nil and `load` taking only a function, so there the chunk runs
--- with the normal globals, like every `.lua` file in LuaMods; the position files are the user's own data.
local function sandboxLoad(text, chunkName)
	local f, err = loadstring(text, chunkName)
	if f and setfenv then
		pcall(setfenv, f, {})
	end -- a no-op with MINION's stub
	return f, err
end

local function isPoint(p) return type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" and type(p.z) == "number" end

--- The spawn points of an entry: its `points` list (best first), or a one-entry list holding `pos`. Empty for nil.
function Core.pointsOf(entry)
	if entry == nil then
		return {}
	end
	if type(entry.points) == "table" and entry.points[1] then
		return entry.points
	end
	return { entry.pos }
end

--- Merges the chunks of the positions folder. `files` = list of { name, text } in load order (the caller sorts by file name; later files
--- win). Each text is `return { [BNpcName id] = { mapId, pos = {x,y,z}, [points = { {x,y,z,n}... }], [fateId, chainFateId, chainFateId2, noFly] } }`,
--- run in an empty environment, so a position file cannot reach any global. Returns merged, problems: `merged` is { [id] = entry } with only
--- the known fields (extras such as `n`/`total` of traced entries are dropped); every entry gets `points` (a one-entry list of `pos`
--- when the file has none; FATE entries always one point); `problems` is a list of strings for files or entries skipped.
function Core.mergePositionFiles(files)
	local merged, problems = {}, {}
	for _, file in ipairs(files) do
		local chunk, err = sandboxLoad(file.text, "@" .. tostring(file.name))
		if not chunk then
			problems[#problems + 1] = tostring(file.name) .. ": " .. tostring(err)
		else
			local ok, data = pcall(chunk)
			if not ok or type(data) ~= "table" then
				problems[#problems + 1] = tostring(file.name) .. ": " .. (ok and "does not return a table" or tostring(data))
			else
				local bad = 0
				for id, e in pairs(data) do
					id = tonumber(id)
					local p = type(e) == "table" and e.pos
					if id and type(e.mapId) == "number" and type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" and type(p.z) == "number" then
						local entry = { mapId = e.mapId, pos = { x = p.x, y = p.y, z = p.z }, fateId = e.fateId, chainFateId = e.chainFateId,
							chainFateId2 = e.chainFateId2, noFly = e.noFly }
						local points = {}
						if type(e.points) == "table" and not e.fateId then
							for _, q in ipairs(e.points) do
								if isPoint(q) then
									points[#points + 1] = { x = q.x, y = q.y, z = q.z, n = type(q.n) == "number" and q.n or nil }
								end
							end
						end
						if points[1] == nil then
							points[1] = { x = p.x, y = p.y, z = p.z }
						end
						entry.points = points
						merged[id] = entry
					else
						bad = bad + 1
					end
				end
				if bad > 0 then
					problems[#problems + 1] = tostring(file.name) .. ": " .. bad .. " entries skipped (need mapId and pos.x/y/z)"
				end
			end
		end
	end
	return merged, problems
end

-- Roaming and position traces -------------------------------------------------------------------------------------------------

--- [contentId] = { territoryId, placeNameId } from the hunt targets table (the targets Hoont.DailyHunt.Data reads).
function Core.placeIndex(targets)
	local out = {}
	for _, t in pairs(targets) do
		if t.contentId and out[t.contentId] == nil then
			out[t.contentId] = { territoryId = t.territoryId, placeNameId = t.placeNameId }
		end
	end
	return out
end

--- Where to look for a hunt target whose position is unknown: known positions of other hunt targets in the same sub-area first,
--- then in the same zone, nearest first, skipping points within `near` of a visited one. Returns a list of positions ({x,y,z}).
--- place = Core.placeIndex(...), want = { mapId, placeNameId, pos, visited = { {x,y,z}... }, near }.
function Core.roamPoints(place, positions, want)
	local near = want.near or 40
	local cands = {}
	for cid, p in pairs(positions) do
		if p.mapId == want.mapId and type(p.pos) == "table" then
			local info = place[cid]
			local tier = (info and want.placeNameId and info.placeNameId == want.placeNameId) and 1 or 2
			local skip = false
			for _, v in ipairs(want.visited or {}) do
				if dist3(p.pos, v) < near then
					skip = true break
				end
			end
			if not skip then
				for _, c in ipairs(cands) do
					if dist3(p.pos, c.pos) < near / 2 then
						skip = true
						if tier < c.tier then
							c.tier = tier
						end
						break
					end
				end
			end
			if not skip then
				cands[#cands + 1] = { pos = p.pos, tier = tier, d = dist3(p.pos, want.pos) }
			end
		end
	end
	table.sort(cands, function(a, b)
		if a.tier ~= b.tier then
			return a.tier < b.tier
		end
		return a.d < b.d
	end)
	local out = {}
	for i, c in ipairs(cands) do out[i] = c.pos end
	return out
end

--- A sighting log in memory: { points = { ["id@map"] = { {x,y,z}... } }, count }. `addSighting` records one only when no earlier
--- sighting of the same target in the same zone is within `gap` (default 15 y) and keeps at most `cap` points (default 40) per target.
function Core.newTrace() return { points = {}, count = 0 } end

function Core.addSighting(trace, s, gap, cap)
	gap, cap = gap or 15, cap or 40
	local key = tostring(s.id) .. "@" .. tostring(s.map)
	local list = trace.points[key]
	if list == nil then
		list = {}
		trace.points[key] = list
	end
	if #list >= cap then
		return false
	end
	for _, p in ipairs(list) do
		if dist3(p, s) < gap then
			return false
		end
	end
	list[#list + 1] = { x = s.x, y = s.y, z = s.z }
	trace.count = trace.count + 1
	return true
end

--- One Lua table per line, read back with Core.parseSighting. `hp` (percent) and `combat` only when known; older
--- lines may have neither.
function Core.formatSighting(s)
	local extra = ""
	if type(s.hp) == "number" then
		extra = extra .. string.format(", hp = %d", math.floor(s.hp + 0.5))
	end
	if s.combat ~= nil then
		extra = extra .. ", combat = " .. tostring(s.combat == true)
	end
	return string.format("{ t = %d, id = %d, map = %d, x = %.2f, y = %.2f, z = %.2f, lv = %s, fate = %s, n = %q%s },",
		s.t or 0, s.id, s.map, s.x, s.y, s.z, tostring(s.lv or 0), tostring(s.fate or 0), tostring(s.n or ""), extra)
end

--- Which entities are hunt marks: [contentId] = { [territoryId] = fateId (0 = not a FATE mark) } from the hunt targets
--- (the target rows Hoont.DailyHunt.Data reads). A target without a territory is keyed 0 (any zone). The same BNpcName elsewhere, or a FATE mark
--- outside its FATE, is an ordinary mob whose kill does not count.
function Core.huntFilter(targets)
	local out = {}
	for _, t in pairs(targets or {}) do
		if t.contentId then
			out[t.contentId] = out[t.contentId] or {}
			out[t.contentId][t.territoryId or 0] = t.fateId or 0
		end
	end
	return out
end

--- Is an entity (contentId, in map `mapId`, FATE `fateId` or 0/nil) a hunt mark? Bill zone must match; a FATE mark must be in its FATE,
--- any other mark in no FATE.
function Core.isHuntMark(filter, contentId, mapId, fateId)
	local zones = filter[contentId]
	if zones == nil then
		return false
	end
	local want = zones[mapId]
	if want == nil then
		want = zones[0]
	end
	if want == nil then
		return false
	end
	fateId = fateId or 0
	if want ~= 0 then
		return fateId == want
	end
	return fateId == 0
end

--- Was the mark at its spawn when seen: not in combat and at full HP. Sightings without the fields (old trace lines) count as yes.
function Core.atSpawn(s)
	return s.combat ~= true and (type(s.hp) ~= "number" or s.hp >= 100)
end

-- Spawn points ------------------------------------------------------------------------------------------------------
Core.SPAWN_SPREAD = 80 -- y: a sighting farther than this from every point of a target starts a new point (setting SpawnSpread)
Core.MAX_POINTS = 8 -- per target
Core.MIN_POINT_SIGHTINGS = 2 -- for a point of a normal target; elite marks need 1

--- The member of `members` nearest to the centre `c`. A spawn point is a place where the mark really stood: the plain mean of sightings on a
--- slope or around a hill can lie inside the terrain, under the navmesh.
local function medoid(members, c)
	local best, bestD
	for _, m in ipairs(members) do
		local d = dist3(m, c)
		if bestD == nil or d < bestD then
			best, bestD = m, d
		end
	end
	return best or c
end

--- Spawn points from sightings `pts` ({x,y,z}... of one target in one zone): each sighting joins the nearest group whose centre is within
--- `spread` (running mean), otherwise it starts a new group. A point is the group's sighting nearest to its centre (a real position, on
--- the ground), not the mean itself. Returns the points with at least `minN` sightings, most sightings first (first seen first on ties),
--- at most `maxPoints`: { {x,y,z,n}... }.
function Core.clusterPoints(pts, spread, minN, maxPoints)
	spread, minN, maxPoints = spread or Core.SPAWN_SPREAD, minN or 1, maxPoints or Core.MAX_POINTS
	local groups = {}
	for _, s in ipairs(pts) do
		local best, bestD
		for _, g in ipairs(groups) do
			local d = dist3(g, s)
			if d <= spread and (bestD == nil or d < bestD) then
				best, bestD = g, d
			end
		end
		if best then
			best.x, best.y, best.z, best.n = (best.x * best.n + s.x) / (best.n + 1), (best.y * best.n + s.y) / (best.n + 1), (best.z * best.n + s.z) / (best.n + 1), best.n + 1
			best.members[#best.members + 1] = s
		else
			groups[#groups + 1] = { x = s.x, y = s.y, z = s.z, n = 1, order = #groups + 1, members = { s } }
		end
	end
	for _, g in ipairs(groups) do
		local m = medoid(g.members, g)
		g.x, g.y, g.z = m.x, m.y, m.z
	end
	table.sort(groups, function(a, b)
		if a.n ~= b.n then
			return a.n > b.n
		end
		return a.order < b.order
	end)
	local out = {}
	for _, g in ipairs(groups) do
		if g.n >= minN and #out < maxPoints then
			out[#out + 1] = { x = g.x, y = g.y, z = g.z, n = g.n }
		end
	end
	return out
end

--- Index of the nearest point to `pos` that is not in `visited` ({ [index] = true }), or nil when all are visited.
function Core.nextPoint(points, visited, pos)
	local best, bestD
	for i, p in ipairs(points) do
		if not visited[i] then
			local d = pos and dist3(pos, p) or 0
			if bestD == nil or d < bestD then
				best, bestD = i, d
			end
		end
	end
	return best
end

--- Learning a spawn point in game. `L` = the learned record of a target ({ points = {...}, cand = {...} }, changed in place), `known` = every
--- point the target has now (static and learned), `p` = the sighting. A sighting within `spread` of a known point teaches nothing; otherwise
--- it joins (or starts) a candidate, and a candidate with `minN` sightings becomes a point in L.points (while the target has fewer than
--- maxPoints). Returns true when a point was added.
function Core.learnPoint(L, known, p, spread, minN, maxPoints)
	spread, minN, maxPoints = spread or Core.SPAWN_SPREAD, minN or Core.MIN_POINT_SIGHTINGS, maxPoints or Core.MAX_POINTS
	for _, k in ipairs(known) do
		if dist3(k, p) <= spread then
			return false
		end
	end
	L.points, L.cand = L.points or {}, L.cand or {}
	local best, bestD
	for _, c in ipairs(L.cand) do
		local d = dist3(c, p)
		if d <= spread and (bestD == nil or d < bestD) then
			best, bestD = c, d
		end
	end
	local seen = { x = p.x, y = p.y, z = p.z }
	if best then
		best.x, best.y, best.z, best.n = (best.x * best.n + p.x) / (best.n + 1), (best.y * best.n + p.y) / (best.n + 1), (best.z * best.n + p.z) / (best.n + 1), best.n + 1
		best.m = best.m or {}
		if #best.m >= 8 then
			table.remove(best.m, 1)
		end
		best.m[#best.m + 1] = seen
	else
		best = { x = p.x, y = p.y, z = p.z, n = 1, m = { seen } }
		if #L.cand >= 16 then
			table.remove(L.cand, 1)
		end
		L.cand[#L.cand + 1] = best
	end
	if best.n >= minN and #known < maxPoints then
		for i, c in ipairs(L.cand) do
			if c == best then
				table.remove(L.cand, i) break
			end
		end
		-- the sighting nearest the candidate's centre (a real position); a candidate saved without sightings (`m`) falls back to the mean
		local at = medoid(best.m or {}, best)
		L.points[#L.points + 1] = { x = at.x, y = at.y, z = at.z, n = best.n }
		return true
	end
	return false
end

function Core.parseSighting(line)
	local body = tostring(line):gsub("^%s+", ""):gsub("[%s,]+$", "")
	if body:sub(1, 1) ~= "{" then
		return nil
	end
	local f = sandboxLoad("return " .. body, "=sighting")
	if not f then
		return nil
	end
	local ok, s = pcall(f)
	if ok and type(s) == "table" and s.id and s.map and s.x and s.y and s.z then
		return s
	end
	return nil
end

--- Position per target from sightings: per target and zone the points are grouped greedily (a point joins the first group whose
--- centre is within `radius`, default 40 y; the centre is the running mean); the biggest group of the zone with the most sightings
--- wins. Returns { [id] = { mapId, pos = {x,y,z}, n = group size, total = sightings, groups = number of groups } }.
function Core.summarize(sightings, radius)
	radius = radius or 40
	local per = {}
	for _, s in ipairs(sightings) do
		local key = tostring(s.id) .. "@" .. tostring(s.map)
		local e = per[key]
		if e == nil then
			e = { id = s.id, map = s.map, groups = {}, total = 0 }
			per[key] = e
		end
		e.total = e.total + 1
		local g
		for _, c in ipairs(e.groups) do
			if dist3(c, s) <= radius then
				g = c break
			end
		end
		if g then
			g.x, g.y, g.z, g.n = (g.x * g.n + s.x) / (g.n + 1), (g.y * g.n + s.y) / (g.n + 1), (g.z * g.n + s.z) / (g.n + 1), g.n + 1
		else
			e.groups[#e.groups + 1] = { x = s.x, y = s.y, z = s.z, n = 1 }
		end
	end
	local out = {}
	for _, e in pairs(per) do
		local best
		for _, g in ipairs(e.groups) do
			if best == nil or g.n > best.n then
				best = g
			end
		end
		local cur = out[e.id]
		if best and (cur == nil or e.total > cur.total) then
			out[e.id] = { mapId = e.map, pos = { x = best.x, y = best.y, z = best.z }, n = best.n, total = e.total, groups = #e.groups }
		end
	end
	return out
end

--- The shipped position files, one per expansion, in load order, with the territory (map id) range each holds.
Core.POSITION_FILES = {
	{ name = "00_arr.lua", exp = "ARR", maxMap = 396 },
	{ name = "01_hw.lua", exp = "HW", maxMap = 599 },
	{ name = "02_stb.lua", exp = "StB", maxMap = 799 },
	{ name = "03_shb.lua", exp = "ShB", maxMap = 899 },
	{ name = "04_ew.lua", exp = "EW", maxMap = 1099 },
	{ name = "05_dt.lua", exp = "DT", maxMap = math.huge },
}

--- The POSITION_FILES row whose expansion a territory (map id) belongs to.
function Core.positionFileOf(mapId)
	for _, f in ipairs(Core.POSITION_FILES) do
		if mapId <= f.maxMap then
			return f
		end
	end
end

local function fmtNum(v) return (string.format("%.2f", v):gsub("%.?0+$", "")) end

--- Text of a summary in the format of the positions folder (and of the extra files dropped into it):
--- `return { [id] = { mapId, pos, [points], [fateId, chainFateId, chainFateId2, noFly], [n, total] } }`; optional fields only when set,
--- `points` only when there are two or more (one point = `pos`). Traced entries carry n/total; entries without them are base or hand-set points.
--- `names` (optional, { [id] = name }) adds the mob's name as a comment at the end of its line.
function Core.formatExport(summary, header, names)
	local ids = {}
	for id in pairs(summary) do ids[#ids + 1] = id end
	table.sort(ids)
	local out = {}
	for _, line in ipairs(header or {}) do out[#out + 1] = "-- " .. line end
	out[#out + 1] = "return {"
	for _, id in ipairs(ids) do
		local e = summary[id]
		local extra = ""
		for _, k in ipairs({ "fateId", "chainFateId", "chainFateId2" }) do
			if e[k] then
				extra = extra .. ", " .. k .. " = " .. tostring(e[k])
			end
		end
		if e.noFly ~= nil then
			extra = extra .. ", noFly = " .. tostring(e.noFly)
		end
		if type(e.points) == "table" and #e.points > 1 and not e.fateId then
			local pts = {}
			for _, q in ipairs(e.points) do
				pts[#pts + 1] = string.format("{ x = %.2f, y = %.2f, z = %.2f%s }", q.x, q.y, q.z, q.n and (", n = " .. q.n) or "")
			end
			extra = extra .. ", points = { " .. table.concat(pts, ", ") .. " }"
		end
		if e.n then
			extra = extra .. string.format(", n = %d, total = %d", e.n, e.total or e.n)
		end
		local pos = e.n and string.format("x = %.2f, y = %.2f, z = %.2f", e.pos.x, e.pos.y, e.pos.z)
			or ("x = " .. fmtNum(e.pos.x) .. ", y = " .. fmtNum(e.pos.y) .. ", z = " .. fmtNum(e.pos.z))
		local name = names and names[id]
		local comment = (type(name) == "string" and name ~= "") and (" -- " .. name:gsub("[\r\n]+", " ")) or ""
		out[#out + 1] = string.format("\t[%d] = { mapId = %d, pos = { %s }%s },%s", id, e.mapId, pos, extra, comment)
	end
	out[#out + 1] = "}"
	return table.concat(out, "\n") .. "\n"
end

-- Chat -----------------------------------------------------------------------------------------------------------------------

--- "Hunt mark <name> slain! (2/3)" in any client language: a hunt name plus a "(n/m)" count. Returns n, m or nil.
--- `names` = the names the hunt has (Core.namesOf), compared case-insensitively as plain text.
function Core.parseKill(line, names)
	local l = Core.normalize(line)
	local n, m = l:match("%((%d+)/(%d+)%)")
	if not n then
		return nil
	end
	for _, name in ipairs(names) do
		local key = Core.normalize(name)
		if key ~= "" and l:find(key, 1, true) then
			return tonumber(n), tonumber(m)
		end
	end
	return nil
end

--- The names (all languages) of a hunt's BNpc, from the targets table.
function Core.namesOf(targets, contentId, fallbackName)
	local out, seen = {}, {}
	local function add(s)
		if s and s ~= "" and not seen[s] then
			seen[s] = true
			out[#out + 1] = s
		end
	end
	add(fallbackName)
	for _, t in pairs(targets) do
		if t.contentId == contentId then
			for _, name in pairs(t.names or {}) do add(name) end
		end
	end
	return out
end

-- Accepting bills at a hunt board ---------------------------------------------------------------------------------------------
-- Confirmed in game at the Tuliyollal board: interact opens a SelectString menu (lines 0-based: tiers, then "Nothing."),
-- SelectConversationLine(line) opens that tier's Mobhunt window, DoAction(1)/(2) page it (wrapping), DoAction(0) accepts. Accepting
-- over older bills of the same type asks for a yes/no confirmation; the window closes either way and the menu comes back.

--- Total pages of an open bill window from its slot text ("1/5" -> 5); the elite bill's blank or missing text means one page.
function Core.slotTotal(text)
	local m = tonumber(tostring(text or ""):match("^%s*%d+%s*/%s*(%d+)"))
	return m or 1
end

--- The bills of one expansion as { tier, billId, item } in tier order: tiers 1..3 for the dailies (ARR has just tier 1), tier 4 for the
--- weekly elite bill (only with `includeElite`). `item` is the bill's key item id (Core.BILLS[..].item).
function Core.billsOfExpansion(exp, includeElite)
	local out = {}
	for _, id in ipairs(Core.BILL_ORDER) do
		local meta = Core.BILLS[id]
		if meta.exp == exp and (includeElite or not meta.elite) then
			out[#out + 1] = { billId = id, item = meta.item, elite = meta.elite or false }
		end
	end
	local tier = 0
	for _, e in ipairs(out) do
		if e.elite then
			e.tier = 4
		else
			tier = tier + 1
			e.tier = tier
		end
	end
	table.sort(out, function(a, b) return a.tier < b.tier end)
	return out
end

--- A run: `tiers` = list of tier keys to accept at the board, in order, `lines` = { [tier] = menu line key, nothing = menu line key of
--- "Nothing." }, `replace` = answer yes when accepting would replace older bills (default: answer no and keep them), `items` = list of
--- { tier, item } whose bill key item the player already holds: those are opened through the key item and read (every page, nothing
--- accepted) before the board is visited, and the board is only visited when `tiers` is not empty.
function Core.newAccept(tiers, lines, replace, items)
	local a = { tiers = tiers, lines = lines, replace = replace == true, i = 1, state = "go", since = nil, tries = 0, results = {},
		status = "starting", done = false, failed = false, read = 0, pages = 1, items = items or {}, j = 1 }
	if #a.items > 0 then
		a.state = "item"
	elseif #tiers == 0 then
		a.done, a.status = true, "nothing to do"
	end
	return a
end

local function acceptState(a, env, state)
	a.state, a.since = state, env.now()
end

local function acceptFail(a, why)
	a.done, a.failed, a.status = true, true, why
end

--- One step of the run; does at most one thing. `env` (the game side): now(), board() -> the board entity on this
--- map or nil, near(entity), travel() (request the walk to the board), interact(entity), menu() -> bool, choose(line), bill() -> bool,
--- slots() -> slot text, read() (record the open window), page(), accept(), yesno() -> bool, answer(yes), closeBill().
function Core.acceptStep(a, env)
	if a.done then
		return a
	end
	local now = env.now()
	if a.since == nil then
		a.since = now
	end
	local waited = now - a.since
	local tier = a.tiers[a.i]
	local s = a.state
	if s == "item" or s == "itemread" or s == "itemclose" then
		local it = a.items[a.j]
		if s == "item" then
			if env.bill() then
				a.pages, a.read = Core.slotTotal(env.slots()), 0
				acceptState(a, env, "itemread")
			elseif a.last == nil or now - a.last >= 3 then
				if a.tries >= 3 then
					a.results[it.tier] = "could not open the key item"
					a.tries, a.last = 0, nil
					a.j = a.j + 1
					acceptState(a, env, a.j > #a.items and "itemsdone" or "item")
				else
					env.useItem(it.item, a.tries + 1)
					a.tries, a.last, a.status = a.tries + 1, now, "opening tier " .. tostring(it.tier) .. " from its key item"
				end
			end
		elseif s == "itemread" then
			if not env.bill() then
				a.results[it.tier] = "closed early"
				a.j = a.j + 1
				acceptState(a, env, a.j > #a.items and "itemsdone" or "item")
			elseif waited >= (a.pageDelay or 0.4) then
				env.read()
				a.read = a.read + 1
				if a.read >= a.pages then
					a.results[it.tier] = "read"
					acceptState(a, env, "itemclose")
				else
					env.page()
					a.since = now
				end
			end
		else -- itemclose
			if env.bill() then
				env.closeBill()
			else
				a.j, a.tries, a.last = a.j + 1, 0, nil
				acceptState(a, env, a.j > #a.items and "itemsdone" or "item")
			end
		end
	elseif s == "itemsdone" then
		if #a.tiers == 0 then
			a.done, a.status = true, "done"
		else
			a.tries, a.last = 0, nil
			acceptState(a, env, "go")
		end
	elseif s == "go" then
		local e = env.board()
		if e and env.near(e) then
			a.status = "at the board"
			acceptState(a, env, "interact")
		elseif waited > (a.travelTimeout or 300) then
			acceptFail(a, "could not reach the board")
		else
			a.status = "travelling to the board"
			env.travel()
		end
	elseif s == "interact" then
		if env.menu() then
			acceptState(a, env, "choose")
		elseif env.bill() then
			env.closeBill() -- a window left open would hide the board's menu
		elseif a.tries >= 4 and waited > 4 then
			acceptFail(a, "the board did not open")
		elseif a.last == nil or now - a.last >= 3 then
			local e = env.board()
			if not e then
				acceptState(a, env, "go")
			else
				env.interact(e)
				a.tries, a.last, a.status = a.tries + 1, now, "opening the board"
			end
		end
	elseif s == "choose" then
		if env.menu() then
			a.status = "opening tier " .. tostring(tier)
			env.choose(a.lines[tier])
			a.tries = 0
			acceptState(a, env, "bill")
		elseif waited > 8 then
			acceptState(a, env, "interact")
		end
	elseif s == "bill" then
		if env.bill() then
			a.pages, a.read = Core.slotTotal(env.slots()), 0
			acceptState(a, env, "read")
		elseif waited > 8 then
			a.tries = a.tries + 1
			if a.tries >= 3 then
				acceptFail(a, "the bill window did not open")
			else
				acceptState(a, env, "interact")
			end
		end
	elseif s == "read" then
		if not env.bill() then
			acceptState(a, env, "accepting") -- closed on its own: see what happened
		elseif waited >= (a.pageDelay or 0.4) then
			env.read()
			a.read = a.read + 1
			if a.read >= a.pages then
				a.status = "accepting tier " .. tostring(tier)
				env.accept()
				acceptState(a, env, "accepting")
			else
				env.page()
				a.since = now
			end
		end
	elseif s == "accepting" then
		if env.yesno() then
			if a.replace then
				env.answer(true)
				a.results[tier] = "replaced"
				acceptState(a, env, "after")
			else
				env.answer(false)
				a.results[tier] = "kept existing"
				acceptState(a, env, "closing")
			end
		elseif not env.bill() then
			a.results[tier] = a.results[tier] or "accepted"
			acceptState(a, env, "after")
		elseif waited > 6 then
			a.results[tier] = "no response"
			acceptState(a, env, "closing")
		end
	elseif s == "closing" then
		if env.bill() then
			env.closeBill()
		else
			acceptState(a, env, "after")
		end
	elseif s == "after" then
		a.i = a.i + 1
		acceptState(a, env, a.i > #a.tiers and "finish" or "menu")
	elseif s == "menu" then
		if env.menu() then
			acceptState(a, env, "choose")
		elseif waited > 8 then
			acceptState(a, env, "interact")
		end
	elseif s == "finish" then
		if env.menu() and not a.sentNothing then
			a.status, a.sentNothing = "closing the board", true
			env.choose(a.lines.nothing)
		elseif a.sentNothing and not env.menu() then
			a.done, a.status = true, "done"
		elseif waited > 8 then
			a.done, a.status = true, "done"
		end
	end
	return a
end

return Core
