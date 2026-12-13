# Redline ZE: manual release test

Run this before tagging a release, on the VPS, after the deploy checklist in `AGENTS.md`
(stale `cfg/sourcemod/redline_ze_*.cfg` deleted, all 8 plugins compiled with `spcomp64 -E`).

You need: you + at least 1 friend or bot (`tf_bot_add 3` works for most steps), rcon or the server
console, and a SourceMod admin with the `z` flag. Tick each box. Note anything odd with the map name
and the time so it can be found in `addons/sourcemod/logs/`.

Release: `v_____`  Tester: `_____`  Date: `_____`

## 0. Load check (2 min)

- [ ] `sm plugins list` shows all 8 Redline plugins **Running** with the same version.
- [ ] The version in that list matches the README badge and `RLZE_VERSION`.
- [ ] `addons/sourcemod/logs/errors_*.log` has no new lines since the restart.
- [ ] `cfg/sourcemod/redline_ze_*.cfg` were regenerated (new file times).

## 1. Infection and round flow (`ze_nuke_v2_tf2` or another short map)

- [ ] On join, the player lands on BLU (Survivors). Picking RED during setup is refused.
- [ ] The "Outbreak in N seconds" countdown shows and matches the map's `sm_rlze_setup_time`.
- [ ] At 0, about 15% of players become Alpha Zombies (RED, melee only, high HP), and chat announces it.
- [ ] A Zombie melee hit on a Survivor infects them (team switch, screen fade, loadout stripped).
- [ ] The last living Survivor gets the "last Survivor" message, sound and buff.
- [ ] Zombies that die respawn until `sm_rlze_zombie_lives` is used up, then go to spectator.
- [ ] A Zombie who types `retry` and rejoins does **not** get fresh lives.
- [ ] All Survivors infected: Zombies win. Round timer runs out: Zombies win.
- [ ] Next round: everyone is back on BLU, no leftover buffs, scale or Zombie HP.
- [ ] A single Zombie falling into a kill pit does **not** end the round as a Survivor win.
- [ ] Mid-round join: a new player is made a Zombie after the outbreak.
- [ ] (may fail: fix D2 is on hold) Spy alive at round start gets the "Spy Kit" chat line and can plant a Freeze Mine (R / Attack with the Sapper).

## 1b. ZM survival mode (any ported `zm_*` map, if one is installed)

- [ ] Redline turns on (the outbreak countdown shows) even though the map name starts with `zm_`.
- [ ] The outbreak chat line says "Hold your ground until the timer runs out!".
- [ ] The round timer starts at the map's own time, or 4:00 (`sm_rlze_zm_roundtime`) if the map has none.
- [ ] A Zombie keeps respawning after more than 3 deaths (no "Out of Zombie lives").
- [ ] Round timer runs out with a Survivor alive: **Survivors** win ("held out" message).
- [ ] All Survivors infected before time-out: Zombies win.
- [ ] Next map is a `ze_*` map: timer running out gives the Zombies the win again and lives are limited.

## 2. Map buttons and items (`ze_ffvii_mako_reactor_v5_3_tf2`)

- [ ] Green glow on normal map buttons, none on item buttons or `admin` buttons.
- [ ] Hitting a green button with melee (or a shot from close) presses it; E does not.
- [ ] Zombies can also press buttons, unless the profile sets `human_only_buttons 1`.
- [ ] Walking over an item picks it up; the item HUD appears on the left.
- [ ] E uses the held item; it goes on cooldown; `!drop` and the L key drop it.
- [ ] A Survivor holding an item who gets infected or dies drops it where they stood.
- [ ] A dropped item cannot be picked up again for about 3 seconds.
- [ ] Hitting an item lying on the ground does **not** fire its ability (v1.3.9 behaviour).

## 3. Map switches (do these in one session, in this order)

- [ ] `sm_map ze_surf_facility_v2_3_tf2` (changes `sv_gravity` / `sv_airaccelerate`): movement feels like the map expects.
- [ ] `sm_map ze_nuke_v2_tf2`: gravity and air acceleration are back to normal (`sv_gravity` prints 800).
- [ ] `sm_map cp_badlands` (non-ZE): Redline is idle; normal teams and weapons;
      `tf_scout_air_dash_count`, `sv_allow_point_servercommand`, `mp_autoteambalance` are back to the server's own values.
- [ ] `sm_map ze_...` again: Redline turns back on without a plugin reload.
- [ ] `sm_rlze_reloadprofile` on a ZE map prints "Reloaded MapProfile" and buttons still glow.

## 4. Boss HUD (`ze_ffvii_mako_reactor_v5_3_tf2` Bahamut, or `ze_no_title_tf2_v1` stage 2)

- [ ] Shooting the boss shows "Boss HP: N" as a hint, and N goes down.
- [ ] The number resets at the next round (no stale boss HP on stage 1).
- [ ] Map "say" countdowns ("door opens in 20 seconds") show as HUD timers that count down.

## 5. Flashlights

- [ ] First spawn shows the "Press F / !fl" tip once per map.
- [ ] F and `!fl` toggle the light, and it lights up walls ahead of the player.
- [ ] Light is removed on death, infection, disconnect and round end; no floating lights left behind.

## 6. Stage auto-win (a map with "STAGE BEATEN"-type messages, e.g. `ze_mario_tower_v4_tf2`)

- [ ] Finishing a stage: if the map doesn't end the round itself, Survivors win about 6.5 s after the message.
- [ ] A "stage cleared" message in the first 30 s of a round does **not** end the round (log says "Ignored stage-clear message").
- [ ] Typing `say stage 1 cleared` in the server console during the round: note what happens (known risk M2).

## 7. Votes (needs 3+ real players for the vote to pass)

- [ ] `!voteslay`, `!votemute`, `!votegag`, `!votekick` open a target menu and start a vote.
- [ ] Immune players (admins) get the "immune to player votes" message; votes can't be started faster than the vote delay.
- [ ] A passed `!votemute` / `!votegag` mutes or gags the player; a passed `!votekick` kicks them and they can't rejoin right away.

## 8. Feedback (`!suggest` / `!bug`, needs `rip.ext` and `configs/redline_ze/feedback.cfg` on the server)

- [ ] `sm_rlze_feedback_test` in the server console: "Test message delivered", and a test card appears in Discord.
- [ ] `!bug` with no text shows how to use it. `!bug hi` asks for more text.
- [ ] `!bug the door on stage 1 is stuck @everyone **bold**`: one red card arrives with name, Steam link, map, round,
      team/class and a `setpos` line; nobody is pinged and the text shows literally (no bold).
- [ ] `!suggest ...` right after: "please wait N seconds" (as a non-admin). A 6th message in one map is refused.
- [ ] Every message is also in `addons/sourcemod/logs/rlze_feedback.log`. The webhook URL is in no log.
- [ ] With `feedback.cfg` renamed and `sm_rlze_feedback_test` run: it says no webhook is set, and `!bug` still
      saves to the log. Rename it back.

## 8a. Waiting for players (alone on the server)

- [ ] Alone: at the outbreak chat says "Waiting for players"; the round does **not** end; dying brings you back as a Survivor.
- [ ] `!infect @me` turns you into a Zombie; the round still doesn't end.
- [ ] A 2nd player (or `tf_bot_add 1`) joins a team: "Enough players are here!", the round restarts in 5 s and the outbreak picks an Alpha.

## 8b. Admin tools (`rlze_admin`, as an admin; bots are fine)

- [ ] `!rlzeadmin` opens the menu; `!admin` has a **Redline ZE** category that opens it too, and Back returns to `!admin`.
- [ ] `!killzombies` after the outbreak: every Zombie dies, respawns, and **no** life is used (chat says so);
      the round does **not** end as a "nuke wipe". `!killhumans`: Survivors die and come back as Zombies.
- [ ] `!killall` with Survivors alive: everyone dies and the Zombies win (no Survivor left).
- [ ] `!restartround`: "Round restarting in 3 seconds", then a fresh setup countdown and new Alphas.
      Check the log line says `mp_restartround` (not the `mp_restartgame` fallback) and team scores are kept.
- [ ] `!forcewin survivors` and `!forcewin zombies`: the right win screen, the map resets for the next round.
- [ ] `!addtime 2m`, `!addtime -60`, `!roundtime 30`: the HUD round timer changes; the next round has the map's normal time.
- [ ] `!infect <bot>` before the outbreak is refused; after it the bot turns and goes to the Zombie spawn. `!infect <bot> 1` makes an Alpha.
- [ ] `!human <zombie bot>`: it turns BLU where it stood with Survivor weapons. Doing it to the last Zombie ends the round (Survivor win).
- [ ] An out-of-lives Zombie in spectator: `!respawn` brings it back as a Zombie. A player who chose spectator is left alone.
- [ ] `!bring @survivors`, `!goto <name>` teleport; `!announce hello` shows in chat and mid-screen.
- [ ] An admin with higher immunity can't be targeted by a lower admin (`!zslay`, `!bring`, team kills skip them).
- [ ] Each action is in `addons/sourcemod/logs/L*.log` with the admin's name.

## 9. Core absent or loaded late (do last; restore afterwards)

- [ ] `sm plugins unload rlze_core`: other plugins stay **Running** (not "Error") in `sm plugins list`,
      button glows and flashlights disappear, and the cvars from section 3 go back to the server's values.
- [ ] With core unloaded, play 1 minute: no Redline rules apply, no new errors in `errors_*.log`.
      `!classinfo`, `!item`, `!fl`, `!stuck` don't throw errors.
- [ ] `sm plugins load rlze_core` mid-round: Redline resumes (RED players count as Zombies), buttons glow again.
- [ ] `sm plugins reload rlze_core` during setup: the outbreak countdown restarts once (not twice as fast).
- [ ] Server restart with `rlze_core.smx` moved out of `plugins/`: the other 7 load and stay idle; votes still work.
      `!killall`, `!restartround`, `!bring` and `!announce` still work; `!infect` / `!forcewin` say core is not loaded.
      Put `rlze_core.smx` back and restart.

## Sign-off

- [ ] No new lines in `errors_*.log` during the whole test.
- [ ] Results noted in the release PR.
