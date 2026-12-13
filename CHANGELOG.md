# Changelog

Release notes for Redline ZE. The newest release is also summarised in the [README](README.md).

## Unreleased

* **Player feedback (`rlze_feedback`, new plugin):** `!suggest <idea>` and `!bug <what went wrong>` (also `!feedback`) send feedback to a Discord channel through a webhook, tagged with the player's name, SteamID (with a profile link), map, round number and time into the round, team, class and, for bugs, a `setpos` line for the player's position. Every message is also saved to `addons/sourcemod/logs/rlze_feedback.log`. Per-player cooldown (`sm_rlze_feedback_cooldown`, 60 s) and per-map cap (`sm_rlze_feedback_max_per_map`, 5), kept across reconnects; admins skip them. Player text can't ping anyone and its Discord formatting is escaped. A chat tip advertises the commands every 3rd round (`sm_rlze_feedback_advert`).
* The webhook URL lives only on the server in `configs/redline_ze/feedback.cfg` (gitignored; template: `feedback.example.cfg`) and is never printed or logged. `sm_rlze_feedback_test` (root) reloads it and posts a test card.
* Discord needs the [REST in Pawn](https://github.com/ErikMinekus/sm-ripext) extension (`rip.ext`, 64-bit build included). Without it the plugin still loads and logs locally. Its include files are vendored in `scripting/include/` so CI can compile.
* **ZM (zombie survival) maps (`rlze_core`):** Redline now also runs on `zm_*` maps (hold-out maps such as `zm_krusty` or `zm_atix_helicopter`, ported with the same `tools/` porter). In ZM mode the Survivors win when the round timer runs out (on ZE maps the Zombies still win), Zombies respawn without a life limit (`sm_rlze_zm_zombie_lives`, `0` = infinite) and a map without its own round time gets a 4-minute round (`sm_rlze_zm_roundtime`, `240`). ZM mode is on for every `zm_*` map by default; `sm_rlze_zm_mode` in a map profile's `convars` can force it on or off for one map. Keep new ZM maps out of `mapcycle.txt` until they have been playtested.
* **GitHub issue forms:** Bug report and Feature request templates for turning feedback into issues.
* **Playtest #3 fixes:**
  * **Stronger explosion knockback (`rlze_combat`):** Survivor explosions (rockets, grenades, stickies, bow blasts) push Zombies harder (`sm_rlze_kb_blast_mult`, `1.40`), and every push now goes away from the Survivor who fired instead of away from where the blast went off (a blast at a Zombie's feet pushed it in a random direction, and a sticky trap threw Zombies forward, towards the Survivors).
  * **Zombies can't just walk back in (`rlze_combat`):** The small upward pop on a knocked-back Zombie is now the same for every class and high enough to lift it off the floor (`sm_rlze_kb_upward_lift`, `165` → `200`; Heavy, Soldier, Demo and Pyro Zombies used to stay glued to the floor, so ground friction ate most of the push). A knockback hit also slows the Zombie for a moment (`sm_rlze_kb_stun_time` `0.30` s, `sm_rlze_kb_stun_slow` `0.40`), no stun stars or sound.
  * **Bow blasts (`rlze_combat`):** A Survivor Sniper's exploding arrow now knocks Zombies back on its own (`sm_rlze_bow_explosion_kb`, as if `90` damage, half at the edge of the blast), and the Sniper's own arrow exploding next to them launches them like a rocket jump (`sm_rlze_bow_jump_force`, `450`, no self-damage).
  * **No pickups from the dead (`rlze_combat`):** Ammo boxes and weapons dropped by dying players (both teams) are removed, so Zombies can't pick them up (`sm_rlze_remove_death_drops`).
  * **Slanted ladders (`rlze_combat`):** On a diagonal ladder players now climb along the ladder's face instead of straight up, so they no longer slide off or snag and crawl. Vertical ladders climb as before.
  * **Nuke ends the round (`rlze_core`):** TF2 credits a map kill to the last Survivor who hurt the Zombie, so a nuke during a defense barely counted as a map kill and the round could softlock. Map kills are now told apart by what dealt the damage (`trigger_hurt`, `point_hurt`, explosions, the world). Zombies that respawn while the nuke is still killing no longer block the win, and the kill window is now 2.5 seconds between kills instead of 1.5 seconds from the first.
  * **Every round resets the map (`rlze_core`):** Plugin-ended rounds always use Redline's own `game_round_win` with `force_map_reset`, never a map's own one, which can be set not to reset the map.
  * **Item diagnostics (`rlze_items`):** The server log now says how many map items were found each round, and why an item use did nothing (buttons locked by the map, or missing).
  * **`!nomlist` / `!noms` (`rlze_votes`):** Shows the maps nominated for the next map vote and who nominated them. Nominations are capped at 4 maps, one per player (`sm_rlze_max_nominations`, sets mapchooser's `sm_mapvote_include`; `0` leaves mapchooser alone).
* **Ported-map audit fixes:**
  * **Templated items (`rlze_items`):** Items a map spawns from a `point_template` (`templated 1` in the profile) can now be picked up. The template removes them at map start, so the plugin now waits for the template's `OnEntitySpawned` and finds the new carrier by name, or by name plus the `&0001` suffix a template adds when it renames what it spawns; the item's buttons are found with the same suffix. Items that are not templated work as before.
  * **New map profile keys (`rlze_mapbridge`):** `extra_button_classes` lists more button classnames (such as `momentary_rot_button`) that glow and are pressed by hitting them; `hurt_scale` multiplies `trigger_hurt` damage to players on one map. Both default to the old behaviour (no extra classes, `1.0`), and no shipped profile sets them yet. `validate_profiles.py` checks both.
  * **Edict cap is no longer silent (`rlze_mapbridge`):** When a button or breakable sits above the 2048-edict state arrays, the server log says so once per round instead of the button silently never glowing or registering.
* **Playtest feedback fixes (Dec 12 reports):**
  * **One hit infects (`rlze_core`):** A Zombie melee hit now turns a Survivor at once, whatever their health, so eating or being healed can no longer out-heal Zombies. Zombie Demomen and Spies need a few hits instead (`sm_rlze_infect_hits_demo`, `sm_rlze_infect_hits_spy`, `2` each, counted per Survivor); a Zombie Spy backstab infects at once. Uber, Bonk and a ready Dead Ringer protect as before.
  * **Infections in the kill feed (`rlze_core`):** Shown as the Zombie killing the Survivor instead of a chat line.
  * **No respawns after the stage is beaten (`rlze_core`, `rlze_mapbridge`):** Once the map's stage-clear message arms the stage auto-win, nobody respawns for the rest of that round, and the round is forced to end 12 s later if it is somehow still running. New native `RLZE_BlockRespawnsStageCleared`.
  * **Zombie class change window (`rlze_core`):** A Zombie can change class once, on the spot, within `20` s of an Alpha spawn (`sm_rlze_class_change_alpha`) or `5` s of a regular spawn or infection (`sm_rlze_class_change_zombie`), keeping its position and share of health.
  * **Zombie Sniper climb limit (`rlze_combat`):** One wall-climb boost per `1.5` s (`sm_rlze_sniper_climb_cooldown`), at most `3` before landing (`sm_rlze_sniper_climb_max`); boost speed `sm_rlze_sniper_climb_speed`.
  * **Less Soldier air control (`rlze_combat`):** Survivor Soldiers get half the air control while rocket jumping (`sm_rlze_soldier_air_control`, `0.5`), through TF2's own blast-jump air control attribute. `sm_rlze_demo_air_control` exists for Demomen but stays at stock.
  * **Stock Caber (`rlze_combat`):** The Ullapool Caber explosion no longer goes through the Survivor blast-jump nerf.
  * **!stuck (`rlze_combat`):** World geometry now counts in its checks, and it won't send a player back to their last safe spot through a door or wall.
  * **Spy cloak (`rlze_classes`):** `sm_rlze_cloak_drain_rate` is replaced by `sm_rlze_cloak_time_scale` (`0.75`): every watch lasts 75% of its stock time (stock watch 7.5 s, it was about 4.5 s).
  * **Engineer buildings (`rlze_classes`):** Survivors walk through buildings they didn't build (`sm_rlze_building_passthrough`); the builder and Zombies still collide. Buildings can't be placed within `192` units of a map teleport destination (`sm_rlze_nobuild_teleport_radius`); they are removed and refunded.
  * **Third person (`rlze_mapbridge`):** `!tp` / `!thirdperson` and `!fp` / `!firstperson`, for everyone on every map.
  * **Homing rockets (`rlze_mapbridge`):** New map profile key `homing_targets`; on such maps Survivor Soldier rockets curve gently toward those entities when already flying roughly at them (`sm_rlze_rocket_homing*`). `ze_best_korea_css2_tf2` uses it for its baby boss.
  * **Maps:** `ze_best_korea_css2_tf2` profile added with a 25 s outbreak timer (was 15). New entity patch for `ze_mirrors_edge_reborn_v4_3_tf2` keeps players from standing on the zipline rope; `bsp_entity_patch.py` can now add entities.
* **Quick test fixes (Dec 12):**
  * **Minigun and shotgun fire no longer pins Zombies in place (`rlze_combat`):** Each bullet or pellet stopped a Zombie's run, but alone pushed too little to lift it off the floor or slow it, so a Zombie under minigun fire just stood still and walked in again the moment the Heavy switched target. Hits now add up over a short window (0.3 s): a stream of small hits lifts and slows the Zombie like one big hit, so it is pushed back instead of frozen. The slow now lasts `1.0` s instead of `0.30` s (`sm_rlze_kb_stun_time`, refreshed while the Zombie keeps getting hit), so sweeping fire across a horde slows all of it. Slow strength is unchanged (`sm_rlze_kb_stun_slow`, `0.40`).
  * **Rounds always end when a team is gone (`rlze_core`):** The round now ends whenever no Survivor is alive (killed, `kill` / `explode`, disconnected, moved to spectator) or no Zombie is left in play (out of lives, disconnected, spectator). A once-a-second check backs up the event-based one, a disconnecting player is no longer counted as still alive for one frame, and any mid-round team change triggers the check.
  * **A single nuked Zombie counts as a wipe (`rlze_core`):** With only one Zombie in play, one map kill now ends the round as a Survivor win (as in CS:S); before, the wipe needed at least 2 map kills, so on a small server the nuke never ended the round.
  * **Round-end safety net (`rlze_core`):** Every plugin-ended round is logged with its reason. If the win didn't take 1.5 s later, the plugin retries through the map's own `game_round_win`, and as a last resort restarts the round (`mp_restartgame 1`), instead of the round running on with Redline's checks switched off.
* **Review follow-ups (Dec 13):**
  * **Button lookup is cached (`rlze_mapbridge`):** Hit-to-press used to walk the whole entity list for every shot fired (each pellet and minigun bullet goes through the crit check). Buttons are now collected once at round setup, plus any a map spawns later, and each shot only checks that list.
  * **Glow orbs respect edict headroom (`rlze_mapbridge`):** Once fewer than `sm_rlze_glow_edict_reserve` (`256`) edicts are free, the remaining glow orbs are skipped for that round and the server log says so once; buttons and breakables keep their colour tint.
  * **`ze_minecraft_adventure_v1_2c_tf2`:** New entity patch removes the map's `exec minecraftconfig` / `exec MinecraftDisableSkins` at map spawn. The installed map still ran them through its `point_servercommand` (the cfg only holds CS:S/Zombie:Reloaded settings, but a map-driven `exec` runs with server rights).
  * **Momentary buttons:** `ze_winter_bash_v3_b3_tf2` (two cogs) and `ze_mirrors_edge_reborn_v4_3_tf2` (the crank) now list `momentary_rot_button` in `extra_button_classes`, so they glow and react to hits.
  * **One drop message (`rlze_items`):** Dropping an item with the TF2 drop key no longer prints a second, private "Dropped" line under the public one.
  * **Tooling:** All 7 plugins take their version from `RLZE_VERSION`, and CI checks it (`tools/check_versions.py`) against the README badge and CHANGELOG. `tools/port_map.sh` reads its paths from `CSS_VPK`, `RAW_MAPS_DIR`, `TF2_DIR` and `FASTDL_MAPS_DIR` and only adds a map to the mapcycle/nominations with `--mapcycle` (the rotation is curated). Audit docs updated for the features that landed since the audit.

## v1.3.9

Map buttons are now pressed by hitting them and items are picked up by walking into them, so `E` only uses items:

* **Hit to press (`rlze_mapbridge`):** Players press **Green**-glowing map buttons by hitting them with a melee weapon, or by shooting them from melee range (within `108` units, set by `sm_rlze_button_hit_range`, and in line of sight). Pressing `E` while looking at a button shows a reminder instead. A chat tip explains this at the start of every round.
* **Both teams press buttons:** Zombies can press map buttons too, as in CS:S ZE (`sm_rlze_zombie_buttons 1`). A map profile can limit one map to Survivors with `human_only_buttons "1"`. Map-made team filters on buttons keep working, because Zombies (RED) and Survivors (BLU) use the same team numbers as CS:S Terrorists and Counter-Terrorists.
* **Walk-over item pickup (`rlze_items`):** A Survivor picks up a free map item by walking into it (within `64` units of their body and in line of sight, set by `sm_rlze_item_range`). No key press, so there is no `E`-spam race for items. Whoever drops an item has to step away before they can pick it up again.
* **`E` uses items:** `E` (`MEDIC!`) uses the item you hold (`sm_rlze_item_use_key` now defaults to `0`) and nothing else, so it can't misfire on a button or a pickup.
* **Item buttons skipped:** Buttons that ride on a player (item buttons) are never pressed by hitting, so shooting while holding an item doesn't fire it. 14 missing item buttons were added to `ze_paranoid_rezurrection_v12_b2`'s `ignore_buttons`.
* Buttons the map itself makes shootable ("Damage Activates") and touch buttons work exactly as before.

## v1.3.8

Fixes from the v1.3.7 code review:

* **No more false Survivor wins (`rlze_core`):** The "every Zombie wiped at once" rule now needs the map to kill at least 2 Zombies, and at least half of the Zombies still in play, within 1.5 seconds (a finale nuke). One Zombie falling into a kill pit while the others wait to respawn no longer hands the Survivors the round.
* **Reconnecting keeps Zombie lives (`rlze_core`):** A Zombie that leaves mid-round gets its lives used, out-of-lives state and Alpha status back if it rejoins that round (by SteamID), so `retry` can't refill Zombie lives or drop the Alpha suicide block.
* **One outbreak countdown at a time (`rlze_core`):** A round restart during setup (`mp_restartgame` from a map, an admin restart) no longer leaves a second countdown running at double speed.
* **`!stuck` can't pass through doors (`rlze_combat`):** It now only uses the player's last free spot from the past 4 seconds (within 256 units) and nearby spots the player's hull can reach from there. If there is none, it refuses instead of guessing.
* **Pyro airblast cooldown reworked (`rlze_combat`):** The cooldown now starts after an airblast has actually fired, instead of on the press itself (which could block the airblast that started it).
* **No damage through walls (`rlze_combat`, `rlze_classes`):** Huntsman arrow explosions and Spy Freeze Mines need a clear line (no world / brush geometry) to the Zombie.
* **Held E (`rlze_mapbridge`):** Map buttons are pressed once when E goes down, instead of rescanning every button every tick while E is held.
* **Stage auto-win guard (`rlze_mapbridge`):** A stage-clear message only arms the fallback win once the round is active and at least 30 seconds old, so a "Stage 1 cleared!" announced at the start of the next stage no longer ends it.
* **Longer profile lists (`rlze_mapbridge`):** `ignore_buttons`, `boss_counters` and `boss_breakables` can now be up to 1023 characters (was 255; two profiles were close to the limit).
* **Item re-pickup delay (`rlze_items`):** A dropped item can't be picked up again for 3 seconds, so drop / re-grab spam can't replay the map's pickup relay.
* **Leader votes by userid (`rlze_classes`):** Votes for a Survivor who left no longer count for whoever takes their player slot.

## v1.3.7

Fixes from the code review of v1.3.4–v1.3.6:

* **Sanitizer bypasses closed (`tools/css2tf2_porter.py`):** Every `Command` input is now checked, however it is targeted (by classname, wildcard, `!self`...), not just outputs aimed at a `point_servercommand` by name. Commands built at runtime with `AddOutput` are checked too. Statements containing a newline or other control character are blocked, and TF2 VScript inputs and keyvalues (`RunScriptCode`, `vscripts`...) are removed. Outputs aimed at `point_clientcommand` are left alone. New regression tests: `python3 -I tools/test_servercmd_sanitizer.py`.
* **Round no longer stalls (`rlze_core`):** If the last Zombie leaves for spectator while waiting to respawn, the round now ends instead of running on to the timer.
* **Blast-jump clamp (`rlze_combat`):** The lethal-hit clamp now uses the final damage (`OnTakeDamageAlive`), so wounded Soldiers' normal rocket jumps keep their full push.
* **Operator settings kept at boot (`rlze_combat`, `rlze_mapbridge`):** When `rlze_core` loads before `server.cfg` has run, the modules wait for the map's configs before recording the "pre-Redline" values, so non-ZE maps get the operator's settings back rather than engine defaults.

## v1.3.6

* **Map server-command sanitizer (`tools/css2tf2_porter.py`):** When a map is ported, every `point_servercommand` statement is checked against an allowlist (`say` / `sm_*say`, `roundtime_new`, `mp_restartgame`, `sm_slay`, movement settings). CS:S-only settings are dropped, CS:S `mp_roundtime N` becomes Redline's `roundtime_new N×60`, and anything else (e.g. `exec`) is removed and listed for review; `--allow-servercmd VERB` keeps a verb you have checked. The porter also lists `.cfg` files a map packs inside its BSP.
* **No more movement settings leaking between maps (`rlze_mapbridge`):** Maps that change `sv_gravity`, `sv_airaccelerate`, `sv_accelerate`, `sv_friction`, `sv_wateraccelerate`, `sv_maxspeed`, `phys_pushscale` or `sv_turbophysics` no longer carry those values into the next map: they are recorded at map start and restored at map end and on unload.
* **Docs:** Release notes for older versions moved to [`CHANGELOG.md`](CHANGELOG.md). The controls table now says map buttons can be pressed by all players unless a map profile sets `human_only_buttons 1`.

## v1.3.5

Reliability patch from the second external review:

* **Server-command permission (`rlze_mapbridge`):** Setting `sm_rlze_allow_point_servercmd 0` now restores the server's own `sv_allow_point_servercommand` value immediately, instead of leaving it on `always`. The default stays `1` because 21 of the 22 bundled maps drive their HUD timers and messages through `point_servercommand`; only host maps you trust.
* **Core unload / reload (`rlze_combat`, `rlze_mapbridge`):** When `rlze_core` unloads, both modules restore every server setting they changed, and the map bridge removes its button glows and flashlights. When core loads again they re-apply their settings and map setup.
* **Last Survivor at the outbreak (`rlze_core`):** If the outbreak itself leaves a single Survivor (e.g. a 2-player round), they get the Last Survivor buff right away.
* **Alpha replacement on any spectator move (`rlze_core`):** A `player_team` handler catches the last Zombie being moved to spectator by an admin or another plugin, not just by the `spectate` / `jointeam` commands.

## v1.3.4

* **Last Survivor buff (`rlze_core`):** The last Survivor standing gets `+585` HP, mini-crits and `2s` of uber, with the announcer's last-man line (`sm_rlze_lasthuman`, `_hp`, `_uber`).
* **Turn stuns (`rlze_core`):** A Survivor infected in place can't move or attack for `3s` (`sm_rlze_infect_stun`), so fresh Zombies can't chain-infect. Alpha Zombies are stunned and ubered for `3s` after spawning, giving Survivors a head start (`sm_rlze_alpha_spawn_stun`).
* **No spawn-room hiding (`rlze_core`):** At the outbreak, BLU respawn rooms and their walls are removed and resupply cabinets are disabled (`sm_rlze_strip_spawnrooms`).
* **Alpha leave protection (`rlze_core`):** Alpha Zombies can't `kill`, `explode` or go to spectator during the round (`sm_rlze_block_zombie_suicide`: `1` Alphas, `2` all Zombies). If the last Zombie disconnects or spectates, a random Survivor becomes the new Alpha instead of the Survivors winning (`sm_rlze_alpha_replace`). `jointeam` no longer strips Alpha status.
* **Fixes:**
  * Blast-jump damage caps now also hold for jumps that would have been lethal (`rlze_combat`).
  * Map buttons can no longer be pressed through walls (`rlze_mapbridge`).
  * Picked-up items are moved onto the holder before parenting, so they can't be flung to the map origin (`rlze_items`).
  * An admin `!unmute` / `!ungag` now also clears a vote mute/gag, so it doesn't return on reconnect (`rlze_votes`).
* **Server hygiene:** Server settings Redline changes (`tf_weapon_criticals`, `mp_flashlight`, `sv_allow_point_servercommand`, `tf_scout_air_dash_count`, ...) are restored to their previous values on non-ZE maps and when a plugin unloads. Every module now switches off if `rlze_core` is missing. Freeze mines and the Scout speed attribute are cleaned up on unload, and reloading `rlze_core` mid-round rebuilds who is a Zombie from the RED team.
* **Tooling:** The porter downloads maps over HTTPS only and prints each download's SHA-256. CI uses the pinned compiler with no fallback and gives write access only to the tag release job.

## v1.3.3

* **Class info box (`rlze_classes`):** The first time a player spawns as each class (Survivor or Zombie) on a map, a short menu explains what Redline changes about that class, with live values from the server's cvars. "Hide for the rest of the map" turns it off; `!ci` / `!classinfo` shows it again.
* **Player votes (`rlze_votes`, new):** `!voteslay`, `!votemute`, `!votegag` and `!votekick` (name or pick from a menu). A vote passes with 60% Yes of the votes cast and Yes from at least 35% of the players on the server. Mutes and gags go through basecomm and last for the map (also across a reconnect); a kick blocks rejoining for 10 minutes. Admins keep the stock admin `sm_votekick` / `sm_voteslay`.
* **Item controls & HUD (`rlze_items`):** Held items are used with **Mouse3** (`sm_rlze_item_use_key 2`) or `!item`, and dropped with TF2's **Drop Item** key (default `L`) or `!drop`. The left-side HUD shows `READY` or a red `COOLDOWN Ns` using per-item `cooldown` values from the map profile.
* **Safer item handling (`rlze_items`):** A map button in your crosshair takes priority over picking up a nearby item, and items can no longer be grabbed through walls or floors. Locked item buttons report "not ready yet" instead of being forced. The holder tag a map gives on pickup is removed on drop, death, infection, disconnect and round restart.
* **Parented map buttons (`rlze_mapbridge`):** Buttons attached to moving parents (e.g. the Winter Bash elevator lever) are detected at their real world position. New `ze_winter_bash_v3_b3_tf2` profile.
* **Playtest #2 balance (`rlze_core`, `rlze_combat`):** Stronger knockback (`sm_rlze_kb_scale 10`, `sm_rlze_kb_max_speed 950`, full approach brake), reduced Kamikaze knockback. Backstabs on Zombies deal `600` (`sm_rlze_backstab_damage`); the Spy-cicle keeps `350` + freeze. Zombie taunt kills infect Survivors instantly. Zombie Heavies keep their lunchbox, and max-health-drain melees are swapped for stock Fists.
* **Rounds & maps (`rlze_core`, `rlze_mapbridge`):** Survivors win when a map hazard wipes every Zombie at once (finale nukes). Zombies can press map buttons by default. CS:S debris physboxes (bosses) are now hittable by bullets, and "joined team" chat spam is hidden.
* **Ladders & jumps (`rlze_combat`, `rlze_classes`):** Brush-based ladders (`sm_rlze_ladder_brush_name`, e.g. metro) are climbable without making nearby walls climbable. The blast-jump nerf also applies during waiting-for-players, and banned jumper weapons are replaced with their stock weapon.
* **Server QoL:** `!rtv` / `!nominate` enabled; `!commands` show in chat while `/commands` stay silent. Alpha Zombie HP scales with the human count at infection time.

## v1.3.2

* **Map items (`rlze_items`, new):** CS:S ZE items (e.g. the Materia in `ze_ffvii_mako_reactor`) are now translated by the porter instead of deleted. Each item weapon becomes a glowing carrier prop plus a pickup relay, and is listed in the map profile's `items` block. Survivors pick items up with **E**, use them with **middle click** (`sm_rlze_item_use_key`: 0=E, 1=Reload, 2=Mouse3) or `!item`, and drop them with `!drop` / `!dropitem` (items also drop on death, infection and disconnect). The plugin fires the map's own pickup logic and presses the item's attached button, so existing map I/O keeps working. Not supported yet: items spawned from a `point_template`, and gun-only items (no ability button) just carry the pickup logic. Per-map setup time is auto-detected from the map's barrier-release logic (e.g. 30s for Mako Reactor) and written to `sm_rlze_setup_time` in the map profile.

* **Scout tuning (`rlze_combat`):** Only The Atomizer grants a mid-air jump (enforced by setting the replicated `tf_scout_air_dash_count` to `0`, so client prediction matches the server). Human Scouts run at `85%` of stock speed (`sm_rlze_scout_speed_scale`), and the upward self-push from **Force of Nature** shots fired while airborne is scaled to `55%` (`sm_rlze_fon_boost_scale`).
* **Explosive bows (`rlze_combat`):** Human **Huntsman** and **Fortified Compound** arrows explode on impact, damaging Zombies in a radius (`sm_rlze_bow_explosion`, `_damage`, `_radius`).
* **Sniper wall-climb is now Zombie-only (`rlze_combat`):** Zombie Snipers can melee-climb walls; Human Snipers can no longer.
* **`!stuck` (`rlze_combat`):** Frees players trapped in props or glitched into walls by moving them to the nearest free spot, falling back to their last safe position. 8-second cooldown.
* **Breakable highlights (`rlze_mapbridge`):** Breakable brushes and props get a yellow glow orb (boss HP dummies excluded). The personal flashlight is dimmer.
* **Map porter fixes (`tools/`):** The porter now writes `ignore_buttons` / `boss_counters` / `boss_breakables` as the flat comma-separated strings `rlze_mapbridge` actually reads (nested blocks were silently ignored), no longer injects a repeating player-scale timer (scale comes from `sm_rlze_player_scale` in the profile, applied once per spawn), packs `./`-prefixed models and entity materials, and a new `tools/audit_missing.py` lists assets a ported map still lacks.

## v1.3.1

* **v1.3.1 hotfix:** Corrects Spy watch detection by locating `tf_weapon_invis` in slots 0–7, lets Leader voice commands continue through to map-switch handlers during cooldown, keeps Spectators/Unassigned players out of outbreak conversion, and sends system-infected Zombies to RED spawn instead of leaving them inside BLU spawn.


The 15-player playtest overhaul focuses on more consistent infection, stronger Survivor counterplay, and reducing public/server-side spam.

* **Setup Respawns & Outbreak Enforcement (`rlze_core`):** Players who die during setup respawn after `0.15s` on BLU. When Outbreak triggers, only players alive on BLU at that instant remain eligible Survivors; players already dead, joining late, or otherwise not part of that Survivor snapshot are converted to RED and equipped as Zombies.
* **Human HP Reset & Uniform Scale (`rlze_core`):** Clears zombie max-HP tracking before regenerating Humans and restores class base health. `sm_rlze_player_scale` defaults to `0.78` and is applied after spawn/regeneration to all active players.
* **Solid Player Collision & Teammate Push Control (`rlze_core`):** Stops forcing the debris-trigger collision group. Players remain in the normal player collision group; `tf_avoidteammates 1` and `tf_avoidteammates_pushaway 0` prevent teammate shove behavior while preserving enemy collisions.
* **Lethal-Threshold Infection (`rlze_core`):** Zombie melee damage is capped by class (Scout `50`, other classes `65–85`), and only a hit that would be lethal converts a Survivor in place. Normal Zombie melee random crits are stripped; a Demoman actively charging keeps shield-charge crit behavior, capped at `95`. Uber and Bonk conditions block Zombie melee damage and infection.
* **Zombie Loadout Exceptions (`rlze_core`):** Demomen keep their shield wearable, and Zombie Spies keep Stock Invis Watch or Dead Ringer. Cloak and Dagger is not retained.
* **Knockback & Syringe Pin-Stall (`rlze_combat`):** Default knockback increases to `6.5`, horizontal speed cap to `780 HU/s`, and grounded lift to `165 HU/s`. Counter-momentum correction helps arrest Zombies rushing directly toward Survivors. Syringe hits damp horizontal movement to `15%` and refresh a `0.35s` `75%` slow every `0.25s`.
* **Movement & Class Counterplay (`rlze_combat`):** Ladder speed defaults to `310 HU/s`, with `190 HU/s` left/right ladder strafe. Snipers could wall-climb by melee-swinging toward a surface within `75 HU` (Zombie-only since v1.3.2). Human Pyro airblasts have a configurable `3.5s` cooldown, and Human fall damage is reduced to `25%` while Zombies take none.
* **Class Item & Teleporter Rules (`rlze_classes`):** Rocket Jumper, Sticky Jumper and Thermal Thruster are removed on spawn/inventory application. Cloak and Dagger is prevented from cloaking; Human and Zombie Spy cloak meter drains an additional `12%` per second. With `sm_rlze_personal_teleporters 1`, only the living Human Engineer who built a teleporter can use it.
* **Tactical Leader Cooldown (`rlze_classes`):** Beacon and voice-command callouts are limited by an `8s` per-Leader cooldown.
* **Chat/Voice Noise Reduction (`rlze_mapbridge`):** `sm_rlze_block_voice_subtitles 1` blocks TF2 voice subtitle messages while preserving voice audio. `sm_rlze_hide_chat_triggers 1` hides silent `/` command messages (`!commands` stay visible) while allowing the commands to execute.

## v1.2.0

Includes the v1.1.3 flashlight and stage-win features, plus the new data-driven map profiles and CS:S movement support:

* **Native TF2 `E` (`MEDIC!`) Button Activation (`rlze_mapbridge`):** Hooks `voicemenu 0 0` alongside `+use` (`IN_USE`) using a `108`-unit 3D bounding-box aim check so Survivors can press `func_button` / `func_rot_button` switches immediately with default TF2 keybinds.
* **Anti-Grief & Lock-Safe Switch Filtering (`rlze_mapbridge`):** Prevents RED Zombies from triggering Human stage buttons early, respects `m_bLocked` and one-shot (`wait="-1"`) switch states, and announces both named and unnamed map switches in chat.
* **3D Glowing Button Orbs & True Breakable Detection (`rlze_mapbridge`):** Attaches parented World Space Glow `env_sprite` orbs (`glow01.vmt`) to usable switches—making even invisible-hitbox buttons wrapped around static props glow bright **Green** (skipping admin-room stage buttons) and turn **Orange-Red** when pressed. Filters out `spawnflags & 1` (*Only Break on Trigger*) scripted gates so only genuinely shootable vents, barricades, and boss cores glow **Yellow**.
* **Expanded HUD Timer Parser & Anti-Spam (`rlze_mapbridge`):** Parses `"in X seconds"`, `"for another X seconds"`, and `"for X seconds"` map callouts cleanly while deduplicating identical console `say` lines fired on the same tick.
* **Bulletproof Scout Atomizer Jump Cap (`rlze_combat`):** Tracks actual mid-air jump edges and strips excess `IN_JUMP` inputs to guarantee **Single Jump** normally and an **exact Double Jump** (zero triple-jump bypass) when **The Atomizer** is equipped.
* **Data-Driven Map Profiles (`rlze_mapbridge`):** Loads `addons/sourcemod/configs/redline_ze/maps/<mapname>.cfg` as a `MapProfile`, allowing server owners to exclude map-specific buttons, identify boss `math_counter` and breakable entities, select human-only switch behavior, override stage auto-win, and set map-local ConVars. Baseline ConVar values are snapshotted and restored at map end/plugin unload so map settings do not leak between maps. Profiles can be reloaded live with `sm_rlze_reloadprofile` by an admin with `ADMFLAG_CONFIG`.
* **Universal CS:S `func_ladder` Movement (`rlze_combat`):** Enables ladder climbing with `sm_rlze_ladders` (default `1`), forward/back climbing at `220 HU/s`, controlled horizontal drift, and a `210 HU/s` horizontal + `240 HU/s` vertical jump-off with a `0.28s` reattach cooldown. Gravity is restored when leaving a ladder and on spawn, death, or disconnect. Individual map profiles can disable ladders where they are unsuitable.
* **Client-Isolated Personal Flashlight (`rlze_mapbridge`):** Toggle with the default **`F`** (`+inspect_server`), `!fl`, `!flashlight`, or `impulse 100`. The plugin creates a traced `light_dynamic`, updates it along the owner's view, and uses `SDKHook_SetTransmit` so only that client receives the light entity. `sm_rlze_flashlight` controls the feature and `sm_rlze_flashlight_range` sets its beam endpoint range. The on/off preference survives round transitions; the entity is recreated after spawn and cleaned up on death, disconnect, map/round end or plugin unload.
* **Solo & Stuck-Zombie Stage-Win Fallback (`rlze_mapbridge`):** Recognizes stage-clear map banners such as `STAGE 1 BEATEN`. If the round has not ended after **6.5 seconds**, it creates a temporary `game_round_win` configured for BLU (`TeamNum 3`, `force_map_reset 1`, `switch_teams 0`) to advance the stage. The timer is cancelled on round start/end, map end and plugin unload so normal map wins take precedence.
