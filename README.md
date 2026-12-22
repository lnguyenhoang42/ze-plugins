# 🧟 Redline: Zombie Escape (`Redline ZE`)

[![Build & Package](https://github.com/redline-ze/ze-plugins/actions/workflows/build.yml/badge.svg)](https://github.com/redline-ze/ze-plugins/actions)
[![SourceMod 1.12+](https://img.shields.io/badge/SourceMod-1.12%2B%20(64--bit)-orange)](https://www.sourcemod.net/)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Version](https://img.shields.io/badge/Release-v1.3.9-brightgreen)](https://github.com/redline-ze/ze-plugins/releases)

**Redline: Zombie Escape (`Redline ZE`)** is a modular, modern 64-bit SourceMod plugin suite for **Team Fortress 2 Zombie Escape (`ze_*`)** dedicated servers, authored by **QuickStick**.

Built natively for **MetaMod:Source 1.12+** and **SourceMod 1.12+ (`spcomp64`)**, Redline ZE bridges classic Source ZE map logic into TF2 out of the box—with Otakutf-style **hit-to-press map switches** (melee or close-range shots), **walk-over item pickup**, and **`E`** reserved for using items, **3D glowing button orbs**, **live HUD stage countdowns**, **client-isolated personal flashlights**, **CS:S `func_ladder` climbing**, data-driven **per-map profiles**, a **solo/stuck-Zombie stage-win fallback**, **tuned horizontal knockback physics**, and **custom Survivor/Zombie class kits**.

---

## 📦 Modular Plugin Architecture

Redline ZE is split into eight independent plugins communicating through a lightweight optional-native API (`addons/sourcemod/scripting/include/redline_ze.inc`), allowing load-order independence and clean hot-reloading:

| Plugin | File | Core Responsibilities |
|---|---|---|
| **Core Engine** | `rlze_core.smx` | Manages setup respawns and strict Outbreak team assignment, applies uniform player scale, prevents Human HP carryover, infects with one Zombie melee hit (Survivor Demoman / Spy have a defense, Zombie Spies hit softer unless they backstab), preserves Demoknight shields and Spy invis watches, and manages the round clock. |
| **Map Bridge** | `rlze_mapbridge.smx` | Loads per-map profiles, handles **hit-to-press switches**, glows and boss HUD, provides owner-only flashlights and stage auto-win, and suppresses **VoiceSubtitle** text and silent `/command` chat triggers (public `!commands` stay visible) without disabling the commands or voice audio. |
| **Map Items** | `rlze_items.smx` | Pickup / use / drop of ported CS:S map items (carrier prop + pickup relay, middle-click or `!item` to use, `!drop` to drop), glowing orbs and a left-side item HUD. |
| **Player Votes** | `rlze_votes.smx` | Player-started `!voteslay`, `!votemute` (voice), `!votegag` (chat) and `!votekick` with a pass ratio, a minimum Yes count, cooldowns, admin immunity and a temporary rejoin block after a kick. |
| **Player Feedback** (unreleased, on `main` since v1.3.9) | `rlze_feedback.smx` | `!suggest` and `!bug`: player feedback tagged with SteamID, map, round, team, class and (for bugs) position, posted to a Discord channel and saved to a server log. Needs the [REST in Pawn](https://github.com/ErikMinekus/sm-ripext) extension for Discord. |
| **Admin Tools** (unreleased, on `main` since v1.3.9) | `rlze_admin.smx` | ZE admin commands and the `!rlzeadmin` menu: kill all / Zombies / Survivors, restart or end the round, round timer, respawn, infect / make Survivor, bring / goto, announcements. Logged and immunity-aware (see [Admin Commands](#-admin-commands)). |
| **Combat & Physics** | `rlze_combat.smx` | Adds stronger knockback and oncoming-momentum arrest, syringe pin-stalls, faster ladder climbing/strafe, Sniper melee wall-climb, Human Pyro airblast cooldown, fall-damage reduction, Atomizer limits, and infinite ammo. |
| **Class Kits & Leader** | `rlze_classes.smx` | Adds Jumper/Jetpack bans, faster Spy cloak drain and Cloak-and-Dagger blocking, builder-only Human Engineer teleporters, existing Engineer/Spy kits, Zombie ESP, and an **8-second Tactical Leader beacon cooldown**. |

---

## ✨ What's New in `v1.3.9`

Map buttons are now pressed by hitting them and items are picked up by walking into them, so `E` only uses items:

* **Hit to press (`rlze_mapbridge`):** Players press **Green**-glowing map buttons by hitting them with a melee weapon, or by shooting them from melee range (within `108` units, set by `sm_rlze_button_hit_range`, and in line of sight). Pressing `E` while looking at a button shows a reminder instead. A chat tip explains this at the start of every round.
* **Both teams press buttons:** Zombies can press map buttons too, as in CS:S ZE (`sm_rlze_zombie_buttons 1`). A map profile can limit one map to Survivors with `human_only_buttons "1"`. Map-made team filters on buttons keep working, because Zombies (RED) and Survivors (BLU) use the same team numbers as CS:S Terrorists and Counter-Terrorists.
* **Walk-over item pickup (`rlze_items`):** A Survivor picks up a free map item by walking into it (within `64` units of their body and in line of sight, set by `sm_rlze_item_range`). No key press, so there is no `E`-spam race for items. Whoever drops an item has to step away before they can pick it up again.
* **`E` uses items:** `E` (`MEDIC!`) uses the item you hold (`sm_rlze_item_use_key` now defaults to `0`) and nothing else, so it can't misfire on a button or a pickup.
* **Item buttons skipped:** Buttons that ride on a player (item buttons) are never pressed by hitting, so shooting while holding an item doesn't fire it. 14 missing item buttons were added to `ze_paranoid_rezurrection_v12_b2`'s `ignore_buttons`.
* Buttons the map itself makes shootable ("Damage Activates") and touch buttons work exactly as before.

Older release notes: see [CHANGELOG.md](CHANGELOG.md).

---

## 🎮 Player & Tactical Leader Controls

| Input / Command | Role | Action |
|---|---|---|
| **Melee hit** or **a shot from melee range** | All players (Survivors only if `sm_rlze_zombie_buttons 0` or the map profile sets `human_only_buttons 1`) | Press **Green**-glowing map switches & elevator panels within `108` units and in line of sight. `E` does not press buttons. |
| **`F` (`+inspect_server`)**, `!fl`, `!flashlight`, or `impulse 100` | All human players | Toggle a personal dynamic flashlight; its light entity is transmitted only to its owner |
| **Walk into a glowing item orb** | BLU Survivors (Zombies for Zombie items) | Pick up a ported CS:S map item automatically (no key; no pickups through walls) |
| **`E`** or **`!item`** | Item holder | Use the held item's ability; the left-side HUD shows `READY` or a red `COOLDOWN Ns` |
| **TF2 "Drop Item" key (default `L`)** or **`!drop`** | Item holder | Drop the held item at your feet |
| **`!rtv`**, **`!nominate`** | All players | Rock the vote / nominate the next map (`!commands` show in chat; `/commands` stay silent) |
| **`!nomlist`** / `!noms` | All players | List the maps nominated so far and who nominated them (up to 4 maps, one per player) |
| **Shoot Yellow Props** | BLU Survivors | Damage shootable vents, barricades & boss cores (displays live remaining HP) |
| **Equip The Atomizer** | BLU Scout | Unlocks **1 mid-air jump** (exact double-jump; stock Scout is single-jump only) |
| **Hold `W` / `S` near a ladder** | All players | Climb CS:S `func_ladder` volumes at up to `310 HU/s`, strafe with `A` / `D`, and press `Space` to jump off |
| **Zombie Sniper melee swing at a wall** | RED Zombie Sniper | Launch upward when a surface is detected within `75 HU` (one boost per `1.5s`, up to `3` before landing) |
| **`!tp`** / `!thirdperson`, **`!fp`** / `!firstperson` | All players, every map | Switch to third-person view and back (kept after respawning) |
| **Change class right after spawning** | RED Zombies | Switch class on the spot, once: within `20s` of an Alpha spawn, `5s` of a regular spawn or infection |
| **`!ci`** / `!classinfo` | All players | Show what Redline changes about your current class (also shown automatically the first time you play each class on a map) |
| **`!voteslay`**, **`!votemute`**, **`!votegag`**, **`!votekick`** `[name]` | All players | Start a player vote to slay, voice-mute, chat-gag or kick someone (no name opens a player list) |
| **`!suggest <idea>`**, **`!bug <what went wrong>`** (also `!feedback`) | All players | Send an idea or a bug report to the Redline team (see [Feedback & Suggestions](#-feedback--suggestions)) |
| **`!stuck`** or `sm_stuck` | All players | Free yourself from props / walls (nearest free spot, else your last safe position if no door or wall is in between; `8s` cooldown) |
| **Huntsman / Fortified Compound** | BLU Sniper | Arrows explode on impact, damaging nearby Zombies |
| **Human Pyro airblast** | BLU Pyro | One airblast every `sm_rlze_airblast_cooldown` seconds |
| **Build Sentry (Stock Wrench)** | BLU Engineer | Deploys rapid **Mini-Sentry** + passive `+10` metal regeneration |
| **Hold Sapper + `R` / `M1`** | BLU Spy | Plant a **Cyan Freeze Tripmine** to slow/freeze chasing Zombies |
| **`!vl` / `/vl`** | All Players | Vote to elect a **Tactical Leader** for the current round |
| **`MEDIC!` / `Help!`** | Tactical Leader | Drop a glowing **Green "Defend Here"** 3D beacon ring |
| **`Go! Go! Go!`** | Tactical Leader | Drop a glowing **Blue "Advance / Fall Back"** 3D beacon ring |

---

## 🛡️ Admin Commands

`rlze_admin.smx`. RED = **Zombies**, BLU = **Survivors**; team commands take either name. Every command is logged
(`LogAction`), shown to players by `sm_show_activity`, and respects admin immunity. `!rlzeadmin` (or the
**Redline ZE** category in `!admin`) has all of it in a menu, with a Yes/No check before round-wide actions.
Change any flag in `admin_overrides.cfg` by command name.

| Command | Flag | What it does |
|---|---|---|
| `!killall` | `f` slay | Kill every living player |
| `!killzombies` / `!killred` | `f` slay | Kill every living Zombie. Costs no Zombie life and never counts as a map wipe |
| `!killhumans` / `!killsurvivors` / `!killblu` | `f` slay | Kill every living Survivor (after the outbreak they turn into Zombies, as on any death) |
| `!zslay <target>` | `f` slay | Slay like `!slay`, but a Zombie loses no life |
| `!restartround [sec]` / `!rr` | `g` changemap | Restart the round with no winner (default 3 s) |
| `!forcewin <zombies\|survivors>` | `g` changemap | End the round now with that team's win (normal win screen and map reset) |
| `!roundtime <sec\|Nm>` | `g` changemap | Set the time left this round (`!roundtime 5m`) |
| `!addtime <sec\|Nm>` | `g` changemap | Add time, or remove it with a minus (`!addtime 2m`, `!addtime -60`) |
| `!respawn <target>` / `!zspawn` | `f` slay | Respawn dead players: Survivor during setup, Zombie after the outbreak; an out-of-lives Zombie gets one more life |
| `!infect <target> [1]` | `f` slay | Turn Survivors into Zombies (after the outbreak; `1` = Alpha). They go to the Zombie spawn |
| `!human <target>` / `!makehuman` | `f` slay | Turn Zombies back into Survivors in place, with a fresh Survivor loadout |
| `!bring <target>` / `!goto <player>` | `f` slay | Teleport players to you / yourself to a player |
| `!announce <text>` / `!ann` | `j` chat | Announcement in chat and in the middle of everyone's screen |
| `!rlzeadmin` / `!zeadmin` | `b` generic | Open the admin menu (each entry still needs its own command's flag) |

Extra target selectors for every admin command (stock ones too, like `sm_freeze`): `@zombies` (RED) and
`@survivors` (BLU). SourceMod's own `@red`, `@blue`, `@alive`, `@dead`, `@me`, `@aim` also work. (`@humans` is
SourceMod's built-in "real players, not bots", not the Survivors.) Stock tools such as `!slay`, `!freeze`,
`!map`, `!say` / `!csay` and `sm_rlze_reloadprofile` keep working alongside.

---

## ⚙️ Installation

### Option A: Precompiled Release Zip (Recommended)
1. Ensure your 64-bit TF2 dedicated server (`srcds_win64` / `srcds_linux64`) has **[MetaMod:Source 1.12+](https://www.sourcemm.net/downloads.php?branch=master)** and **[SourceMod 1.12+](https://www.sourcemod.net/downloads.php?branch=master)** installed.
2. Download **`redline-ze-plugins.zip`** from the latest [**GitHub Release**](https://github.com/redline-ze/ze-plugins/releases) (or the latest green **Actions** workflow artifact).
3. Extract the archive directly into your server's `tf/` directory so `.smx` files land in `tf/addons/sourcemod/plugins/` and map profiles land in `tf/addons/sourcemod/configs/redline_ze/maps/`.
4. Launch or restart your server on any `ze_*` map (e.g., `ze_metro_world_v1_2_tf2`), and verify all eight modules are active:
   ```text
   sm plugins list
   ```

### Option B: Compile From Source (`spcomp64`)

**Linux / Git Bash:**
```bash
chmod +x build.sh
./build.sh
```

**Windows PowerShell:**
```powershell
cd C:\tf2server\tf\addons\sourcemod\scripting
.\spcomp64.exe rlze_core.sp      -o ..\plugins\rlze_core.smx      -E
.\spcomp64.exe rlze_mapbridge.sp -o ..\plugins\rlze_mapbridge.smx -E
.\spcomp64.exe rlze_combat.sp    -o ..\plugins\rlze_combat.smx    -E
.\spcomp64.exe rlze_classes.sp   -o ..\plugins\rlze_classes.smx   -E
.\spcomp64.exe rlze_items.sp     -o ..\plugins\rlze_items.smx     -E
.\spcomp64.exe rlze_votes.sp     -o ..\plugins\rlze_votes.smx     -E
.\spcomp64.exe rlze_feedback.sp  -o ..\plugins\rlze_feedback.smx  -E
.\spcomp64.exe rlze_admin.sp     -o ..\plugins\rlze_admin.smx     -E
```

---

## 🔧 Configuration (`tf/cfg/sourcemod/`)

Each module auto-generates its own `.cfg` file inside `tf/cfg/sourcemod/` on first boot:

### `redline_ze_core.cfg`
| ConVar | Default | Description |
|---|---:|---|
| `sm_rlze_min_players` | `2` | Players needed at the outbreak for a real round. With fewer, the round is free-roam ("waiting for players": no infection, no win); once enough are on a team it restarts after 5 s. Admins can still test the Zombie side alone with `!infect @me`. |
| `sm_rlze_player_scale` | `0.72` | Player model/collision hull scale, the same on every map. Applied on spawn; anyone a map makes bigger is shrunk back. |
| `sm_rlze_backstab_damage` | `600` | Damage a Survivor backstab deals to a Zombie (`0` = stock instant kill). The Spy-cicle instead deals `350` and freezes. |
| `sm_rlze_taunt_instakill` | `1` | Zombie taunt kills infect Survivors instantly; Survivor taunts on Zombies keep normal damage (Kamikaze excluded). |
| `sm_rlze_world_wipe_win` | `1` | Survivors win if a map hazard (e.g. a finale nuke) wipes every Zombie at once. |
| `sm_rlze_zombie_heavy_food` | `1` | Zombie Heavies keep their lunchbox secondary (Sandvich, Dalokohs, Steak...). |
| `sm_rlze_zombie_voodoo_souls` | `1` | Give each Zombie class its Voodoo-Cursed Soul wearable and zombie skin, with TF2's Halloween holiday forced on ZE/ZM maps while enabled (`0` = normal class model). |
| `sm_rlze_block_zombie_suicide` | `1` | After the outbreak, block `kill` / `explode` / spectator for Zombies (`0` = off, `1` = Alpha Zombies only, `2` = all Zombies). |
| `sm_rlze_lasthuman` | `0` | Buff the last Survivor standing: bonus HP, mini-crits and a short uber (once per round). Off by default: with one-hit infection it rarely matters. |
| `sm_rlze_lasthuman_hp` | `585` | Bonus (overheal) HP for the last Survivor. |
| `sm_rlze_lasthuman_uber` | `2.0` | Seconds of uber for the last Survivor (`0` = none). |
| `sm_rlze_infect_stun` | `3.0` | Seconds a Survivor infected in place can't move or attack after turning (`0` = off). |
| `sm_rlze_alpha_spawn_stun` | `3.0` | Seconds Alpha Zombies are stunned and ubered after spawning (`0` = off). |
| `sm_rlze_strip_spawnrooms` | `1` | At the outbreak, remove BLU respawn rooms / visualizers and disable all resupply cabinets. |
| `sm_rlze_zm_mode` | `-1` | ZM survival rules: Survivors win when the round timer runs out and Zombies respawn without a life limit. `-1` = on for `zm_*` maps only, `0` = off, `1` = on (a map profile can force it). |
| `sm_rlze_zm_roundtime` | `240` | Round length in seconds in ZM mode when the map doesn't set its own (`roundtime_new`). |
| `sm_rlze_zm_zombie_lives` | `0` | Max lives per round for every Zombie in ZM mode (`0` = infinite). |
| `sm_rlze_infect_share_demo` | `0.35` | Survivor Demoman defense: a Zombie melee hit takes this share of their max HP instead of turning them; a hit that would reach 0 HP turns them. |
| `sm_rlze_infect_share_spy` | `0.50` | Survivor Spy defense, the same way. With the Dead Ringer ready they feign instead of turning. |
| `sm_rlze_infect_share_zspy` | `0.50` | A Zombie Spy hit (not a backstab) on any other Survivor takes this share (2 hits). A backstab always turns at once. |
| `sm_rlze_infect_share_zspy_defense` | `0.35` | A Zombie Spy hit (not a backstab) on a Survivor Demoman or Spy. |
| `sm_rlze_zombie_drain_melee` | `1` | Zombie Heavy GRU / Eviction Notice / Bread Bite: `1` = keep the weapon with its max-health drain off, `0` = swap it for stock Fists. |
| `sm_rlze_class_change_setup` | `1` | During the setup countdown a Survivor who changes class respawns at once as the new class (full health, back at spawn). Locked at the outbreak. |
| `sm_rlze_outbreak_sound` | `Announcer.AM_RoundStartRandom` | Game sound played to everyone at the outbreak (empty = none). |
| `sm_rlze_class_change_alpha` | `20` | Seconds after spawning in which an Alpha Zombie can change class on the spot, once (`0` = off). |
| `sm_rlze_class_change_zombie` | `5` | Same for regular Zombies, after spawning or turning. |
| `sm_rlze_alpha_replace` | `1` | If the last Zombie disconnects or goes to spectator, a random living Survivor becomes a new Alpha (needs 2+ Survivors) instead of the Survivors winning. |

### `redline_ze_mapbridge.cfg`
| ConVar | Default | Description |
|---|---|---|
| `sm_rlze_entity_glows` | `1` | Spawn 3D **Green** glow orbs on usable buttons and highlight shootable breakables **Yellow**. |
| `sm_rlze_announce_buttons` | `0` | Announce in chat when a Survivor triggers a map switch (`5s` per-switch anti-spam cooldown). Off by default: buttons that can be pressed again spam chat. |
| `sm_rlze_button_hit_range` | `108.0` | How close (to the button's nearest edge) a melee swing or shot must be to press a map button. |
| `sm_rlze_zombie_buttons` | `1` | `1` lets Zombies press map buttons by hitting them too (CS:S ZE behaviour), `0` = Survivors only. A map profile's `human_only_buttons` overrides this. |
| `sm_rlze_hud_timers` | `1` | Parse map `say` countdowns into up to 3 simultaneous live `⏱` HUD timers. |
| `sm_rlze_allow_point_servercmd` | `1` | Set `sv_allow_point_servercommand` to `always` so ported maps can run their HUD timers and messages. `0` = never (the server's own value stays), `1` = only maps that have a profile in `configs/redline_ze/maps/` (they went through the porter, which strips unsafe commands), `2` = every active `ze_*` / `zm_*` map. |
| `sm_rlze_flashlight` | `1` | Enable the personal `F` / `!fl` / `!flashlight` / `impulse 100` dynamic flashlight. |
| `sm_rlze_flashlight_range` | `950.0` | Maximum beam endpoint distance in Hammer units. |
| `sm_rlze_stage_autowin` | `1` | Enable the 6.5-second BLU stage-win fallback after a recognized stage-clear banner. |
| `sm_rlze_block_voice_subtitles` | `1` | Hide `(Voice) Player: MEDIC!` subtitles while keeping voice audio. |
| `sm_rlze_hide_chat_triggers` | `1` | Hide silent `/command` trigger text while commands still run. Public `!commands` (e.g. `!rtv`, `!nominate`) stay visible. |
| `sm_rlze_hide_team_joins` | `1` | Hide the "*player* joined team RED/BLU" chat spam (infections move players constantly). |
| `sm_rlze_shootable_debris` | `1` | Make CS:S debris-collision physboxes (e.g. bosses) hittable by TF2 bullets. |
| `sm_rlze_glow_edict_reserve` | `256` | Skip the glow orbs once fewer than this many free edicts are left (logged once per round); buttons and breakables keep their colour tint. |
| `sm_rlze_rocket_homing` | `1` | Survivor Soldier rockets curve toward the entities a map profile lists in `homing_targets` (maps without that key are unaffected). |
| `sm_rlze_rocket_homing_turn` | `0.10` | How hard a homing rocket turns each tick. |
| `sm_rlze_rocket_homing_range` | `1500.0` | Rockets only home on a target closer than this. |
| `sm_rlze_rocket_homing_cone` | `40.0` | Rockets only home on a target within this many degrees of their flight path. |

### `redline_ze_combat.cfg`
| ConVar | Default | Description |
|---|---|---|
| `sm_rlze_kb_scale` | `14.0` | Base Zombie horizontal knockback multiplier per damage point (our own push, not affected by player size). |
| `sm_rlze_kb_burst_min` | `30.0` | Knockback (summed over 0.3 s) a grounded Zombie needs before the upward pop and the short slow, so scattered hits still lift and slow it. |
| `sm_rlze_kb_heavy_mult` | `0.50` | Knockback multiplier on Zombie Heavy (`0.50` = `50%` resistance). |
| `sm_rlze_kb_sentry_mult` | `0.35` | Sentry Gun knockback multiplier to prevent pinning Zombies to ceilings. |
| `sm_rlze_kb_max_speed` | `950.0` | Maximum horizontal knockback speed (`HU/s`) applied to Zombies. |
| `sm_rlze_kb_upward_lift` | `200.0` | Slight upward lift applied when knocking back grounded Zombies. |
| `sm_rlze_kb_approach_brake` | `1.0` | Share of a Zombie's run toward the shooter cancelled on each hit (`1.0` = full stop, `0` = none). |
| `sm_rlze_kamikaze_kb_scale` | `0.25` | Knockback multiplier for the Kamikaze (grenade) taunt explosion. |
| `sm_rlze_size_push_fix` | `1` | TF2 pushes a smaller player harder (push = damage x standard hull volume / own hull volume), so at `0.72` scale every push was ~2.7x stock. `1` = put self blasts (both teams, Caber included) and hits from other players back to stock-size pushes, including TF2's bigger push for a crouched player's own blast. |
| `sm_rlze_blastjump_scale` | `1.0` | Extra multiplier on Survivor rocket/sticky jump speed on top of the size fix (`1.0` = stock; lower it, e.g. `0.75` for about 56% of stock jump height, if jumps skip stages). |
| `sm_rlze_bow_self_damage` | `15.0` | Damage a Survivor Sniper takes from their own exploding arrow (halved at the blast edge). |
| `sm_rlze_whip_self_only` | `1` | Disciplinary Action: only the player swinging it gets the speed boost, and hitting an enemy boosts them too. |
| `sm_rlze_whip_enemy_boost_time` | `3.6` | Seconds of whip speed boost for hitting an enemy (`0` = none). |
| `sm_rlze_blastjump_selfdmg_floor` | `60` | Max HP a Survivor loses from a rocket/sticky jump off the floor (`0` = stock). |
| `sm_rlze_blastjump_selfdmg_wall` | `30` | Max HP a Survivor loses from a rocket/sticky jump off a wall or ceiling (`0` = stock). |
| `sm_rlze_infinite_ammo` | `1` | Automatically refill Survivor primary & secondary reserve ammo every second. |
| `sm_rlze_scout_atomizer_jump` | `1` | Restrict Scout mid-air jump to an exact double-jump only with **The Atomizer**. |
| `sm_rlze_ladders` | `1` | Enable CS:S `func_ladder` climbing and ladder jump-off movement. |
| `sm_rlze_ladder_speed` | `310.0` | Vertical climbing speed in Hammer units per second. |
| `sm_rlze_ladder_strafe` | `190.0` | Horizontal left/right speed while attached to ladders. |
| `sm_rlze_ladder_brush_name` | `ladder` | Targetname of `func_brush` ladder volumes on ported maps that have no real `func_ladder` (e.g. metro). |
| `sm_rlze_sniper_climb` | `1` | Enable **Zombie** Sniper melee wall-climb (Humans cannot climb). |
| `sm_rlze_sniper_climb_cooldown` | `1.5` | Seconds between two wall-climb boosts. |
| `sm_rlze_sniper_climb_max` | `3` | Wall-climb boosts before the Sniper must touch the ground again (`0` = no limit). |
| `sm_rlze_sniper_climb_speed` | `480.0` | Upward speed of one wall-climb boost. |
| `sm_rlze_soldier_air_control` | `1.0` | Survivor Soldier air control while rocket jumping (`1.0` = stock). |
| `sm_rlze_demo_air_control` | `1.0` | Survivor Demoman air control while sticky jumping (`1.0` = stock). |
| `sm_rlze_demo_trimp_air_stop` | `0` | Stop Survivor Demoman horizontal speed midair after a shield trimp (`1` = on; off until playtested). |
| `sm_rlze_tide_turner_turn_rate` | `0` | Tide Turner maximum yaw turn rate while charging, in degrees per second (`0` = off; try `120`). |
| `sm_rlze_scout_speed_scale` | `0.85` | Speed multiplier for Human Scouts (`1.0` = stock). |
| `sm_rlze_fon_boost_scale` | `1.0` | Scales the upward self-push from Force-of-Nature shots while airborne (`1.0` = stock). |
| `sm_rlze_bow_explosion` | `1` | Human Huntsman / Fortified Compound arrows explode on impact. |
| `sm_rlze_bow_explosion_damage` | `90.0` | Explosion damage dealt to Zombies in radius. |
| `sm_rlze_bow_explosion_radius` | `170.0` | Explosion radius in Hammer units. |
| `sm_rlze_airblast_cooldown` | `3.5` | Minimum seconds between Human Pyro airblasts. |
| `sm_rlze_falldamage_scale` | `0.25` | Human fall-damage multiplier; Zombies take no fall damage. |

### `redline_ze_items.cfg`
| ConVar | Default | Description |
|---|---:|---|
| `sm_rlze_items` | `1` | Enable pickup / hold / use of ported CS:S map items. |
| `sm_rlze_item_use_key` | `0` | Key that uses a held item: `0` = E (map buttons are pressed by hitting them, so E is free), `1` = Reload (R, may waste items when reloading), `2` = Mouse3 (middle click). E always picks up. |
| `sm_rlze_item_range` | `64.0` | How close a Survivor must walk to a free map item (measured from their body) to pick it up automatically. |
| `sm_rlze_item_use_cooldown` | `0.8` | Minimum seconds between activations by one holder (maps add their own cooldowns). |

### `redline_ze_classes.cfg`
| ConVar | Default | Description |
|---|---:|---|
| `sm_rlze_cloak_time_scale` | `0.75` | How long Spy cloak lasts compared to stock, for both teams and every watch. |
| `sm_rlze_personal_teleporters` | `1` | Restrict teleporter use to its living Human Engineer builder. |
| `sm_rlze_building_passthrough` | `1` | Survivors walk through Engineer buildings they didn't build (the builder and Zombies still collide). |
| `sm_rlze_nobuild_teleport_radius` | `192.0` | No buildings this close to a map teleport destination; one placed there is removed and refunded (`0` = off). |
| `sm_rlze_leader_cooldown` | `8.0` | Seconds between Tactical Leader voice/beacon callouts. |
| `sm_rlze_class_info` | `1` | Show the class info box the first time a player spawns as each class (per team, per map). |

### `redline_ze_votes.cfg`
| ConVar | Default | Description |
|---|---:|---|
| `sm_rlze_votes` | `1` | Allow player-started `!voteslay` / `!votemute` / `!votegag` / `!votekick`. |
| `sm_rlze_vote_ratio` | `0.60` | Share of the Yes + No votes that must be Yes ("No vote (abstain)" is not counted). |
| `sm_rlze_vote_min_yes` | `0.35` | Yes votes needed as a share of all human players on the server. |
| `sm_rlze_vote_min_players` | `4` | Minimum human players before player votes can start. |
| `sm_rlze_vote_cooldown` | `1800` | Seconds between votes started by the same player (30 minutes). |
| `sm_rlze_vote_duration` | `20` | How long a vote stays open. |
| `sm_rlze_vote_target_cooldown` | `1800` | Seconds after a vote against a player before anyone can start another vote of the same type against that player (30 minutes). |
| `sm_rlze_vote_global_cooldown` | `60` | Seconds after a player vote ends before the next one can start. |
| `sm_rlze_mapvote_start_minutes` | `5` | Minutes before the time limit that mapchooser's end-of-map vote starts (sets `sm_mapvote_start`; `0` = leave it alone). |
| `sm_rlze_votekick_ban_minutes` | `10` | Minutes a vote-kicked player cannot rejoin (`0` = no block). |

### `redline_ze_feedback.cfg`
| ConVar | Default | Description |
|---|---:|---|
| `sm_rlze_feedback` | `1` | Allow players to send `!suggest` / `!bug` feedback. |
| `sm_rlze_feedback_cooldown` | `60` | Seconds a player must wait between feedback messages (admins with `sm_rlze_feedback_nolimit`, default flag `b`, skip the limits). |
| `sm_rlze_feedback_max_per_map` | `5` | Most feedback messages one player can send per map (`0` = no limit). |
| `sm_rlze_feedback_min_length` | `10` | Shortest message accepted, in characters. |
| `sm_rlze_feedback_max_length` | `400` | Longest message kept, in bytes (longer text is cut). |
| `sm_rlze_feedback_advert` | `3` | Chat tip about `!bug` / `!suggest` on the first round and every Nth round (`0` = never). |

### 🗺️ Data-Driven Map Profiles

Map-specific behavior is configured under:

`tf/addons/sourcemod/configs/redline_ze/maps/<mapname>.cfg`

The filename must match the map's canonical name (without `.bsp`). Each file uses a KeyValues `MapProfile` root:

```text
"MapProfile"
{
    "ignore_buttons"      "s1_button,s2_button"
    "boss_counters"       "st2_boss_hp"
    "boss_breakables"     "st2_boss"
    "human_only_buttons"  "1"
    "stage_autowin"       "1"
    "extra_button_classes" "momentary_rot_button"
    "hurt_scale"          "3.0"
    "homing_targets"      "st2_boss"

    "convars"
    {
        "sm_rlze_setup_time" "12.0"
        "sm_rlze_ladders"    "0"
    }
}
```

`ignore_buttons` is a comma-separated list of targetnames excluded from Redline's glow and manual switch activation. `boss_counters` identifies named `math_counter` entities whose `OutValue` output supplies boss HP; `boss_breakables` identifies shootable breakables that should display that boss counter. `human_only_buttons` overrides `sm_rlze_zombie_buttons` for one map: `1` = Survivors only, `0` = Zombies can press buttons too; omit it to use the ConVar (both teams by default). `stage_autowin` can force the fallback on (`1`) or off (`0`); omit it to use the global `sm_rlze_stage_autowin` ConVar. `extra_button_classes` is a comma-separated list of more classnames (for example `momentary_rot_button`) that glow and are pressed by hitting them, like `func_button` and `func_rot_button`; omit it for just those two. `hurt_scale` multiplies the damage every `trigger_hurt` deals to players on this map (CS:S lasers and spikes are tuned for 100 HP players, not 300 HP Heavies or 9000 HP Zombies); omit it or use `1.0` for the map's own damage. `homing_targets` is a comma-separated list of targetnames (bosses, moving enemies) that Survivor Soldier rockets curve toward on this map; omit it for no homing. Values inside `convars` are applied only for the current map and restored to their pre-profile values at map end. The infection setup ConVar is named `sm_rlze_setup_time` in the core plugin.

After editing the active map's profile, a config admin can run `sm_rlze_reloadprofile` to reload it without changing maps. The repository ships profiles for 27 ported maps (24 `ze_*`, 3 `zm_*`) in `addons/sourcemod/configs/redline_ze/maps/`.

> 💡 **Map Timing Tip (`redline_ze_core.cfg`):** On maps with staged spawn-cage teleporters like `ze_metro_world_v1_2_tf2` (BLU teleports at `10s`, RED cage releases at `22s`), keep `sm_rlze_setup_time` between **`9.0` and `14.0`** so Alpha Zombies are selected and moved into the RED cage right before release.

---

## 💬 Feedback & Suggestions

All feedback ends up in one place, the Discord `#feedback` channel, and the ideas worth doing become GitHub issues:

1. **In game:** type `!suggest <your idea>` or `!bug <what went wrong>` in chat (`/suggest`, `/bug` work silently). `rlze_feedback` adds your name, SteamID, the map, round number and time into the round, your team and class, and for bugs your exact position (as a `setpos` line the team can paste into the console to stand where you were). A per-player cooldown and per-map cap stop spam.
2. **Discord:** each message arrives in the feedback channel as a card. React with 👍 / 👎 so the team can see what players want. Every message is also saved on the server in `addons/sourcemod/logs/rlze_feedback.log`, so nothing is lost if Discord is down.
3. **GitHub:** the team turns the worthwhile ones into [issues](https://github.com/redline-ze/ze-plugins/issues/new/choose) using the **Bug report** or **Feature request** form. You can also open one directly.

### Server setup (once)

1. Install the **REST in Pawn** extension (64-bit build included): copy `extensions/x64/rip.ext.so` (Linux) or `rip.ext.dll` (Windows), and `configs/ripext/` from the [latest release](https://github.com/ErikMinekus/sm-ripext/releases) into `tf/addons/sourcemod/`. Without it the plugin still works, but feedback only goes to the local log.
2. In Discord: **Edit Channel → Integrations → Webhooks → New Webhook → Copy Webhook URL**.
3. On the server, copy `addons/sourcemod/configs/redline_ze/feedback.example.cfg` to `feedback.cfg` in the same folder and paste the URL into `"webhook"`. Optionally put a second webhook in `"webhook_bug"` to send bug reports to their own channel.
4. In the server console run `sm_rlze_feedback_test`. A test card should appear in the channel.

> 🔒 The webhook URL is a password for posting in that channel. `feedback.cfg` is in `.gitignore`, so it never reaches this public repository, and the plugin never prints or logs the URL. If it leaks, delete the webhook in Discord and make a new one. Player text can't ping anyone (`allowed_mentions` is empty) and Discord formatting in it is escaped.

---

## 📁 Repository Layout

```text
redline-ze/
├── .github/
│   ├── ISSUE_TEMPLATE/                        # Bug report & feature request forms
│   └── workflows/build.yml                    # Warning-free SourceMod 1.12 build + plugin/profile ZIP packager
├── addons/sourcemod/configs/redline_ze/maps/       # Per-map KeyValues profiles, bundled with release ZIPs
│   ├── ze_metro_world_v1_2_tf2.cfg
│   └── ze_no_title_tf2_v1.cfg
├── addons/sourcemod/scripting/
│   ├── include/
│   │   ├── redline_ze.inc                     # Shared constants, forwards & optional natives
│   │   └── ripext.inc, ripext/                # REST in Pawn 1.3.2 includes (GPLv3, vendored so CI can compile rlze_feedback)
│   ├── rlze_core.sp                           # Infection, Alpha selection, life caps & round clock
│   ├── rlze_mapbridge.sp                      # Map profiles, switches, boss HUD, flashlight & stage-win fallback
│   ├── rlze_combat.sp                         # Knockback, Atomizer cap, CS:S ladders & infinite ammo
│   ├── rlze_classes.sp                        # Engi/Spy ZE kits, Zombie ESP & !vl Tactical Leader
│   ├── rlze_items.sp                          # Ported CS:S map items: pickup (walk into it), use (E / !item), drop (L / !drop)
│   ├── rlze_votes.sp                          # Player votes: !voteslay, !votemute, !votegag, !votekick
│   ├── rlze_admin.sp                          # Admin tools: kill teams, restart/end round, timer, respawn, infect, teleports, !rlzeadmin
│   └── rlze_feedback.sp                       # !suggest / !bug → Discord webhook + server log
├── tools/
│   ├── css2tf2_porter.py                      # CS:S → TF2 BSP porter (entities, assets, map profile)
│   ├── port_map.sh                            # Download + port + FastDL wrapper (--mapcycle to add to rotation)
│   ├── audit_missing.py                       # Lists assets a ported map still lacks
│   └── test_servercmd_sanitizer.py            # Regression tests for the server-command sanitizer
├── build.sh                                   # Local Linux/WSL compilation helper
├── CHANGELOG.md                               # Release notes for every version
├── AGENTS.md                                  # Contributor / agent guide (build, versioning, deploy)
├── LICENSE                                    # GNU General Public License v3.0
└── README.md
```

---

## 🗺️ Map Credits

Every map the Redline ZE server runs was made by other people, mostly for Counter-Strike: Source (a few started on CS:GO). `tools/css2tf2_porter.py` converts them to TF2 and adds `_tf2` to the name. The BSP files are not in this repository, only their profiles in `configs/redline_ze/maps/`.

The names below come from each map's own in-game messages, or from its GameBanana or Steam Workshop page.

**In the server's map vote**

| Map | Original author |
|---|---|
| `ze_atix_panic_ultimate_v6b` | Based on ATIX's zm_atix_panic, ZE edit by an unknown author |
| `ze_crashbandicoot_v2` | Unknown (one Steam Workshop note names Dave Brown, not confirmed) |
| `ze_dust_escape_final` | Jordan06480fr, with Pyro |
| `ze_elevator_escape` | JB_Gamble |
| `ze_facility_s3_2` | TacticalWolf |
| `ze_ffvii_mako_reactor_v5_3` | Hannibal[SPA] (Rafuron) |
| `ze_industrial_dejavu_v3_3_1` | enviolinador |
| `ze_infected_tramway_v3_3` | Eugenio "Motanum" Roman |
| `ze_italy_town_v3` | Unknown |
| `ze_lila_panic_escape_v3_1` | SlayerDragon |
| `ze_mario_tower_v4` | Unknown |
| `ze_metro_world_v1_2` | V0idventure |
| `ze_minecraft_adventure_v1_2c` | Cuniczek |
| `ze_mirrors_edge_reborn_v4_3` | Dark Arrow, finished by Hallucinogenic Troll |
| `ze_no_title` | KizanFlandre |
| `ze_nuke_v2` | Valve's de_nuke, made into ZE by Obscuri, edited by FreeflySDA |
| `ze_office_nightmare_v8` | CS_BENKKU |
| `ze_paranoid_rezurrection_v12_b2` | Hannibal[SPA] |
| `ze_portal_story_v3_2` | SubDelt@ |
| `ze_rooftop_reborn_v3_2` | Gargantua, edited by Hallucinogenic Troll |
| `ze_surf_facility_v2_3` | Eugenio "Motanum" Roman |
| `ze_winter_bash_v3_b3` | Unknown |

**Installed but not in the vote yet** (admin map menu only)

| Map | Original author |
|---|---|
| `ze_atix_helicopter_se` | Based on ATIX's zm_atix_helicopter, SE edit by an unknown author |
| `ze_best_korea_css2` | Luffaren |
| `zm_atix_helicopter` | ATIX |
| `zm_atix_panic_b4` | ATIX (this version uploaded by Mr.KalcifeR) |
| `zm_krusty_krab_a3` | FireWavezZ |

Know who made one of the unknown maps, or found a mistake? [Open an issue](https://github.com/redline-ze/ze-plugins/issues) or tell us in `#map-requests` on [Discord](https://discord.gg/dJ27rHgCpy). If you made one of these maps and want it off the server, contact us and we'll take it down.

---

## 📜 License

Licensed under the **GNU General Public License v3.0 (`GPL-3.0`)** — see [`LICENSE`](LICENSE) for full details.
