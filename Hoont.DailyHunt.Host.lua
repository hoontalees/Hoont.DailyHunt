-- Hoont.DailyHunt.Host: what the bot mode needs from its surroundings (only minionlib and FFXIVMINION). The mode itself (Hoont.DailyHunt.lua) calls only these functions:
--   Self.MODE_NAME                       name of the bot mode in the FFXIVMinion mode list
--   Self.HostInit(defaults)              creates Self.Settings, a table of the declared settings with their defaults
--   Self.LogFolder() / Self.TraceFile()  folder of the logs, dated file of the position trace
--   Self.Warn(key, fmt, ...)             a warning on the console, once per key
--   Self.OpenSettings(section)           opens the settings window (on that header: General, Job Switch, Companion, Dev Settings,
--                                        Speed Hack)
--   Self.RegisterHost()                  called from Module.Initalize: registers the settings window's draw handler (the window
--                                        opens only from the mode's Settings button) and starts the fly speed hack (off by
--                                        default)
--   Self.LoadGameData()                  { orders, targets } of the hunt bills, or nil, why[, retryMs]
--
-- Settings are stored in Settings.Hoont["DailyHunt" .. key], one entry per setting (Hoont.DailyHunt.lua keeps the hunts it has read
-- and the spawn points it has learned there as well, through Self.Saved / Self.Save).
if _G.Hoont == nil then
	Hoont = {}
end
Hoont.DailyHunt = Hoont.DailyHunt or {}
local Self = Hoont.DailyHunt

Self.MODE_NAME = "DailyHunt"

local PREFIX = "DailyHunt"

local function store()
	if Settings.Hoont == nil then
		Settings.Hoont = {}
	end
	return Settings.Hoont
end

local function copyTable(t)
	local out = {}
	for k, v in pairs(t) do
		if type(v) == "table" then
			out[k] = copyTable(v)
		else
			out[k] = v
		end
	end
	return out
end

-- Settings ----------------------------------------------------------------------------------------------------------------------

-- Settings of the host itself (the fly speed hack below)
local HOST_DEFAULTS = { SpeedHack = false, FlySpeed = 30 }
-- Defaults changed from the mode's: position tracing is a tool for updating the shipped positions (new expansions, game updates),
-- not something every user needs, so it starts off.
local HOST_OVERRIDES = { TracePositions = false }

--- Self.Settings.Key reads the saved value, or the default when nothing is saved; Self.Settings.Key = v saves. A table default is
--- copied and saved on first read, so a table changed in place is kept too (a table that is replaced as a whole is saved as well).
---@param defaults table<string, any>
function Self.HostInit(defaults)
	for key, value in pairs(HOST_DEFAULTS) do
		if defaults[key] == nil then
			defaults[key] = value
		end
	end
	for key, value in pairs(HOST_OVERRIDES) do
		defaults[key] = value
	end
	Self.Settings = setmetatable({}, {
		__index = function(_, key)
			local saved = store()[PREFIX .. key]
			if saved ~= nil then
				return saved
			end
			local default = defaults[key]
			if type(default) == "table" then
				default = copyTable(default)
				store()[PREFIX .. key] = default
			end
			return default
		end,
		__newindex = function(_, key, value)
			store()[PREFIX .. key] = value
		end,
	})
end

-- Logs ----------------------------------------------------------------------------------------------------------------------------

--- <LuaMods>\Hoont.DailyHunt\logs
function Self.LogFolder()
	local folder = GetLuaModsPath() .. "Hoont.DailyHunt\\logs"
	if not FolderExists(folder) then
		FolderCreate(folder)
	end
	return folder
end

--- The position trace of today: Hoont.DailyHunt_positions_<date>.lua
function Self.TraceFile()
	return Self.LogFolder() .. "\\Hoont.DailyHunt_positions_" .. os.date("%Y-%m-%d") .. ".lua"
end

local warned = {}

function Self.Warn(key, fmt, ...)
	if warned[key] then
		return
	end
	warned[key] = true
	local text = select("#", ...) > 0 and string.format(fmt, ...) or tostring(fmt)
	d("[DailyHunt] " .. text)
end

-- Fly speed hack ----------------------------------------------------------------------------------------------------------------
-- Setting "Fly speed hack" (off by default): while the DailyHunt bot mode is selected, the flying speed is raised to FlySpeed, bot
-- running or not. It is reset to the game's speed while any other player is within 120 y, when another bot mode is selected, and
-- once when the setting is switched off. Loading screens reset the speed, so it is applied again after a zone change.
-- Forward speed is FlySpeed; backward, strafe and walk keep the game's ratio (default 20 forward, 9 for the others).
local FLY_DEFAULT, FLY_OTHER = 20, 9
local PLAYER_FILTER = "nearest,maxdistance=120,type=1"
local speed = { applied = nil, map = nil, nextCheck = 0 } -- applied = speed last set here (nil = the game's speed)

local function playerNearby()
	local ok, result = pcall(EntityList, PLAYER_FILTER)
	if not ok then
		return false
	end
	if type(result) == "table" then
		return next(result) ~= nil
	end
	return result ~= nil and result ~= false
end

local function updateSpeed(_, tick)
	if tick < speed.nextCheck then
		return
	end
	speed.nextCheck = tick + 250
	local s = Self.Settings
	local on = s.SpeedHack == true and gBotMode == Self.MODE_NAME
	if not on and speed.applied == nil then
		return -- off and nothing to undo: no scan
	end
	if GetGameState() ~= FFXIV.GAMESTATE.INGAME then
		speed.map = nil -- apply again once back in game
		return
	end
	local nearby = on and playerNearby()
	local want = on and not nearby and s.FlySpeed or nil
	local map = Player.localmapid
	if want == speed.applied and (want == nil or map == speed.map) then
		return
	end
	local ok, err
	if want then
		local other = want * FLY_OTHER / FLY_DEFAULT
		Self.Log("fly speed " .. tostring(want))
		ok, err = pcall(function() Player:SetSpeed(0, want, other, other, other) end)
	else
		Self.Log("game speed (player nearby: " .. tostring(nearby) .. ", speed hack: " .. tostring(on) .. ")")
		ok, err = pcall(function() Player:ResetSpeed(0) end)
	end
	if not ok then
		Self.Warn("speed:" .. tostring(err), "Speed hack failed: %s", tostring(err))
	end
	speed.applied, speed.map = want, map
end

local function drawSpeedHack(section)
	if section == "Speed Hack" then
		GUI:SetNextTreeNodeOpened(true, GUI.SetCond_Always)
	end
	if not GUI:CollapsingHeader("Speed Hack##DailyHuntSet") then
		return
	end
	GUI:TextColored(1, .4, .4, 1, "Use at your own risk: changing your speed is detectable.")
	local s = Self.Settings
	local value, changed = GUI:Checkbox("Fly speed hack##DailyHunt", s.SpeedHack)
	if changed then
		s.SpeedHack = value
		speed.nextCheck = 0
	end
	if GUI:IsItemHovered() then
		GUI:SetTooltip("Raise the flying speed while the DailyHunt bot mode is selected, bot running or not. Paused (game speed) while\nanother player is within 120 y. Off by default. Switching it off restores the game speed.\nDo not turn on another add-on's speed hack at the same time: they would undo each other.")
	end
	if s.SpeedHack then
		value, changed = GUI:SliderInt("Fly speed##DailyHunt", s.FlySpeed, 20, 60)
		if changed then
			s.FlySpeed = value
			speed.nextCheck = 0
		end
		if GUI:IsItemHovered() then
			GUI:SetTooltip("Forward flying speed (game default 20). Backward and strafe scale with it.")
		end
	end
end

-- Settings window -----------------------------------------------------------------------------------------------------------------
local window = { open = false, section = nil, focus = false }

--- Opens (or brings to the front) the settings window; `section` is the header to open.
---@param section string?
function Self.OpenSettings(section)
	window.open = true
	window.focus = true
	window.section = section
	Self.Save("SettingsOpen", true)
end

local function drawWindow()
	if not window.open then
		return
	end
	GUI:SetNextWindowSize(460, 560, GUI.SetCond_FirstUseEver)
	if window.focus then
		GUI:SetNextWindowFocus()
		window.focus = false
	end
	local visible
	visible, window.open = GUI:Begin("DailyHunt Settings##DailyHuntSettings", window.open)
	if visible then
		local section = window.section
		window.section = nil -- handed over once: the header opens when asked, then follows the user
		local ok, err = pcall(function()
			Self.DrawSettings(section)
			drawSpeedHack(section)
		end)
		if not ok then
			Self.Warn("settings draw:" .. tostring(err), "Settings window failed: %s", tostring(err))
		end
	end
	GUI:End()
	if not window.open then
		Self.Save("SettingsOpen", false)
	end
end

--- Module.Initalize: the settings window's draw handler and the fly speed hack. The window is opened only from the mode's Settings
--- button (OpenSettings); there is no menu entry.
function Self.RegisterHost()
	window.open = Self.Saved("SettingsOpen") == true
	RegisterEventHandler("Gameloop.Draw", drawWindow, "Hoont.DailyHunt.DrawSettingsWindow")
	RegisterEventHandler("Gameloop.Update", updateSpeed, "Hoont.DailyHunt.SpeedHack")
end

-- Game data -------------------------------------------------------------------------------------------------------------------------

--- The bills and targets from the native game data (Hoont.DailyHunt.Data.lua). While the load runs it answers nil with a 0.5 s
--- retry time; when the native Data API is not ready yet or the load failed, nil with the reason.
function Self.LoadGameData()
	local state, result = Self.Data.Ensure()
	if state == "ready" then
		return result
	end
	if state == "loading" then
		return nil, "game data loading", 500
	end
	if state == "unavailable" then
		return nil, tostring(result), 2000
	end
	return nil, tostring(result or "game data not available")
end
