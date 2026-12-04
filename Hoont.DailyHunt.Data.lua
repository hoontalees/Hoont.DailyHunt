-- Hoont.DailyHunt.Data: reads the daily hunt bills and targets from the game's own data through MINION's native `Data` API
-- (Data:QueryAsync) into one in-memory snapshot. Nothing else is needed: no database file, no other add-on.
--
-- What the native API does (observed in game):
--   * Data:QueryAsync(sql, cb) (colon call) answers on a later frame with { success, rows (keyed by column name), columns, rowcount,
--     truncated, error }. The SQL is DuckDB, and only plain SELECT statements get an answer.
--   * One answer holds at most 50 rows, so every sheet is read in pages with LIMIT/OFFSET.
--   * Text columns are tables { en, de, fr, ja, cn, kr, tc }; links to other sheets are plain numbers.
--   * Sub-row sheets (MobHuntOrder) are flat rows with a RowId and a SubrowId column.
--   * Sheets that the API lists in GetTables() are only the ones it has loaded; any game sheet can still be queried by name.
--
-- Usage (from the mode's data loader, once per frame until it answers):
--   local state, result = Hoont.DailyHunt.Data.Ensure()
--   state "ready": result = { orders, targets }, see the shapes below.  "loading": ask again later.
--   "failed" / "unavailable": result = the reason; a failed load is retried after RETRY_MS.
--
-- Shapes:
--   orders  [MobHuntOrderType row] = { type, quest, eventItem, orders = { [MobHuntOrder row] = { { target, kills, rank }, ... } } }
--   targets [MobHuntTarget row] = { contentId (BNpcName id), fateId (0 = none), mapRow, territoryId, placeNameId,
--                                   names = { EN = ... }, placeNames = { EN = ... }, name, placeName (English) }
if _G.Hoont == nil then
	Hoont = {}
end
Hoont.DailyHunt = Hoont.DailyHunt or {}
local D = {}
Hoont.DailyHunt.Data = D

--- Overrides (all optional): `api` (the Data table), `clock` (function -> ms), `timeoutMs`, `retryMs`, `pageSize`.
D.config = {}

local TIMEOUT_MS = 15000 -- no answer for this long: the load failed
local RETRY_MS = 30000 -- a failed load is started again after this
local PAGE = 50 -- the native row cap per answer
local MAX_PAGES = 400

local LANGS = { en = "EN", de = "DE", fr = "FR", ja = "JP", cn = "CN", kr = "KR", tc = "TC" }

-- state: idle -> loading -> ready | failed (retried) ; unavailable = the native Data is not usable yet (checked again on every call)
local S = { state = "idle", queries = 0 }
local epoch = 0

-- Helpers ---------------------------------------------------------------------------------------------------------------------

local function now()
	if D.config.clock then
		return D.config.clock()
	end
	return Now()
end

local function api()
	return D.config.api or Data
end

--- A native text value as { EN = ..., DE = ... } (languages that are empty are left out).
local function text(v)
	local out = {}
	if type(v) == "table" then
		for key, lang in pairs(LANGS) do
			local s = v[key]
			if type(s) == "string" and s ~= "" then
				out[lang] = s
			end
		end
	elseif type(v) == "string" and v ~= "" then
		out.EN = v
	end
	return out
end

--- A number, or a link value ({ RowId = n }), as a number.
local function num(v)
	if type(v) == "table" then
		v = v.RowId or v.Value
	end
	return tonumber(v)
end

local function available()
	local native = api()
	if type(native) ~= "table" or type(native.QueryAsync) ~= "function" then
		return false, "the native Data API is not present"
	end
	if type(native.IsInitialized) == "function" then
		local ok, ready = pcall(native.IsInitialized, native)
		if not ok then
			return false, "Data:IsInitialized() raised: " .. tostring(ready)
		end
		if not ready then
			return false, "the native Data API is not initialized yet"
		end
	end
	return true
end

-- Jobs ------------------------------------------------------------------------------------------------------------------------
-- A job is one run of the loader. Answers that arrive after the job ended (timeout, Reset) are ignored.

local function fail(job, why)
	if S.job ~= job or job.dead then
		return
	end
	job.dead = true
	S.job, S.state, S.why = nil, "failed", why
	S.retryAt = now() + (D.config.retryMs or RETRY_MS)
	d("[DailyHunt] game data failed: " .. why)
end

--- One QueryAsync; `cb(result)` runs only while the job is current. An error in cb fails the job.
local function query(job, sql, cb)
	S.queries = S.queries + 1
	local ok, err = pcall(function()
		return api():QueryAsync(sql, function(result)
			if job.dead or S.job ~= job or job.epoch ~= epoch then
				return
			end
			S.progressAt = now()
			if type(result) ~= "table" then
				return fail(job, "QueryAsync answered " .. type(result))
			end
			if result.success ~= true then
				return fail(job, "query failed: " .. tostring(result.error or "no error text") .. " [" .. sql:sub(1, 100) .. "]")
			end
			if result.truncated then
				return fail(job, "result truncated at " .. tostring(result.rowcount) .. " rows [" .. sql:sub(1, 100) .. "]")
			end
			local ok2, err2 = pcall(cb, result)
			if not ok2 then
				fail(job, "processing error: " .. tostring(err2))
			end
		end)
	end)
	if not ok then
		fail(job, "QueryAsync raised: " .. tostring(err))
	end
end

--- A whole sheet query in pages: sqlFor(offset, page) gives the SQL, each(row) takes a row, done() ends.
local function paged(job, sqlFor, each, done)
	local page = D.config.pageSize or PAGE
	local offset, pages = 0, 0
	local function nextPage()
		pages = pages + 1
		if pages > MAX_PAGES then
			return fail(job, "more than " .. MAX_PAGES .. " pages")
		end
		query(job, sqlFor(offset, page), function(result)
			local rows = result.rows or {}
			for _, r in ipairs(rows) do
				each(r)
			end
			if #rows < page then
				return done()
			end
			offset = offset + #rows
			nextPage()
		end)
	end
	nextPage()
end

-- The loader ------------------------------------------------------------------------------------------------------------------
-- Order of the reads: the MobHuntOrder columns (from a sample row), the bill types, the orders of every bill, then the targets with their
-- names (BNpcName), zone (Map) and place (PlaceName).

local function start(job)
	local has = {}
	local columns = {}
	local bills, entries, targets = {}, {}, {}

	local function finish()
		if next(bills) == nil then
			return fail(job, "MobHuntOrderType answered no rows")
		end
		if next(targets) == nil then
			return fail(job, "MobHuntTarget answered no rows")
		end
		local orders = {}
		for id, b in pairs(bills) do
			local t = { type = b.type, quest = b.quest, eventItem = b.eventItem, orders = {} }
			for orderId = b.first, b.first + b.count - 1 do
				if entries[orderId] then
					t.orders[orderId] = entries[orderId]
				end
			end
			orders[id] = t
		end
		for _, t in pairs(targets) do
			t.name = t.names.EN
			t.placeName = t.placeNames.EN
		end
		S.snapshot = { orders = orders, targets = targets }
		S.job, S.state, S.why = nil, "ready", nil
		d(string.format("[DailyHunt] game data ready: %d queries, %.0f ms", S.queries, now() - job.startedAt))
	end

	local function readTargets()
		paged(job, function(offset, page)
			return string.format("SELECT t.RowId AS Id, t.Name AS NameId, t.FATE AS FateId, t.Map AS MapRow, m.TerritoryType AS TerritoryId, " ..
				"t.PlaceName AS PlaceNameId, b.Singular AS NameText, p.Name AS PlaceText FROM MobHuntTarget t " ..
				"LEFT JOIN BNpcName b ON b.RowId = t.Name LEFT JOIN Map m ON m.RowId = t.Map " ..
				"LEFT JOIN PlaceName p ON p.RowId = t.PlaceName WHERE t.Name > 0 ORDER BY t.RowId LIMIT %d OFFSET %d", page, offset)
		end, function(r)
			targets[num(r.Id)] = {
				contentId = num(r.NameId), fateId = num(r.FateId) or 0, mapRow = num(r.MapRow), territoryId = num(r.TerritoryId),
				placeNameId = num(r.PlaceNameId), names = text(r.NameText), placeNames = text(r.PlaceText),
			}
		end, finish)
	end

	local function readOrders()
		local perRow = {}
		local select_ = { "RowId" }
		if has.SubrowId then
			select_[#select_ + 1] = "SubrowId"
		end
		select_[#select_ + 1] = "Target"
		if has.NeededKills then
			select_[#select_ + 1] = "NeededKills"
		end
		if has.Rank then
			select_[#select_ + 1] = "Rank"
		end
		local order = has.SubrowId and "RowId, SubrowId" or "RowId"
		paged(job, function(offset, page)
			return string.format("SELECT %s FROM MobHuntOrder ORDER BY %s LIMIT %d OFFSET %d", table.concat(select_, ", "), order, page, offset)
		end, function(r)
			local id = num(r.RowId)
			local list = entries[id] or {}
			entries[id] = list
			local k
			if has.SubrowId then
				k = num(r.SubrowId) + 1
			else
				perRow[id] = (perRow[id] or 0) + 1
				k = perRow[id]
			end
			list[k] = { target = num(r.Target), kills = num(r.NeededKills), rank = num(r.Rank) }
		end, readTargets)
	end

	local function readBills()
		paged(job, function(offset, page)
			return string.format("SELECT RowId, Type, Quest, EventItem, OrderStart, OrderAmount FROM MobHuntOrderType ORDER BY RowId LIMIT %d OFFSET %d", page, offset)
		end, function(r)
			bills[num(r.RowId)] = {
				type = num(r.Type), quest = num(r.Quest), eventItem = num(r.EventItem),
				first = num(r.OrderStart) or 0, count = num(r.OrderAmount) or 0,
			}
		end, readOrders)
	end

	-- The columns of MobHuntOrder are read from a sample row: the sheet's sub-row and kill-count columns are optional here.
	query(job, "SELECT * FROM MobHuntOrder LIMIT 1", function(result)
		for _, name in ipairs(result.columns or {}) do
			columns[#columns + 1] = name
			has[name] = true
		end
		if not has.Target or not has.RowId then
			return fail(job, "MobHuntOrder has no " .. (has.Target and "RowId" or "Target") .. " column (columns: " .. table.concat(columns, ", ") .. ")")
		end
		if not has.NeededKills then
			d("[DailyHunt] native MobHuntOrder has no NeededKills column; kills will be unknown (columns: " .. table.concat(columns, ", ") .. ")")
		end
		readBills()
	end)
end

-- Public ----------------------------------------------------------------------------------------------------------------------

--- Starts (or keeps watching) the load.
---@return string state "ready" | "loading" | "failed" | "unavailable"
---@return table|string|nil result the snapshot when ready, else the reason
function D.Ensure()
	if S.state == "ready" then
		return "ready", S.snapshot
	end
	local t = now()
	if S.state == "loading" then
		if t - S.progressAt <= (D.config.timeoutMs or TIMEOUT_MS) then
			return "loading"
		end
		fail(S.job, string.format("no answer for %d ms", t - S.progressAt))
	end
	if S.state == "failed" and t < S.retryAt then
		return "failed", S.why
	end
	local ok, why = available()
	if not ok then
		S.state, S.why = "unavailable", why
		return "unavailable", why
	end
	epoch = epoch + 1
	local job = { epoch = epoch, startedAt = t }
	S.job, S.state, S.why, S.progressAt, S.queries = job, "loading", nil, t, 0
	start(job)
	if S.state == "ready" then -- a synchronous API can finish inside start
		return "ready", S.snapshot
	end
	return S.state, S.why
end

--- Forgets the snapshot and any running load (answers still on their way are ignored).
function D.Reset()
	epoch = epoch + 1
	S = { state = "idle", queries = 0 }
end

--- State of the loader, for diagnostics: { state, why, queries }.
---@return table
function D.Info()
	return { state = S.state, why = S.why, queries = S.queries }
end
