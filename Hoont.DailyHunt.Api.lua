-- The public surface of Hoont.DailyHunt for other scripts: Hoont.DailyHunt.IsAvailable, GetHeldBills, ResumeDaily, StartDaily,
-- ResetBills, Stop, GetRun (and Update, called by the mode's monitor). One call runs the whole daily routine: switch to the bot
-- mode (Self.MODE_NAME), accept/read all bills (Setup), hunt them (Run), go to the idle location. The run's phase and result are
-- polled with GetRun(). They are plain Hoont.DailyHunt functions; there is no separate Api table.

---@diagnostic disable: lowercase-global
local Self = Hoont.DailyHunt
local Core = Self.Core

local Api = Self -- (the functions below are Hoont.DailyHunt.<name>)
Self.API_VERSION = 2 -- 2: GetHeldBills, ResumeDaily

local RETURN_TIMEOUT = 300 -- seconds the walk to the idle location may take before the run is finished anyway

local function botRunning() return rawget(_G, "FFXIV_Common_BotRunning") == true end

local function copyList(list)
	local out = {}
	for i, v in ipairs(list or {}) do out[i] = v end
	return out
end

--- Is a daily run possible now? true, or false and the reason.
function Api.IsAvailable()
	local modes = rawget(_G, "ffxivminion") and ffxivminion.modes
	if not (modes and modes[Self.MODE_NAME]) then
		return false, "the " .. Self.MODE_NAME .. " bot mode is not registered yet"
	end
	if not Self.LoadData() then
		return false, "game data not available: " .. tostring(Self.dataError or "not loaded yet")
	end
	if not Core.anyExpansion(Self.Expansions()) then
		return false, "no expansion is selected in Hoont.DailyHunt"
	end
	return true
end

--- Expected bills of the selected expansions, the slots read in this run, and what is not done yet.
--- Returns failures (list of text), done count, total count.
local function evaluate(run)
	local state, failed, done, total = Self.State(), {}, 0, 0
	for _, line in ipairs(run.acceptFailures or {}) do failed[#failed + 1] = "accepting bills at " .. line end
	local selection = Self.Expansions()
	for _, b in ipairs(Self.BOARDS) do
		if Core.expansionOn(selection, b.label) then
			for _, e in ipairs(Core.billsOfExpansion(b.label, Self.IncludeElite())) do
				local label = Core.BILLS[e.billId].label
				local read = 0
				for slot, t in ipairs(state.bills[e.billId].tasks) do
					if t.targetId and run.read[e.billId .. ":" .. slot] then
						read, total = read + 1, total + 1
						if t.isDone then
							done = done + 1
						else
							failed[#failed + 1] = label .. ": " .. t.name .. " (" .. (t.why or "no known position or zone to hunt in") .. ")"
						end
					end
				end
				if read == 0 then
					failed[#failed + 1] = label .. ": no bill could be read (not accepted or not available)"
				end
			end
		end
	end
	return failed, done, total
end

local function stop(run, why)
	run.phase, run.stopReason = "stopped", why
	Self.Accept, Self.AcceptQueue, Self.HuntBoard = nil, {}, nil
	if botRunning() then
		ml_global_information.ToggleRun()
	end
	Self.Log("daily run stopped: " .. tostring(why))
end

local function finish(run)
	local failed, done, total = evaluate(run)
	run.phase, run.done, run.total = "done", done, total
	if #failed == 0 then
		run.result = "success"
	else
		run.result, run.failed = "failure", failed
		run.reason = failed[1] .. (#failed > 1 and ("; " .. (#failed - 1) .. " more") or "")
	end
	Self.Log("daily run finished: " .. run.result .. " (" .. done .. "/" .. total .. ")" .. (run.reason and (": " .. run.reason) or ""))
end

local function runActive()
	local run = Self.run
	return run and not run.result and (run.phase == "accepting" or run.phase == "hunting" or run.phase == "returning")
end

--- The bills the daily routine expects (the selected expansions; elite bills only with "Include elite marks"), in board order, split into
--- the ones held as key items and the ones that are not. Each entry: { billId, label, expansion, elite, item, held, slots, done }, where
--- `slots` counts the hunts read from the bill into Hoont.DailyHunt's state and `done` how many of them are done.
--- Returns held, missing.
function Api.GetHeldBills()
	local held, missing = {}, {}
	if not Self.LoadData() then
		return held, missing
	end
	local bag = Self.HeldKeyItems()
	local state, selection = Self.State(), Self.Expansions()
	for _, b in ipairs(Self.BOARDS) do
		if Core.expansionOn(selection, b.label) then
			for _, e in ipairs(Core.billsOfExpansion(b.label, Self.IncludeElite())) do
				local entry = { billId = e.billId, label = Core.BILLS[e.billId].label, expansion = b.label, elite = e.elite, item = e.item,
					held = bag[e.item] == true, slots = 0, done = 0 }
				for _, t in ipairs(state.bills[e.billId].tasks) do
					if t.targetId then
						entry.slots = entry.slots + 1
						if t.isDone then
							entry.done = entry.done + 1
						end
					end
				end
				local list = entry.held and held or missing
				list[#list + 1] = entry
			end
		end
	end
	return held, missing
end

--- Selects the bot mode and clears the timers of an earlier run. Returns true, or false and the reason.
local function beginRun(phase)
	local ok, why = Api.IsAvailable()
	if not ok then
		return false, why
	end
	local list = rawget(_G, "gBotModeList")
	local index = list and GetKeyByValue(Self.MODE_NAME, list)
	if not index then
		return false, "'" .. Self.MODE_NAME .. "' is not in the bot mode list"
	end
	Self.run = { phase = phase, read = {}, acceptFailures = {} }
	for _, bill in pairs(Self.State().bills) do -- timers of an earlier run must not count
		for _, t in ipairs(bill.tasks) do t.waited, t.waitLast, t.searchSince = nil, nil, nil end
	end
	gBotModeIndex, gBotMode = index, Self.MODE_NAME
	ffxivminion.SwitchMode(Self.MODE_NAME) -- stops a running bot
	return true
end

--- Continues an interrupted daily routine without Setup: straight to Run mode with the hunts already in the state. Possible only when
--- every expected bill (GetHeldBills) has its hunts in the state and is either held as a key item or has all of them done (a finished
--- bill may leave the bag). Returns true, or false and the reason (then StartDaily() is the way to go on).
function Api.ResumeDaily()
	if runActive() then
		return false, "a daily run is active"
	end
	local ok, why = Api.IsAvailable()
	if not ok then
		return false, why
	end
	local held, missing = Api.GetHeldBills()
	for _, e in ipairs(missing) do
		if e.slots == 0 or e.done < e.slots then
			return false, e.label .. ": not held as a key item"
		end
	end
	for _, e in ipairs(held) do
		if e.slots == 0 then
			return false, e.label .. ": its hunts were not read yet"
		end
	end
	if #held + #missing == 0 then
		return false, "no bill is expected"
	end
	ok, why = beginRun("hunting")
	if not ok then
		return false, why
	end
	local run = Self.run
	for _, list in ipairs({ held, missing }) do -- the hunts in the state count as read in this run
		for _, e in ipairs(list) do
			for slot, t in ipairs(Self.State().bills[e.billId].tasks) do
				if t.targetId then
					run.read[e.billId .. ":" .. slot] = true
				end
			end
		end
	end
	Self.Accept, Self.AcceptQueue, Self.HuntBoard = nil, {}, nil
	Self.mode = 2
	if not botRunning() then
		ml_global_information.ToggleRun()
	end
	Self.Log("daily run resumed: " .. #held + #missing .. " bills, hunting")
	return true
end

--- Starts the daily routine. Returns true, or false and the reason. Safe to call again after Stop(): the hunts already done stay done.
function Api.StartDaily()
	local ok, why = beginRun("accepting")
	if not ok then
		return false, why
	end
	Self.mode = 1
	if not Self.StartAcceptAll() then
		local reason = Self.acceptMessage or "nothing to accept"
		Self.run = nil
		return false, reason
	end
	if not botRunning() then
		ml_global_information.ToggleRun()
	end
	Self.Log("daily run started")
	return true
end

--- Forgets every hunt read from the bills (Core.resetState, like the mode's Reset button) and saves the empty state. The next Setup
--- reads the bills again, including their done flags. Refused while a run is accepting, hunting or returning. Returns true, or false and the reason.
function Api.ResetBills()
	if runActive() then
		return false, "a daily run is active"
	end
	Core.resetState(Self.State())
	Self.SaveState()
	Self.Log("bills reset through the Api")
	return true
end

--- Stops the run and the bot. The run can be started again with StartDaily().
function Api.Stop()
	local run = Self.run
	if run and not run.result and run.phase ~= "stopped" then
		stop(run, "stopped by the caller")
	elseif botRunning() and gBotMode == Self.MODE_NAME then
		ml_global_information.ToggleRun()
	end
end

--- Progress of the run: { phase = "idle"|"accepting"|"hunting"|"returning"|"done"|"stopped", result = nil|"success"|"failure",
--- reason = one line (failures), stopReason, accept = summary lines, acceptBoard/acceptIndex/acceptTotal, done, total,
--- failed = list of "<bill>: <target> (<why>)" (when finished) }.
function Api.GetRun()
	local run = Self.run
	if not run then
		return { phase = "idle", done = 0, total = 0, accept = {}, failed = {} }
	end
	local _, done, total = evaluate(run)
	return {
		phase = run.phase, result = run.result, reason = run.reason, stopReason = run.stopReason,
		accept = copyList(Self.AcceptSummary), acceptBoard = Self.AcceptBoard and Self.AcceptBoard.label,
		acceptIndex = Self.acceptIndex, acceptTotal = Self.acceptTotal,
		done = run.done or done, total = run.total or total, failed = copyList(run.failed),
	}
end

--- Advances the run (called about once a second from Hoont.DailyHunt's Gameloop.Update handler).
function Api.Update()
	local run = Self.run
	if not run or run.result or run.phase == "stopped" then
		return
	end
	local running = botRunning()
	if run.phase == "accepting" then
		if Self.Accept ~= nil or #(Self.AcceptQueue or {}) > 0 then
			if not running then
				stop(run, "the bot was stopped while accepting bills")
			end
			return
		end
		run.acceptFailures = copyList(Self.AcceptFailures)
		Self.mode, run.phase = 2, "hunting" -- the mode reads Self.mode every pulse, so no restart is needed
		Self.Log("daily run: bills accepted, hunting")
		if not running then
			stop(run, "the bot was stopped after accepting bills") return
		end
	end
	if run.phase == "hunting" then
		if not Self.HasCurrentHunt() and Self.NextHunt() == nil then
			run.phase, run.returnSince = "returning", os.time()
			Self.Log("daily run: no hunt left, returning to the idle location")
		elseif not running then
			stop(run, "the bot was stopped while hunting")
			return
		end
	end
	if run.phase == "returning" and (not running or os.difftime(os.time(), run.returnSince) > RETURN_TIMEOUT) then
		finish(run)
	end
end
