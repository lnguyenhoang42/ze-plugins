#if defined _redline_ze_included
    #endinput
#endif
#define _redline_ze_included

#define RLZE_VERSION        "1.3.9"
#define RLZE_AUTHOR         "QuickStick"
#define RLZE_CHAT_TAG       "\x07FF3B3B[Redline]\x07EBEBEB"

#define VEC3_LEN            3
#define AXIS_X              0
#define AXIS_Y              1
#define AXIS_Z              2

#define BUF_TINY            16
#define BUF_SMALL           32
#define BUF_MED             64
#define BUF_LARGE           128
#define BUF_TEXT            256

#define MAX_HUD_TIMERS      3
#define MAX_EDICT_LIMIT     2048
#define EF_NODRAW_FLAG      32
#define COLLISION_NO_PLAYER 2
#define COLLISION_GROUP_PLAYER 5

#define AMMO_SLOT_PRIMARY   1
#define AMMO_SLOT_SECONDARY 2
#define ITEM_FORCE_A_NATURE 45
#define ITEM_ATOMIZER       450
#define RGBA_LEN            4
#define ITEM_SPYCICLE       649

/**
 * Returns true if Redline ZE is enabled on the current map.
 */
native bool RLZE_IsEnabled();

/**
 * Returns true if the client is currently an active RED Zombie.
 */
native bool RLZE_IsPlayerZombie(int client);

/**
 * Returns true if the client spawned in the initial Alpha Zombie wave.
 */
native bool RLZE_IsAlphaZombie(int client);

/**
 * Returns true if a Redline ZE round is currently active.
 */
native bool RLZE_IsRoundActive();

/**
 * Sets the active round timer in seconds (used by map roundtime_new commands).
 */
native void RLZE_SetRoundTime(int seconds);

/**
 * Infects a client, converting them to RED and stripping ranged weapons.
 */
native void RLZE_InfectClient(int client, int attacker = 0, bool alpha = false);

/**
 * The Survivors beat the current stage: for the rest of the round nobody respawns (dead Zombies and
 * Survivors wait for the next round), and the round is made to end shortly.
 */
native void RLZE_BlockRespawnsStageCleared();

/**
 * Returns true once the outbreak (first infection) of the current round has happened.
 */
native bool RLZE_HasOutbreakStarted();

/**
 * Ends the running round with a win for `team` (2 = RED Zombies, 3 = BLU Survivors, as TFTeam), through
 * the same path and round-end watchdog as a normal win. Returns false when no round is running.
 */
native bool RLZE_ForceRoundWin(int team, const char[] reason);

/**
 * Admin slay: kills a living player without using up a Zombie life and without the death counting as
 * a map kill (the finale-nuke wipe rule). Returns true if the player died.
 */
native bool RLZE_AdminSlay(int client);

/**
 * Respawns a dead player by the round's rules: a Survivor during setup, a Zombie after the outbreak (an
 * out-of-lives Zombie gets one more life). Players who chose spectator are left alone. Returns success.
 */
native bool RLZE_RespawnPlayer(int client);

/**
 * Turns a Zombie (alive, dead or out of lives) back into a Survivor with a fresh Survivor loadout. A
 * living player keeps their position. Returns success.
 */
native bool RLZE_MakeHuman(int client);

/**
 * Seconds left on the round timer, or -1 when there is no running Redline round timer.
 */
native int RLZE_GetRoundTimeLeft();

/**
 * Sets the seconds left on the round timer for this round only (minimum 10). Returns success.
 */
native bool RLZE_SetRoundTimeLeft(int seconds);

/**
 * Fired right after the initial Alpha Zombie wave is selected.
 */
forward void RLZE_OnFirstInfection();

/**
 * Fired whenever a player is infected (initial wave or melee hit).
 */
forward void RLZE_OnPlayerInfected(int victim, int attacker, bool alpha);

/**
 * Sets a server ConVar, remembering its value from before Redline first touched it so
 * RLZE_RestoreConVars() can put it back (non-ZE map, plugin unload). Missing ConVars are ignored.
 */
stock void RLZE_OverrideConVar(StringMap originals, const char[] name, const char[] value)
{
    ConVar cv = FindConVar(name);
    if (cv == null)
    {
        return;
    }

    char current[BUF_MED];
    cv.GetString(current, sizeof(current));
    originals.SetString(name, current, false); // keep the first (pre-Redline) value
    cv.SetString(value);
}

/**
 * Restores one ConVar recorded by RLZE_OverrideConVar() (if it was) and forgets it.
 */
stock void RLZE_RestoreConVar(StringMap originals, const char[] name)
{
    char value[BUF_MED];
    if (!originals.GetString(name, value, sizeof(value)))
    {
        return;
    }

    ConVar cv = FindConVar(name);
    if (cv != null)
    {
        cv.SetString(value);
    }
    originals.Remove(name);
}

/**
 * Restores every ConVar recorded by RLZE_OverrideConVar() and forgets them.
 */
stock void RLZE_RestoreConVars(StringMap originals)
{
    StringMapSnapshot snap = originals.Snapshot();
    char name[BUF_MED];
    char value[BUF_MED];
    for (int i = 0; i < snap.Length; i++)
    {
        snap.GetKey(i, name, sizeof(name));
        ConVar cv = FindConVar(name);
        if (cv != null && originals.GetString(name, value, sizeof(value)))
        {
            cv.SetString(value);
        }
    }
    delete snap;
    originals.Clear();
}

public SharedPlugin __pl_redline_ze =
{
    name = "redline_ze",
    file = "rlze_core.smx",
#if defined REQUIRE_PLUGIN
    required = 1,
#else
    required = 0,
#endif
};

#if !defined REQUIRE_PLUGIN
public void __pl_redline_ze_SetNTVOptional()
{
    MarkNativeAsOptional("RLZE_IsEnabled");
    MarkNativeAsOptional("RLZE_IsPlayerZombie");
    MarkNativeAsOptional("RLZE_IsAlphaZombie");
    MarkNativeAsOptional("RLZE_IsRoundActive");
    MarkNativeAsOptional("RLZE_SetRoundTime");
    MarkNativeAsOptional("RLZE_InfectClient");
    MarkNativeAsOptional("RLZE_BlockRespawnsStageCleared");
    MarkNativeAsOptional("RLZE_HasOutbreakStarted");
    MarkNativeAsOptional("RLZE_ForceRoundWin");
    MarkNativeAsOptional("RLZE_AdminSlay");
    MarkNativeAsOptional("RLZE_RespawnPlayer");
    MarkNativeAsOptional("RLZE_MakeHuman");
    MarkNativeAsOptional("RLZE_GetRoundTimeLeft");
    MarkNativeAsOptional("RLZE_SetRoundTimeLeft");
}
#endif
