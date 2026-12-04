---@meta
-- LuaLS annotations of Hoont.DailyHunt: the DailyHunt bot mode works through the daily mark (Mob Hunt)
-- bills, ARR to Dawntrail. Setup reads the open Mobhunt windows (and can walk to the boards and accept bills), Run kills the
-- targets, Explore roams a zone and traces where hunt targets stand. Bill layout and names come from the game's own data
-- (MINION's native Data API); spawn positions from positions\*.lua plus the ones learned in game.
--
-- For the editor only: MINION never loads this folder (it is not in module.def). To use it, add this folder to the Lua language
-- server's library, e.g. in .luarc.json: "workspace.library": ["<path to>/Hoont.DailyHunt/Defs"].
-- The mod depends only on minionlib and FFXIVMINION; the globals they provide (Entity, ml_task, ml_cause, GUI, ...) are not
-- annotated here.
---@diagnostic disable: duplicate-set-field, duplicate-doc-field, missing-fields

---The one global the mod adds (besides the HoontDailyHuntMode class).
---@class Hoont
---@field DailyHunt Hoont.DailyHunt
Hoont = {}

------------------------------------------------------------------------------------------------------------------------
-- Hoont.DailyHunt.Core.lua: game-independent logic (uses no MINION globals)
------------------------------------------------------------------------------------------------------------------------

---Expansion key of Core.BILLS.exp / Core.EXPANSIONS.key.
---@alias HoontHuntExpansion "ARR"|"HW"|"StB"|"ShB"|"EW"|"DT"

---A bill type (MobHuntOrderType row 0..21).
---@class HoontHuntBillMeta
---@field label string e.g. "Tier 1 Marks (DT)".
---@field exp HoontHuntExpansion
---@field elite boolean? Weekly elite bill (one target).
---@field item integer The bill's key item ID (in bag 2004 while held).

---One slot of a bill.
---@class HoontHuntTask
---@field targetId integer? MobHuntTarget row (nil = empty slot).
---@field contentId integer? BNpcName ID of the mark.
---@field name string
---@field isDone boolean
---@field isBuggy boolean Given up (2 failed attempts or 2 deaths); unticked in the GUI to retry.
---@field why string? Why the hunt was given up (listed in the failures of the public run).
---@field attempts integer
---@field deaths integer
---@field ambiguous boolean Several bills could hold this entry; shown under the first.
---@field kills integer? Kills so far (from the window; not saved).
---@field needed integer? Kills needed.

---@class HoontHuntBillState
---@field tasks HoontHuntTask[] 5 slots.

---@class HoontHuntState
---@field bills table<integer, HoontHuntBillState> By bill ID.

---Name lookup built from the hunt targets (Hoont.DailyHunt.Data).
---@class HoontHuntIndex
---@field byName table<string, integer[]> Normalized name (any language) → target rows.
---@field targets table<integer, HoontCoreHuntTarget>

---A Mobhunt window entry (Core.parseControl).
---@class HoontHuntParsed
---@field slot integer 1..5.
---@field name string Target name as shown.
---@field targets integer[] Matching target rows.
---@field elite boolean
---@field hint integer? Bill ID the window text proves.
---@field done boolean? Completion flag (nil = unknown).
---@field kills integer?
---@field needed integer?

---A spawn position.
---@class HoontHuntPosition
---@field mapId integer Territory.
---@field pos {x: number, y: number, z: number}
---@field fateId integer? The mark is a FATE boss.
---@field chainFateId integer?
---@field chainFateId2 integer?
---@field noFly boolean?
---@field points HoontHuntPoint[]? Spawn points, best first. Loaded entries always have it (one entry = pos; FATE entries one).
---@field learned boolean? Learned at runtime (not from a positions file).
---@field learnedPoints boolean? Some points were learned at runtime.

---A spawn point.
---@class HoontHuntPoint
---@field x number
---@field y number
---@field z number
---@field n integer? Sightings it is built from.

---A learned record (saved under "Learned", keyed by tostring(contentId)).
---@class HoontHuntLearned
---@field mapId integer
---@field pos {x: number, y: number, z: number}
---@field points HoontHuntPoint[]? Learned spawn points.
---@field cand HoontHuntPoint[]? Candidates still short of their sightings (at most 16).

---An open hunt (Core.openHunts / nextHunt).
---@class HoontHuntOpen
---@field task HoontHuntTask
---@field billId integer
---@field slot integer
---@field position HoontHuntPosition?
---@field fate integer? FATE ID.
---@field zoneId integer? Territory from the hunt targets table.
---@field zoneOnly boolean? Only the zone is known: travel there and roam.
---@field level integer? Remembered when the mark is first seen (job switch).

---Selection context.
---@class HoontHuntContext
---@field includeElite boolean
---@field fateLast boolean?
---@field expansions table<string, boolean>? nil = all.
---@field positions table<integer, HoontHuntPosition> By contentId.
---@field visible table<integer, any>? contentId → entity in view.
---@field zones table<integer, integer>? contentId → territory.
---@field mapId integer? Current map (nextHunt).
---@field pos {x: number, y: number, z: number}? Player position (nextHunt).
---@field fateActive (fun(fateId: integer, position: HoontHuntPosition?): boolean)?

---One hunt target sighting (trace file line).
---@class HoontHuntSighting
---@field t integer? os.time().
---@field id integer contentId.
---@field map integer
---@field x number
---@field y number
---@field z number
---@field lv integer?
---@field fate integer?
---@field n string? Name.
---@field hp number? HP percent when seen.
---@field combat boolean? In combat when seen.

---@class HoontHuntTrace
---@field points table<string, {x: number, y: number, z: number}[]> "id@map" → kept points.
---@field count integer

---Summary entry of Core.summarize.
---@class HoontHuntSummary
---@field mapId integer
---@field pos {x: number, y: number, z: number} Centre of the biggest group.
---@field n integer Group size.
---@field total integer Sightings.
---@field groups integer

---The game side of Core.acceptStep.
---@class HoontHuntAcceptEnv
---@field now fun(): number Seconds.
---@field board fun(): Entity? The board on this map.
---@field near fun(e: Entity): boolean Within interact range (4.5 y).
---@field travel fun() Request the walk to the board.
---@field interact fun(e: Entity)
---@field menu fun(): boolean Board menu (SelectString) open.
---@field choose fun(line: integer) SelectConversationLine.
---@field bill fun(): boolean A Mobhunt window is open.
---@field slots fun(): string? Its slot text ("1/5").
---@field useItem fun(itemId: integer, attempt: integer?) Opens a bill through its key item.
---@field read fun() Record the open window (ReadWindows).
---@field page fun() Next page.
---@field accept fun()
---@field yesno fun(): boolean Replace confirmation open.
---@field answer fun(yes: boolean)
---@field closeBill fun()

---State of an "accept bills" run (Core.newAccept / acceptStep).
---@class HoontHuntAccept
---@field tiers integer[] Tiers to accept at the board, in order (4 = elite).
---@field lines table Menu line keys: [tier] = line, nothing = "Nothing." line.
---@field replace boolean Answer yes when accepting replaces older bills.
---@field items {tier: integer, item: integer}[] Bills already held: read through the key item first.
---@field i integer Current tier index.
---@field j integer Current key item index.
---@field state string "item"|"itemread"|"itemclose"|"itemsdone"|"go"|"interact"|"choose"|"bill"|"read"|"accepting"|"closing"|"after"|"menu"|"finish".
---@field since number?
---@field tries integer
---@field last number?
---@field results table<integer, string> Per tier: "accepted", "replaced", "kept existing", "read", "no response", ...
---@field status string Shown in the GUI.
---@field done boolean
---@field failed boolean
---@field read integer Pages read.
---@field pages integer
---@field pageDelay number? Seconds between pages (default 0.4).
---@field travelTimeout number? Seconds (default 300).
---@field sentNothing boolean?

---@class HoontHuntExpansionInfo
---@field key HoontHuntExpansion
---@field short string
---@field name string

---Daily hunt core logic.
---@class Hoont.DailyHunt.Core
---@field BILLS table<integer, HoontHuntBillMeta> MobHuntOrderType row → bill (0 ARR … 21 Elite DT).
---@field BILL_ORDER integer[] Bill IDs ascending.
---@field BILL_BY_ITEM table<integer, integer> Key item ID → bill ID.
---@field LAYOUT {tier: integer, slot: integer, name: integer, done: integer, kills: integer, needed: integer} Mobhunt window indices: strings [3] tier text, [4] slot ("n/m"), [7] target name; raw data [11] done flag, [9] kills, [19] needed.
---@field EXPANSIONS HoontHuntExpansionInfo[] In release order.
---@field dist3 fun(a: {x: number, y: number, z: number}, b: {x: number, y: number, z: number}): number
Hoont.DailyHunt.Core = {}

---Lower-cases a name for comparison (ASCII only), trims, collapses spaces, drops German declension tokens ([a], [p], [t]).
---@param s any
---@return string
function Hoont.DailyHunt.Core.normalize(s) end
---@param targets table<integer, HoontCoreHuntTarget> The hunt targets.
---@return HoontHuntIndex
function Hoont.DailyHunt.Core.newIndex(targets) end
---Target rows a window string names.
---@param index HoontHuntIndex
---@param name string
---@return integer[]
function Hoont.DailyHunt.Core.findTargets(index, name) end
---Bills that hold target row `targetId` in slot `slot`, ascending.
---@param orders table<integer, HoontCoreHuntOrderType> The bill orders.
---@param targetId integer
---@param slot integer
---@return integer[]
function Hoont.DailyHunt.Core.billsFor(orders, targetId, slot) end
---The bill for a window entry: the hint when it is a candidate, else the first candidate (ambiguous when several).
---@param candidates integer[]
---@param hint integer?
---@return integer? billId
---@return boolean ambiguous
function Hoont.DailyHunt.Core.chooseBill(candidates, hint) end
---Tier 1..3 a bill title proves (digit, ★ glyphs, or a tier word in EN/FR/JA/KO), or nil.
---@param text string?
---@return integer?
function Hoont.DailyHunt.Core.tierOf(text) end
---Bill ID the control name (expansion digit: none ARR, 2 HW … 6 DT) and tier text prove, or nil.
---@param controlName string
---@param tierText string?
---@param elite boolean?
---@return integer?
function Hoont.DailyHunt.Core.hintBill(controlName, tierText, elite) end
---Completion flag from the raw data [11] (strings[11] as fallback): true, false, or nil when unknown.
---@param raw table?
---@param strings table?
---@return boolean?
function Hoont.DailyHunt.Core.doneOf(raw, strings) end
---Kills so far and kills needed from the raw data.
---@param raw table?
---@return integer? kills
---@return integer? needed
function Hoont.DailyHunt.Core.progressOf(raw) end
---Reads one Mobhunt control; nil when no target name is found.
---@param index HoontHuntIndex
---@param controlName string
---@param strings table<integer, string> GetStrings().
---@param raw table? GetRawData().
---@return HoontHuntParsed?
function Hoont.DailyHunt.Core.parseControl(index, controlName, strings, raw) end
---Puts a parsed entry into a bill.
---@param orders table<integer, HoontCoreHuntOrderType>
---@param parsed HoontHuntParsed
---@return integer? billId
---@return integer? targetRow
---@return boolean? ambiguous
function Hoont.DailyHunt.Core.resolve(orders, parsed) end
---Every bill with 5 empty slots.
---@return HoontHuntState
function Hoont.DailyHunt.Core.newState() end
---Empties every slot.
---@param state HoontHuntState
function Hoont.DailyHunt.Core.resetState(state) end
---Records a target the window showed (a slot whose target changed starts over).
---@param state HoontHuntState
---@param billId integer
---@param slot integer
---@param targetId integer
---@param contentId integer
---@param name string
---@param ambiguous boolean?
---@return HoontHuntTask?
function Hoont.DailyHunt.Core.assign(state, billId, slot, targetId, contentId, name, ambiguous) end
---Marks every slot hunting this BNpc done (one kill count serves all bills).
---@param state HoontHuntState
---@param contentId integer
---@return integer marked
function Hoont.DailyHunt.Core.markDone(state, contentId) end
---Plain table for Settings: {["<billId>"] = {["<slot>"] = {targetId, contentId, name, isDone, isBuggy, ambiguous}}} (string keys).
---@param state HoontHuntState
---@return table
function Hoont.DailyHunt.Core.serialize(state) end
---@param saved table?
---@return HoontHuntState
function Hoont.DailyHunt.Core.deserialize(saved) end
---Counters for a bill button.
---@param bill HoontHuntBillState
---@return integer done
---@return integer set
---@return integer total
function Hoont.DailyHunt.Core.counts(bill) end
---Every expansion on.
---@return table<string, boolean>
function Hoont.DailyHunt.Core.allExpansions() end
---nil selects everything; a missing key counts as on.
---@param selection table<string, boolean>?
---@param key HoontHuntExpansion
---@return boolean
function Hoont.DailyHunt.Core.expansionOn(selection, key) end
---@param selection table<string, boolean>?
---@return boolean
function Hoont.DailyHunt.Core.anyExpansion(selection) end
---Territory of a hunt: its position's map, else its zone.
---@param h HoontHuntOpen
---@return integer?
function Hoont.DailyHunt.Core.zoneOf(h) end
---Open hunts in bill order (with a position, in view, or zone-only).
---@param state HoontHuntState
---@param ctx HoontHuntContext
---@return HoontHuntOpen[]
function Hoont.DailyHunt.Core.openHunts(state, ctx) end
---Next hunt: same map first (popped FATE, nearest non-FATE, unpopped FATE unless fateLast, zone-only), then another map.
---@param state HoontHuntState
---@param ctx HoontHuntContext
---@return HoontHuntOpen?
function Hoont.DailyHunt.Core.nextHunt(state, ctx) end
---Merges the positions folder's chunks (later files win); each chunk runs sandboxed where setfenv works.
---@param files {name: string, text: string}[] In load order.
---@return table<integer, HoontHuntPosition> merged
---@return string[] problems
function Hoont.DailyHunt.Core.mergePositionFiles(files) end
---contentId → {territoryId, placeNameId} from the hunt targets.
---@param targets table<integer, HoontCoreHuntTarget>
---@return table<integer, {territoryId: integer?, placeNameId: integer?}>
function Hoont.DailyHunt.Core.placeIndex(targets) end
---Where to look for a mark with no known position: other targets' positions in the same sub-area, then the zone, nearest first,
---skipping points within `near` (default 40) of visited ones.
---@param place table<integer, {territoryId: integer?, placeNameId: integer?}>
---@param positions table<integer, HoontHuntPosition>
---@param want {mapId: integer, placeNameId: integer?, pos: {x: number, y: number, z: number}, visited: table[]?, near: number?}
---@return {x: number, y: number, z: number}[]
function Hoont.DailyHunt.Core.roamPoints(place, positions, want) end
---@return HoontHuntTrace
function Hoont.DailyHunt.Core.newTrace() end
---Adds a sighting unless one of the same target and zone is within `gap` (15) or the target has `cap` (40) points.
---@param trace HoontHuntTrace
---@param s HoontHuntSighting
---@param gap? number
---@param cap? integer
---@return boolean added
function Hoont.DailyHunt.Core.addSighting(trace, s, gap, cap) end
---One trace-file line: "{ t = …, id = …, map = …, x = …, … },".
---@param s HoontHuntSighting
---@return string
function Hoont.DailyHunt.Core.formatSighting(s) end
---@param line string
---@return HoontHuntSighting?
function Hoont.DailyHunt.Core.parseSighting(line) end
---Position per target from sightings (greedy groups within `radius`, default 40; biggest group of the most-seen zone).
---@param sightings HoontHuntSighting[]
---@param radius? number
---@return table<integer, HoontHuntSummary>
function Hoont.DailyHunt.Core.summarize(sightings, radius) end
---[contentId] = { [territoryId] = fateId (0 = not a FATE mark) }; a target without territory is keyed 0 (any zone).
---@param targets table<integer, HoontCoreHuntTarget>
---@return table<integer, table<integer, integer>>
function Hoont.DailyHunt.Core.huntFilter(targets) end
---Is the entity a hunt mark: BNpcName in its bill zone; a FATE mark in its FATE, any other mark in no FATE.
---@param filter table<integer, table<integer, integer>>
---@param contentId integer
---@param mapId integer
---@param fateId integer?
---@return boolean
function Hoont.DailyHunt.Core.isHuntMark(filter, contentId, mapId, fateId) end
---Was the mark at its spawn: not in combat and full HP (missing fields count as yes).
---@param s HoontHuntSighting
---@return boolean
function Hoont.DailyHunt.Core.atSpawn(s) end
---@type number y; default spawn point spread (80).
Hoont.DailyHunt.Core.SPAWN_SPREAD = 80
---@type integer Spawn points per target (8).
Hoont.DailyHunt.Core.MAX_POINTS = 8
---@type integer Sightings a point of a normal target needs (2; elite 1).
Hoont.DailyHunt.Core.MIN_POINT_SIGHTINGS = 2
---The spawn points of an entry: `points`, or { pos }; {} for nil.
---@param entry HoontHuntPosition?
---@return HoontHuntPoint[]
function Hoont.DailyHunt.Core.pointsOf(entry) end
---Spawn points from one target's sightings in one zone: join the nearest point within `spread` (running mean) or start one; points
---with at least `minN` sightings, most first, at most `maxPoints`.
---@param pts {x: number, y: number, z: number}[]
---@param spread? number Default SPAWN_SPREAD.
---@param minN? integer Default 1.
---@param maxPoints? integer Default MAX_POINTS.
---@return HoontHuntPoint[]
function Hoont.DailyHunt.Core.clusterPoints(pts, spread, minN, maxPoints) end
---Index of the nearest unvisited point, or nil.
---@param points HoontHuntPoint[]
---@param visited table<integer, boolean>
---@param pos {x: number, y: number, z: number}?
---@return integer?
function Hoont.DailyHunt.Core.nextPoint(points, visited, pos) end
---Learns from a sighting `p` far (> spread) from every `known` point: candidate, then a point in L.points after `minN` sightings.
---@param L HoontHuntLearned Changed in place.
---@param known HoontHuntPoint[]
---@param p {x: number, y: number, z: number}
---@param spread? number
---@param minN? integer
---@param maxPoints? integer
---@return boolean added
function Hoont.DailyHunt.Core.learnPoint(L, known, p, spread, minN, maxPoints) end
---The six per-expansion position files in load order.
---@type {name: string, exp: HoontHuntExpansion, maxMap: number}[]
Hoont.DailyHunt.Core.POSITION_FILES = {}
---The POSITION_FILES row of a territory.
---@param mapId integer
---@return {name: string, exp: HoontHuntExpansion, maxMap: number}?
function Hoont.DailyHunt.Core.positionFileOf(mapId) end
---Positions file text `return { [id] = { mapId, pos, [points], [fateId...], [n, total] } }` with `-- header` lines; optional fields only when set.
---@param summary table<integer, HoontHuntSummary>
---@param header? string[]
---@return string
function Hoont.DailyHunt.Core.formatExport(summary, header) end
---"Hunt mark <name> slain! (2/3)" in any language: the "(n/m)" count when the line names the hunt.
---@param line string
---@param names string[]
---@return integer? n
---@return integer? m
function Hoont.DailyHunt.Core.parseKill(line, names) end
---Names (all languages) of a hunt's BNpc.
---@param targets table<integer, HoontCoreHuntTarget>
---@param contentId integer
---@param fallbackName string?
---@return string[]
function Hoont.DailyHunt.Core.namesOf(targets, contentId, fallbackName) end
---Pages of an open bill window from its slot text ("1/5" → 5; blank → 1).
---@param text string?
---@return integer
function Hoont.DailyHunt.Core.slotTotal(text) end
---Bills of an expansion in tier order (tier 4 = elite, only with includeElite).
---@param exp HoontHuntExpansion
---@param includeElite boolean?
---@return {billId: integer, item: integer, elite: boolean, tier: integer}[]
function Hoont.DailyHunt.Core.billsOfExpansion(exp, includeElite) end
---A new accept run.
---@param tiers integer[]
---@param lines table
---@param replace boolean?
---@param items {tier: integer, item: integer}[]?
---@return HoontHuntAccept
function Hoont.DailyHunt.Core.newAccept(tiers, lines, replace, items) end
---One step of the run (does at most one thing).
---@param a HoontHuntAccept
---@param env HoontHuntAcceptEnv
---@return HoontHuntAccept
function Hoont.DailyHunt.Core.acceptStep(a, env) end

------------------------------------------------------------------------------------------------------------------------
-- Hoont.DailyHunt.lua: the bot mode
------------------------------------------------------------------------------------------------------------------------

---Saved as `Settings.Hoont["DailyHunt" .. key]`; hunt state, learned positions and expansions are separate keys
---(DailyHuntState, DailyHuntLearned, DailyHuntExpansions).
---@class Hoont.DailyHunt.Settings
---@field IdleLocation integer Territory to wait at when done (key of LOCATIONS; default 130 Ul'dah).
---@field GC integer Grand Company for the ARR board: 1 Adders, 2 Flames, 3 Maelstrom.
---@field MoveTimeout integer Seconds of travel to a spawn before the hunt counts as stuck (default 300).
---@field SaveHuntsState boolean Keep the hunt list across reloads (default true).
---@field FateLast boolean Don't wait for FATE hunts while others on the map are open.
---@field IncludeElite boolean Also hunt the weekly elite marks.
---@field JobSwitchEnabled boolean
---@field JobForFates integer Index into JOBS.
---@field JobForNonFatesHigh integer
---@field JobForNonFatesLow integer
---@field JobSwitchLevelBorder integer Targets below this level use the low-level job.
---@field SummonCompanionMode integer 1 None, 2 Fate only, 3 All hunts.
---@field LearnPositions boolean Remember where marks are seen.
---@field Debug boolean Log decisions to the console.
---@field RoamTimeout integer Seconds searching a zone for a mark without a position (default 600).
---@field EliteSearchTimeout integer Seconds to look for an elite mark that is not in view before the hunt fails; 0 = forever (default 600).
---@field FateWaitTimeout integer Seconds to wait for the FATE of a FATE hunt to appear before the hunt fails; 0 = forever (default 900).
---@field SpeedHack boolean Raise the flying speed while the DailyHunt mode is selected; paused while another player is within 120 y (default false). Detectable: use at your own risk.
---@field FlySpeed integer Forward flying speed for SpeedHack, 20..60 (game default 20; default 30).
---@field Expansions table<string, boolean> Expansions to hunt, [ARR|HW|StB|ShB|EW|DT] = false switches one off; a missing key counts as on.
---@field ExploreMinutes integer Explore mode duration per zone (default 15).
---@field TracePositions boolean (default false) Write every sighting to logs\Hoont.DailyHunt_positions_<date>.lua (also while the bot is stopped).
---@field ReplaceBills boolean Answer yes when accepting would replace held bills.
---@field SpawnSpread integer Dev Settings: y beyond every known point that makes a learned sighting a new spawn point (default 80).
---@field PointDwell integer Dev Settings: seconds to look at each spawn point of a multi-point target (default 10).

---A hunt board entry.
---@class HoontHuntBoard
---@field label HoontHuntExpansion
---@field gc boolean? ARR: the chosen Grand Company's board (GC_BOARDS).
---@field confirmed boolean Its menu was seen in game; only those can accept bills.
---@field lines table Menu line keys ([tier] = 0-based line, nothing = "Nothing.").
---@field tip string
---@field mapId integer?
---@field pos {x: number, y: number, z: number}? Spot next to the board.
---@field eobj integer? Board EObj contentid.

---The daily hunt mode.
---@class Hoont.DailyHunt
---@field version string
---@field MODE_NAME string "DailyHunt", the name of the bot mode in the FFXIVMinion mode list.
---@field mode 1|2|3 1 Setup, 2 Run, 3 Explore.
---@field targetName string Current hunt's name (GUI).
---@field Settings Hoont.DailyHunt.Settings
---@field Core Hoont.DailyHunt.Core
---@field Data Hoont.DailyHunt.DataModule
---@field JOBS string[] FFXIV.JOBS keys offered by the job switch.
---@field GCS string[] {"Adders", "Flames", "Maelstrom"}.
---@field COMPANION string[] {"None", "Fate only", "All hunts"}.
---@field LOCATIONS table<integer, string> Idle locations by territory.
---@field BOARDS HoontHuntBoard[] ARR, HW, StB, ShB, EW, DT.
---@field GC_BOARDS table<integer, {mapId: integer, pos: table, eobj: integer}> ARR boards per Grand Company.
---@field orders table<integer, HoontCoreHuntOrderType>? Loaded by LoadData.
---@field targets table<integer, HoontCoreHuntTarget>?
---@field index HoontHuntIndex?
---@field place table<integer, {territoryId: integer?, placeNameId: integer?}>?
---@field zones table<integer, integer>? contentId → territory.
---@field dataError string?
---@field nextDataTry number?
---@field StaticPositions table<integer, HoontHuntPosition>? From the positions folder.
---@field positionFiles integer?
---@field positions table<integer, HoontHuntPosition>? Static + learned (cache).
---@field state HoontHuntState?
---@field trace HoontHuntTrace
---@field traceBuffer string[]
---@field sightings HoontHuntSighting[] This session's, for Export.
---@field nextTraceFlush number
---@field traceFailed boolean?
---@field task HoontDailyHuntMode? The running mode task.
---@field visible table<integer, Entity>? Hunt targets in view by contentId (scanned every 2 s).
---@field nextScan number?
---@field huntFilter table<integer, table<integer, integer>>? Core.huntFilter of the loaded targets (built on the first scan).
---@field HuntBoard {mapId: integer, pos: table?}? Board to walk to (Setup).
---@field Accept HoontHuntAccept? Current accept run.
---@field AcceptBoard HoontHuntBoard?
---@field AcceptQueue {board: HoontHuntBoard, run: HoontHuntAccept}[]?
---@field AcceptSummary string[]?
---@field AcceptLast string[]?
---@field acceptIndex integer?
---@field acceptTotal integer?
---@field acceptMessage string?
---@field exportMessage string?
---@field stockCompanion ml_cause? The original c_companion, restored when another mode is selected.
---@field ELITE_SUPPORTED boolean Elite hunting on (a target can have several spawn points); false greys the setting out.
---@field AcceptFailures string[]? Boards whose accept run failed (copied into the Api run).
---@field run HoontDailyHuntRunState? The Api's daily run (Hoont.DailyHunt.Api.lua).
---@field API_VERSION integer 2: GetHeldBills, ResumeDaily (Hoont.DailyHunt.Api.lua)
Hoont.DailyHunt = {}

---Elite bills count only when ELITE_SUPPORTED and Settings.IncludeElite.
---@return boolean
function Hoont.DailyHunt.IncludeElite() end
---For the public API (Api.lua): the hunt Run mode would work on next (nil when none is left).
---@return HoontHuntOpen?
function Hoont.DailyHunt.NextHunt() end
---Is the mode task working on a hunt that is not done or buggy?
---@return boolean
function Hoont.DailyHunt.HasCurrentHunt() end

---Expansions to hunt (missing keys count as on).
---@return table<string, boolean>
function Hoont.DailyHunt.Expansions() end
---@param selection table<string, boolean>
function Hoont.DailyHunt.SetExpansions(selection) end
---Console line when Settings.Debug.
---@param msg any
function Hoont.DailyHunt.Log(msg) end
---Loads the bill orders and targets (Hoont.DailyHunt.Data) once; retries while the native game data is loading (0.5 s) or failed (10 s).
---@return boolean ok
function Hoont.DailyHunt.LoadData() end
---@return integer Bill types loaded.
function Hoont.DailyHunt.CountBills() end
---<LuaMods>\Hoont.DailyHunt\positions
---@return string
function Hoont.DailyHunt.PositionsFolder() end
---Reads every *.lua in the positions folder (file name order, later wins).
---@return table<integer, HoontHuntPosition>
function Hoont.DailyHunt.LoadStaticPositions() end
---Re-reads the positions folder.
---@return integer targets With a position.
---@return integer files
function Hoont.DailyHunt.ReloadPositions() end
---Static + learned positions (learned fill gaps only).
---@return table<integer, HoontHuntPosition>
function Hoont.DailyHunt.Positions() end
---@return HoontHuntState
function Hoont.DailyHunt.State() end
---Saves the state (when SaveHuntsState); see Saved/Save.
function Hoont.DailyHunt.SaveState() end
---Remembers a mark position (saved under "Learned").
---@param contentId integer
---@param mapId integer
---@param pos {x: number, y: number, z: number}
function Hoont.DailyHunt.Learn(contentId, mapId, pos) end
---@return string
function Hoont.DailyHunt.LogFolder() end
---logs\Hoont.DailyHunt_positions_<date>.lua
---@return string
function Hoont.DailyHunt.TraceFile() end
---logs\Hoont.DailyHunt_positions_export.lua
---@return string
function Hoont.DailyHunt.ExportFile() end
---Traces an entity sighting (TracePositions).
---@param e Entity
---@param mapId integer
function Hoont.DailyHunt.Sighting(e, mapId) end
---The sighting record of an entity (with hp percent and combat flag).
---@param e Entity
---@param mapId integer
---@return HoontHuntSighting
function Hoont.DailyHunt.SightingOf(e, mapId) end
---Learns from an entity in view (LearnPositions): marks at their spawn only, 15 y dedup; see Learn.
---@param e Entity
---@param mapId integer
function Hoont.DailyHunt.LearnFrom(e, mapId) end
---Is the BNpcName on an elite bill (from the loaded orders)?
---@param contentId integer
---@return boolean
function Hoont.DailyHunt.IsEliteTarget(contentId) end
---"spawn point k/n, loop m" of the current hunt's route, or nil.
---@return string?
function Hoont.DailyHunt.SearchInfo() end
---Appends buffered sightings to the trace file.
function Hoont.DailyHunt.FlushTrace() end
---Writes this session's sightings plus learned positions as an export file.
---@return string? path
---@return string? err
function Hoont.DailyHunt.ExportPositions() end
---The settings page (drawn in the settings window): headers General, Job Switch, Companion, Dev Settings.
---@param section string? header to open (from OpenSettings(section))
function Hoont.DailyHunt.DrawSettings(section) end
---Reads every open Mobhunt window into the state.
---@return integer entries
function Hoont.DailyHunt.ReadWindows() end
---Marks the hunt done when chat shows its final kill count.
---@param hunt HoontHuntOpen?
---@return boolean done
function Hoont.DailyHunt.CheckDone(hunt) end
---The game side of an accept run at board `b`.
---@param b HoontHuntBoard
---@return HoontHuntAcceptEnv
function Hoont.DailyHunt.AcceptEnv(b) end
---Key item IDs held in bag 2004.
---@return table<integer, true>
function Hoont.DailyHunt.HeldKeyItems() end
---Uses a bill key item (opens its Mobhunt window).
---@param itemId integer
---@return boolean?
function Hoont.DailyHunt.UseKeyItem(itemId) end
---The run for a board: held bills are read through their key item, missing ones accepted at the board.
---@param b HoontHuntBoard
---@param held table<integer, true>?
---@return HoontHuntBoard? board Resolved (ARR: the GC board); nil when the board's menu is unconfirmed.
---@return HoontHuntAccept|string run Or the message.
function Hoont.DailyHunt.PlanAccept(b, held) end
---Starts a run at one board.
---@param b HoontHuntBoard
---@return boolean started
function Hoont.DailyHunt.StartAccept(b) end
---"Accept all bills": one run per checked expansion (key-item-only ones first).
---@return boolean started
function Hoont.DailyHunt.StartAcceptAll() end
---One roaming step for a hunt without a position.
---@param h HoontHuntOpen
---@return boolean acted
function Hoont.DailyHunt.Roam(h) end
---Nearest reachable living mark with this contentId that is not in a FATE.
---@param contentId integer
---@return Entity?
function Hoont.DailyHunt.NearestTarget(contentId) end
---Gameloop.Update handler: every 1 s swaps c_companion while the mode is selected, runs the passive position trace, flushes it every 30 s.
---@param _ string
---@param tick integer
function Hoont.DailyHunt.MonitorMode(_, tick) end

---The bot mode task (registered as the ffxivminion mode "DailyHunt"). Overwatch: death count, dead, off-mesh (90 s → idle
---location), move timeout, chat kill counts. Process: board walk, accept bills, setup read, aggro, choose, map travel, job
---switch, move to spawn, explore, hunt (FATE task or grind combat), idle.
---@class HoontDailyHuntMode : ml_task
---@field name string "HDH".
---@field currentHunt HoontHuntOpen?
---@field search table? Search state of the current hunt (spawn point route), see SearchInfo.
---@field huntStart integer? os.time() when travel to the spawn started.
---@field searchStart integer? os.time() when waiting for a respawn started.
---@field roam {contentId: integer, mapId: integer, visited: table[], started: integer}?
---@field explore {mapId: integer, visited: table[], started: integer}?
HoontDailyHuntMode = {}

---@return HoontDailyHuntMode
function HoontDailyHuntMode.Create() end
---Adds the overwatch and process elements and sets the grind/FATE flags (gAvoidAOE, gGrindDoFates, ...).
function HoontDailyHuntMode:Init() end
---@return boolean false (the mode never completes)
function HoontDailyHuntMode:task_complete_eval() end
---Loads settings.
---@return boolean
function HoontDailyHuntMode:UIInit() end
---The mode's panel in the FFXIVMinion window (Setup/Run/Explore, boards, accept, expansions, bills, seals). Its Settings
---button opens the settings window.
function HoontDailyHuntMode:Draw() end
---Module.Initalize handler: ffxivminion.AddMode, and RegisterHost (settings window, speed hack).
function HoontDailyHuntMode.ModuleInit() end

----------------------------------------------------------------------------------------------------------------------
-- Hoont.DailyHunt.Api.lua: the public surface for other scripts. One call runs the whole daily
-- routine: switch to the DailyHunt bot mode, accept/read all bills (Setup), hunt them (Run), go to the idle
-- location. The run's phase and result are polled with GetRun(). Everything else in Hoont.DailyHunt is internal.
----------------------------------------------------------------------------------------------------------------------

---@alias HoontDailyHuntPhase "idle"|"accepting"|"hunting"|"returning"|"done"|"stopped"

---Internal run record (Hoont.DailyHunt.run).
---@class HoontDailyHuntRunState
---@field phase HoontDailyHuntPhase
---@field read table<string, true> "<billId>:<slot>" read in this run
---@field acceptFailures string[]
---@field result "success"|"failure"|nil
---@field reason string?
---@field stopReason string?
---@field failed string[]?
---@field done integer?
---@field total integer?
---@field returnSince integer? os.time() when the walk to the idle location started

---@class HoontDailyHuntRun
---@field phase HoontDailyHuntPhase
---@field result "success"|"failure"|nil
---@field reason string? one line (failures)
---@field stopReason string?
---@field accept string[] accept summary lines
---@field acceptBoard string? label of the board being accepted at
---@field acceptIndex integer?
---@field acceptTotal integer?
---@field done integer
---@field total integer
---@field failed string[] "<bill>: <target> (<why>)" (when finished)

---@class HoontDailyHuntBillEntry
---@field billId integer
---@field label string
---@field expansion string board label
---@field elite boolean
---@field item integer key item id
---@field held boolean held as a key item
---@field slots integer hunts read from the bill into the state
---@field done integer how many of them are done


---Is a daily run possible now (mode registered, game data loaded, an expansion selected)?
---@return boolean ok
---@return string? reason
function Hoont.DailyHunt.IsAvailable() end

---The bills the daily routine expects (selected expansions; elite bills only with "Include elite marks"), in board
---order, split into the ones held as key items and the ones that are not.
---@return HoontDailyHuntBillEntry[] held
---@return HoontDailyHuntBillEntry[] missing
function Hoont.DailyHunt.GetHeldBills() end

---Continues an interrupted daily routine without Setup: straight to Run mode with the hunts already in the state.
---Possible only when every expected bill has its hunts in the state and is either held or has all of them done.
---@return boolean ok
---@return string? reason when false (then StartDaily() is the way to go on)
function Hoont.DailyHunt.ResumeDaily() end

---Starts the daily routine. Safe to call again after Stop(): the hunts already done stay done.
---@return boolean ok
---@return string? reason
function Hoont.DailyHunt.StartDaily() end

---Forgets every hunt read from the bills (Core.resetState) and saves the empty state. Refused while a run is
---accepting, hunting or returning.
---@return boolean ok
---@return string? reason
function Hoont.DailyHunt.ResetBills() end

---Stops the run and the bot. The run can be started again with StartDaily().
function Hoont.DailyHunt.Stop() end

---Progress of the run ({ phase = "idle", done = 0, total = 0 } when none was started).
---@return HoontDailyHuntRun
function Hoont.DailyHunt.GetRun() end

---Advances the run (called about once a second from the mode's Gameloop.Update handler).
function Hoont.DailyHunt.Update() end

----------------------------------------------------------------------------------------------------------------------
-- Hoont.DailyHunt.Host.lua: settings, logs, settings window (the surroundings of the mode)
----------------------------------------------------------------------------------------------------------------------

---Settings and hunt data are saved in Settings.Hoont["DailyHunt" .. key]: one entry per setting, plus "State" (the hunts read
---from the bills) and "Learned" (spawn points seen in game).
---@param key string
---@return any
function Hoont.DailyHunt.Saved(key) end
---@param key string
---@param value any Assign a table as a whole so MINION saves it.
function Hoont.DailyHunt.Save(key, value) end
---Creates Hoont.DailyHunt.Settings: reads give the saved value or the default, writes save. A table default is copied and saved on first read.
---@param defaults table<string, any>
function Hoont.DailyHunt.HostInit(defaults) end
---One console line per key (the key is remembered).
---@param key string
---@param fmt string string.format pattern (or the plain text)
---@param ... any
function Hoont.DailyHunt.Warn(key, fmt, ...) end
---Opens (or brings to the front) the "DailyHunt Settings" window.
---@param section string? "General", "Job Switch", "Companion", "Dev Settings" or "Speed Hack" (opened once)
function Hoont.DailyHunt.OpenSettings(section) end
---Module.Initalize: draws the settings window every frame (opened only from the mode's Settings button; no menu entry), and
---registers the fly speed hack (Gameloop.Update, every 250 ms).
function Hoont.DailyHunt.RegisterHost() end
---The bills and targets for LoadData: from the native game data.
---@return {orders: table<integer, HoontCoreHuntOrderType>, targets: table<integer, HoontCoreHuntTarget>}? result
---@return string? why Reason when nil ("game data loading" while the load runs).
---@return integer? retryMs When to ask again.
function Hoont.DailyHunt.LoadGameData() end

----------------------------------------------------------------------------------------------------------------------
-- Hoont.DailyHunt.Data.lua: the hunt bills and targets from MINION's native Data API
----------------------------------------------------------------------------------------------------------------------

---A bill type with its orders.
---@class HoontCoreHuntOrderType
---@field type integer MobHuntOrderType.Type
---@field quest integer
---@field eventItem integer Key item ID of the bill.
---@field orders table<integer, {target: integer, kills: integer?, rank: integer?}[]> By MobHuntOrder row: the slots of that order (target = MobHuntTarget row).

---A hunt target (MobHuntTarget row with its names).
---@class HoontCoreHuntTarget
---@field contentId integer BNpcName ID of the mark.
---@field fateId integer 0 = not a FATE mark.
---@field mapRow integer? Map row.
---@field territoryId integer? Territory the mark is in.
---@field placeNameId integer? PlaceName row.
---@field names table<string, string> Name by language (EN, DE, FR, JP, ...); only the languages the game has.
---@field placeNames table<string, string> Place name by language.
---@field name string? English name.
---@field placeName string? English place name.

---@class Hoont.DailyHunt.DataModule
---@field config {api: table?, clock: (fun(): number)?, timeoutMs: integer?, retryMs: integer?, pageSize: integer?} Overrides of the loader's API, clock and limits.
Hoont.DailyHunt.Data = {}

---Starts (or keeps watching) the load of the hunt data; ask again every frame or two until it is ready.
---@return "ready"|"loading"|"failed"|"unavailable" state
---@return {orders: table<integer, HoontCoreHuntOrderType>, targets: table<integer, HoontCoreHuntTarget>}|string|nil result The data when ready, else the reason.
function Hoont.DailyHunt.Data.Ensure() end
---Forgets the data and any load in progress.
function Hoont.DailyHunt.Data.Reset() end
---@return {state: string, why: string?, queries: integer}
function Hoont.DailyHunt.Data.Info() end
