# DailyHunt

A FFXIVMinion bot mode that works through your daily Mark Bills (Hunt Logs), ARR to Dawntrail. It needs nothing but MINION itself
(`minionlib` and `FFXIVMINION`).

## What it does

- **Setup:** reads your open Mark Bill windows and remembers each hunt. It can also walk to the hunt boards and accept the bills for you.
- **Run:** teleports to each target's zone, flies to its spawn point and kills it, then goes to your idle location.
- **Explore:** roams the current zone and records where hunt targets stand (no hunting).
- Bill layout and mob names come from the game's own data, so any client language works and new bills need no update.
- Spawn points ship for every expansion. The mode also learns new ones while you play, and an elite mark with several spawn points is searched point by point.

## Installation

1. Copy the whole `Hoont.DailyHunt` folder to `C:\MINIONAPP\Bots\FFXIVMinion64\LuaMods\`.
2. In game, with the bot attached: `MMOMinion` -> `Reload LUA`.

## Setup

1. In the FFXIVMinion window set the bot mode to **DailyHunt**.
2. Click **Setup**, start the bot.
3. Tick the expansions you want to hunt. Use **Accept all bills** (walks to each board and accepts the bills, or opens bills you already
   hold), or the board buttons (ARR / HW / StB / ShB / EW / DT) to go to one board yourself.
4. Page through every mob of each bill. Paging records the hunts. Bills you already hold can be opened from your key items.

## Run

1. Choose **Run**, start the bot. It hunts everything left on your bills.
2. If a hunt keeps failing it is given up (shown red) so the rest can finish.

## Managing hunts

- Each bill has a button that opens a window with its mobs and their status (done, failed). Set a mob to *failed* to skip it, or to *done*
  if you killed it before setting up. A **Go** button there travels to that mark's spawn point.
- **Reset** forgets every recorded hunt. Re-read your bills afterwards and mark the ones already killed as done, or the bot will hunt them again.
- Elite (weekly) marks are shown, and hunted only with **Include elite marks**.

## Settings

The mode's **Settings** button opens the settings window.

- **General:** idle location, Grand Company (for the ARR board), move timeout, keep hunt state across reloads (recommended), FATE hunts last,
  include elite marks, replace older bills, learn spawn positions, roam / elite-search / FATE-wait limits, Explore minutes,
  position tracing (off by default), export / reload positions, debug log.
- **Job Switch:** a job for FATE hunts and low- and high-level jobs split at a level. The jobs need their gearset numbers set in
  `MMOMinion` -> `FFXIVMinion` -> `Settings` -> `Auto-Equip`.
- **Companion:** never, FATE hunts only, or all hunts (uses a Gysahl Green).
- **Dev Settings:** spawn point spread and the wait at each spawn point.
- **Speed Hack:** flying speed hack and its speed (see below). Off by default.

## Speed hack

**WARNING: changing your movement speed is detectable and can get your account banned. It is off by default. Turn it on only if you accept that risk.**

- When on, your flying speed is raised to **Fly speed** (20 to 60; the game's own is 20) while the DailyHunt bot mode is selected, whether the bot is running or not.
- It pauses and returns to the game's speed while any other player is within 120 y, and also when you select another bot mode or switch it off.
- Do not use it together with another add-on's speed hack. The two would keep undoing each other.

## Spawn positions

The shipped positions are in `positions\`: one file per expansion (`00_arr.lua` to `05_dt.lua`) and `90_manual.lua` for hand-set entries.
Every `*.lua` file there is loaded in name order, and a later file wins for the same mob. Each entry is
`[BNpcName id] = { mapId = <territory>, pos = { x, y, z } }`, optionally with several `points` (spawn points, best first).

**Learn spawn positions** (on by default) needs no setup. A hunt target seen at its spawn, out of combat and at full HP, fills in a target
with no known position or adds a spawn point. Learned points are saved with your settings, not in the files.

## Position tracing (for updating the positions)

Tracing is for adding or correcting positions when a new expansion or game update brings new marks or moves old ones. You don't need it
for normal hunting, so it is **off by default**.

1. Turn on **Trace positions** (Settings -> General).
2. Fly or walk through the zones, or let **Explore** mode roam a zone. Tracing runs whatever bot mode is selected, even while the bot is
   stopped. Each hunt target you see is written to `logs\Hoont.DailyHunt_positions_<date>.lua`, one line per sighting (repeats within 15 y are skipped).
3. Press **Export positions**. It writes `logs\Hoont.DailyHunt_positions_export.lua` from this session's sightings plus the learned positions,
   with each mob's name in a comment.
4. Check the file, copy it into `positions\` under a name that sorts after the shipped files (for example `80_extra.lua`), and press
   **Reload positions** (or reload Lua).
5. Turn **Trace positions** off again.

Hand-set corrections go into `90_manual.lua`, which loads after the expansion files and after an `80_` export.

## Updates

**2026-12-04 - Reimplementation**

A rewrite for the current MINION and Dawntrail, not a patch of the 2022 mod. Earlier history: see the original DHAM.

- Dawntrail bills added, and the weekly elite marks (optional).
- Bills and mob names come from the game's data: no database to maintain, every client language works.
- Spawn points for ARR to Dawntrail in one file per expansion. A target can have several spawn points, searched nearest first; new ones are learned in game and
  can be traced and exported (tracing is off by default) to update the positions for new expansions or game updates.
- Setup: *Accept all bills* (boards and held key items, optionally replacing older bills), board travel buttons, an expansion selector and an Explore mode.
- Held bills are detected in your key items. A held bill is opened and read instead of accepted again, and one whose marks are all done is taken
  again at the board.
- Safe resuming: with *Save state of hunts* on, the hunts read and their progress survive a stop, a Lua reload or a disconnect. Starting a stopped
  daily run again keeps the marks already done. `ResumeDaily` goes straight back to Run only when every expected bill is still held with its hunts
  read (or fully done); otherwise it reports why, and Setup runs first.
- A hunt that keeps failing is given up with a reason; FATE and elite waits have limits; a **Go** button travels to a mark.
- A small scripting interface (`Hoont.DailyHunt.StartDaily`, `Stop`, `GetRun`, ...) to run the whole daily routine from another script.
- The fly speed hack is back: off by default, with a configurable speed, and paused while another player is nearby.
- Removed: the 2017 FATE fork.

## Credits

- [kluya/DHAM](https://github.com/kluya/DHAM) (gafgarion#1120 on Discord) and anahronik, whose original DailyHuntAssistantMode and DHAM mods this is built on.
