#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
#include <redline_ze>

public Plugin myinfo =
{
    name        = "[Redline ZE] Core Infection & Round Engine",
    author      = RLZE_AUTHOR,
    description = "Redline: Zombie Escape core infection loop, Alpha Zombies, life caps, and round clock.",
    version     = RLZE_VERSION,
    url         = ""
};

ConVar g_cvEnabled;
ConVar g_cvZeMapsOnly;
ConVar g_cvSetupTime;
ConVar g_cvInfectRatio;
ConVar g_cvAlphaHP;
ConVar g_cvZombieHP;
ConVar g_cvAlphaLives;
ConVar g_cvZombieLives;
ConVar g_cvDefaultRoundTime;
ConVar g_cvPlayerScale;
ConVar g_cvBackstabDamage;
ConVar g_cvTauntInstakill;
ConVar g_cvWorldWipeWin;
ConVar g_cvZombieHeavyFood;
ConVar g_cvZombieVoodooSouls;
ConVar g_cvZmMode;
ConVar g_cvZmRoundTime;
ConVar g_cvZmZombieLives;
ConVar g_cvBlockZombieSuicide;
ConVar g_cvAlphaReplace;
ConVar g_cvLastHuman;
ConVar g_cvLastHumanHP;
ConVar g_cvLastHumanUber;
ConVar g_cvInfectStun;
ConVar g_cvAlphaSpawnStun;
ConVar g_cvStripSpawnRooms;
ConVar g_cvInfectShareDemo;
ConVar g_cvInfectShareSpy;
ConVar g_cvInfectShareZSpy;
ConVar g_cvInfectShareZSpyDefense;
ConVar g_cvZombieDrainMelee;
ConVar g_cvClassChangeSetup;
ConVar g_cvOutbreakSound;
ConVar g_cvClassChangeAlpha;
ConVar g_cvClassChangeZombie;
ConVar g_cvMinPlayers;

bool g_bLastHumanDone;

// World-kill burst tracking for the "every Zombie wiped at once" rule (finale nukes)
#define WORLD_WIPE_WINDOW 2.5
float g_flWorldKillBurstStart;
float g_flWorldKillBurstLast;
int   g_iWorldKillBurst;
float g_flLastSpawnTime[MAXPLAYERS + 1];
int   g_iRoundWinRef = INVALID_ENT_REFERENCE;

// Round-end safety net: ForceTeamWin checks a moment later that the round really ended, and a
// once-a-second check catches any team wipe no event reported (suicide, leaving, team switch...).
bool   g_bAwaitingRoundEnd;

// Stage beaten (rlze_mapbridge saw the map's stage-clear message): nobody respawns this round
#define STAGE_CLEAR_END_DELAY 12.0
bool   g_bRespawnBlocked;

// Free-roam: fewer than 2 players at the outbreak. Nobody is infected and the round doesn't end on
// "no Zombie / no Survivor"; once sm_rlze_min_players are on a team, the round restarts for a normal outbreak.
#define SOLO_RESTART_DELAY  5
bool   g_bSoloRound;
bool   g_bSoloRestarting;
TFTeam g_tPendingWinTeam;

// Outbreak countdown timer (kept so a round restart during setup can't start a second one)
Handle g_hSetupTimer;

// Per-round Zombie state by SteamID, so a reconnect can't reset lives or shed Alpha status
StringMap g_hRoundZombieState;
enum struct SavedZombieState
{
    int  livesUsed;
    bool outOfLives;
    bool alpha;
}
bool g_bLateLoad;
StringMap g_hCvarOriginals;

#define SND_LAST_HUMAN "vo/announcer_am_lastmanalive01.mp3"

GlobalForward g_fwdFirstInfection;
GlobalForward g_fwdPlayerInfected;

Handle g_hHudSetup;

bool g_bRoundActive;
bool g_bFirstInfectionDone;
int  g_iSetupCountdown;
int  g_iMapRoundTime;
int  g_iRoundTimerRef = INVALID_ENT_REFERENCE;
int  g_iHookedTimerRef = INVALID_ENT_REFERENCE;
bool g_bIsZeMap;
bool g_bIsZmMap;

bool IsModEnabled()
{
    return g_cvEnabled != null && g_cvZeMapsOnly != null
        && g_cvEnabled.BoolValue
        && (!g_cvZeMapsOnly.BoolValue || g_bIsZeMap || g_bIsZmMap);
}

// ZM (zombie survival / hold-out) rules: Survivors win when the round timer runs out, Zombies
// respawn without a life limit (sm_rlze_zm_zombie_lives) and the fallback round is short
// (sm_rlze_zm_roundtime). On by default for zm_ maps; a map profile can force it either way.
bool IsZmMode()
{
    if (g_cvZmMode == null)
    {
        return false;
    }
    int mode = g_cvZmMode.IntValue;
    return (mode < 0) ? g_bIsZmMap : (mode == 1);
}

bool MapHasPrefix(const char[] mapName, const char[] prefix)
{
    char slashed[BUF_TINY];
    Format(slashed, sizeof(slashed), "/%s", prefix);
    return StrContains(mapName, prefix, false) == 0
        || StrContains(mapName, slashed, false) != -1;
}

void UpdateMapEligibility()
{
    char mapName[PLATFORM_MAX_PATH];
    GetCurrentMap(mapName, sizeof(mapName));
    g_bIsZeMap = MapHasPrefix(mapName, "ze_");
    g_bIsZmMap = MapHasPrefix(mapName, "zm_");
}

bool g_bIsZombie[MAXPLAYERS + 1];
bool g_bIsAlpha[MAXPLAYERS + 1];
bool g_bWasAlphaLastRound[MAXPLAYERS + 1];
bool g_bOutOfLives[MAXPLAYERS + 1];
int  g_iLivesUsed[MAXPLAYERS + 1];
int  g_iZombieMaxHP[MAXPLAYERS + 1];
bool g_bWasHumanAtOutbreak[MAXPLAYERS + 1];
int  g_iInfectCustomKill;                // damagecustom of the hit being turned into an infection (kill feed icon)
float g_flClassChangeUntil[MAXPLAYERS + 1]; // a fresh Zombie may switch class in place until then (once)
float g_flTurnStunUntil[MAXPLAYERS + 1];    // the turn / Alpha spawn stun runs until then (a class change keeps it)
bool  g_bTurnStunAlpha[MAXPLAYERS + 1];
bool  g_bAdminSlain[MAXPLAYERS + 1];        // the next death is an admin slay: no life used, not a map kill

// Voodoo-Cursed Soul wearables (TF2 item defs by TFClassType: Scout..Engineer).
#define SKIN_ZOMBIE             4   // RED zombie skin (5 = BLU); Zombies are always RED
#define SKIN_ZOMBIE_SPY        22   // Spy: 22 = RED, 23 = BLU
// The souls are Halloween-only items and TF2 refuses to equip them the rest of the year. The wearable
// borrows the definition of an unrestricted cosmetic (Employee Badge C) only while it is being equipped.
#define ITEM_UNRESTRICTED_COSMETIC 166

Handle g_hSDKEquipWearable;
int    g_iZombieSoulWearable[MAXPLAYERS + 1];

static const char g_sZombieSoulModels[][] =
{
    "",
    "models/player/items/scout/scout_zombie.mdl",
    "models/player/items/sniper/sniper_zombie.mdl",
    "models/player/items/soldier/soldier_zombie.mdl",
    "models/player/items/demo/demo_zombie.mdl",
    "models/player/items/medic/medic_zombie.mdl",
    "models/player/items/heavy/heavy_zombie.mdl",
    "models/player/items/pyro/pyro_zombie.mdl",
    "models/player/items/spy/spy_zombie.mdl",
    "models/player/items/engineer/engineer_zombie.mdl"
};

static const int g_iZombieSoulItemDefs[] =
{
    -1, 5617, 5625, 5618, 5620, 5622, 5619, 5624, 5623, 5621
};

static int g_iZombieSoulModelIndex[sizeof(g_sZombieSoulModels)];

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;
    CreateNative("RLZE_IsEnabled", Native_IsEnabled);
    CreateNative("RLZE_IsPlayerZombie", Native_IsPlayerZombie);
    CreateNative("RLZE_IsAlphaZombie", Native_IsAlphaZombie);
    CreateNative("RLZE_IsRoundActive", Native_IsRoundActive);
    CreateNative("RLZE_SetRoundTime", Native_SetRoundTime);
    CreateNative("RLZE_InfectClient", Native_InfectClient);
    CreateNative("RLZE_BlockRespawnsStageCleared", Native_BlockRespawnsStageCleared);
    CreateNative("RLZE_HasOutbreakStarted", Native_HasOutbreakStarted);
    CreateNative("RLZE_ForceRoundWin", Native_ForceRoundWin);
    CreateNative("RLZE_AdminSlay", Native_AdminSlay);
    CreateNative("RLZE_RespawnPlayer", Native_RespawnPlayer);
    CreateNative("RLZE_MakeHuman", Native_MakeHuman);
    CreateNative("RLZE_GetRoundTimeLeft", Native_GetRoundTimeLeft);
    CreateNative("RLZE_SetRoundTimeLeft", Native_SetRoundTimeLeft);

    g_fwdFirstInfection = new GlobalForward("RLZE_OnFirstInfection", ET_Ignore);
    g_fwdPlayerInfected = new GlobalForward("RLZE_OnPlayerInfected", ET_Ignore, Param_Cell, Param_Cell, Param_Cell);

    RegPluginLibrary("redline_ze");
    return APLRes_Success;
}

public void OnPluginStart()
{
    g_cvEnabled          = CreateConVar("sm_rlze_enabled", "1", "Enable Redline: Zombie Escape core.", _, true, 0.0, true, 1.0);
    g_cvZeMapsOnly       = CreateConVar("sm_rlze_ze_maps_only", "1", "Only activate Redline ZE on maps with a ze_ (escape) or zm_ (survival) prefix.", _, true, 0.0, true, 1.0);
    g_cvSetupTime        = CreateConVar("sm_rlze_setup_time", "9", "Seconds before Alpha Zombies are infected.", _, true, 3.0, true, 30.0);
    g_cvInfectRatio      = CreateConVar("sm_rlze_infect_ratio", "0.15", "Ratio of Humans chosen as Alpha Zombies (~15%).", _, true, 0.05, true, 0.50);
    g_cvAlphaHP          = CreateConVar("sm_rlze_alpha_hp", "15000", "Base HP for Alpha Zombies.", _, true, 1000.0, true, 50000.0);
    g_cvZombieHP         = CreateConVar("sm_rlze_zombie_hp", "9000", "Base HP for Regular Zombies.", _, true, 500.0, true, 50000.0);
    g_cvAlphaLives       = CreateConVar("sm_rlze_alpha_lives", "4", "Max lives per round for Alpha Zombies (0 = infinite).", _, true, 0.0, true, 20.0);
    g_cvZombieLives      = CreateConVar("sm_rlze_zombie_lives", "3", "Max lives per round for Regular Zombies (0 = infinite).", _, true, 0.0, true, 20.0);
    g_cvDefaultRoundTime = CreateConVar("sm_rlze_default_roundtime", "900", "Fallback round time in seconds if map omits roundtime_new.", _, true, 60.0, true, 7200.0);
    g_cvPlayerScale       = CreateConVar("sm_rlze_player_scale", "0.72", "Uniform player model and collision-hull scale (same on every map).", _, true, 0.5, true, 1.0);
    g_cvBackstabDamage    = CreateConVar("sm_rlze_backstab_damage", "600", "Damage a Survivor Spy backstab deals to a Zombie (0 = stock instant kill).", _, true, 0.0, true, 50000.0);
    g_cvTauntInstakill    = CreateConVar("sm_rlze_taunt_instakill", "1", "Zombie taunt kills infect Survivors instantly (Survivor taunts on Zombies keep normal damage; Kamikaze excluded).", _, true, 0.0, true, 1.0);
    g_cvWorldWipeWin      = CreateConVar("sm_rlze_world_wipe_win", "1", "Survivors win when every Zombie is dead at once after a map hazard kill (e.g. the finale nuke).", _, true, 0.0, true, 1.0);
    g_cvZmMode            = CreateConVar("sm_rlze_zm_mode", "-1", "ZM survival rules (Survivors win on time-out, unlimited Zombie lives): -1 = auto (on for zm_ maps), 0 = off, 1 = on.", _, true, -1.0, true, 1.0);
    g_cvZmRoundTime       = CreateConVar("sm_rlze_zm_roundtime", "240", "Fallback round time in seconds in ZM mode if the map omits roundtime_new.", _, true, 60.0, true, 7200.0);
    g_cvZmZombieLives     = CreateConVar("sm_rlze_zm_zombie_lives", "0", "Max lives per round for every Zombie in ZM mode (0 = infinite).", _, true, 0.0, true, 20.0);
    g_cvZombieHeavyFood   = CreateConVar("sm_rlze_zombie_heavy_food", "1", "Zombie Heavies keep their lunchbox secondary (Sandvich, Dalokohs, Steak...).", _, true, 0.0, true, 1.0);
    g_cvZombieVoodooSouls = CreateConVar("sm_rlze_zombie_voodoo_souls", "1", "Give Zombies their class-specific Voodoo-Cursed Soul appearance.", _, true, 0.0, true, 1.0);

    g_cvBlockZombieSuicide = CreateConVar("sm_rlze_block_zombie_suicide", "1", "After the outbreak, block kill / explode / spectate for Zombies (0 = off, 1 = Alpha Zombies only, 2 = all Zombies).", _, true, 0.0, true, 2.0);
    g_cvAlphaReplace      = CreateConVar("sm_rlze_alpha_replace", "1", "If the last Zombie leaves (disconnect / spectate) a random Survivor becomes a new Alpha instead of handing the Survivors the round.", _, true, 0.0, true, 1.0);

    g_cvLastHuman         = CreateConVar("sm_rlze_lasthuman", "0", "Buff the last Survivor standing (bonus HP, mini-crits, short uber).", _, true, 0.0, true, 1.0);
    g_cvLastHumanHP       = CreateConVar("sm_rlze_lasthuman_hp", "585", "Bonus (overheal) HP given to the last Survivor.", _, true, 0.0, true, 5000.0);
    g_cvLastHumanUber     = CreateConVar("sm_rlze_lasthuman_uber", "2.0", "Seconds of uber given to the last Survivor (0 = none).", _, true, 0.0, true, 10.0);
    g_cvInfectStun        = CreateConVar("sm_rlze_infect_stun", "3.0", "Seconds a Survivor infected in place is stunned (can't move or attack) after turning (0 = off).", _, true, 0.0, true, 10.0);
    g_cvAlphaSpawnStun    = CreateConVar("sm_rlze_alpha_spawn_stun", "3.0", "Seconds Alpha Zombies are stunned and ubered after spawning, giving Survivors a head start (0 = off).", _, true, 0.0, true, 20.0);
    g_cvStripSpawnRooms   = CreateConVar("sm_rlze_strip_spawnrooms", "1", "At the outbreak, remove BLU respawn rooms / visualizers and disable every resupply cabinet so Survivors can't hide or refill.", _, true, 0.0, true, 1.0);

    g_cvInfectShareDemo   = CreateConVar("sm_rlze_infect_share_demo", "0.35", "Survivor Demoman defense: share of their max HP one Zombie melee hit takes (1.0 = turns at once). A hit that would reach 0 HP infects.", _, true, 0.05, true, 1.0);
    g_cvInfectShareSpy    = CreateConVar("sm_rlze_infect_share_spy", "0.50", "Survivor Spy defense: share of their max HP one Zombie melee hit takes (1.0 = turns at once).", _, true, 0.05, true, 1.0);
    g_cvInfectShareZSpy   = CreateConVar("sm_rlze_infect_share_zspy", "0.50", "Zombie Spy melee hit (not a backstab) on any other Survivor: share of their max HP it takes (0.50 = 2 hits). A backstab always infects at once.", _, true, 0.05, true, 1.0);
    g_cvInfectShareZSpyDefense = CreateConVar("sm_rlze_infect_share_zspy_defense", "0.35", "Zombie Spy melee hit (not a backstab) on a Survivor Demoman or Spy: share of their max HP it takes.", _, true, 0.05, true, 1.0);

    g_cvClassChangeAlpha  = CreateConVar("sm_rlze_class_change_alpha", "20", "Seconds after spawning in which an Alpha Zombie can change class on the spot, once (0 = off).", _, true, 0.0, true, 60.0);
    g_cvClassChangeZombie = CreateConVar("sm_rlze_class_change_zombie", "5", "Seconds after spawning or turning in which a regular Zombie can change class on the spot, once (0 = off).", _, true, 0.0, true, 60.0);
    g_cvClassChangeSetup  = CreateConVar("sm_rlze_class_change_setup", "1", "During the setup countdown a Survivor who changes class respawns at once as the new class (full health, back at spawn). Locked at the outbreak.", _, true, 0.0, true, 1.0);
    g_cvZombieDrainMelee  = CreateConVar("sm_rlze_zombie_drain_melee", "1", "Zombie Heavy GRU / Eviction Notice / Bread Bite: 1 = keep the weapon with its max-health drain turned off, 0 = swap it for stock Fists.", _, true, 0.0, true, 1.0);
    g_cvOutbreakSound     = CreateConVar("sm_rlze_outbreak_sound", "Announcer.AM_RoundStartRandom", "Game sound played to everyone at the outbreak (empty = none).");

    g_cvMinPlayers        = CreateConVar("sm_rlze_min_players", "2", "Players needed on a team at the outbreak for a real round. With fewer, the round is free-roam (no infection, no win) until enough join, then it restarts.", _, true, 2.0, true, 16.0);

    AutoExecConfig(true, "redline_ze_core");
    UpdateMapEligibility();
    InitZombieSoulSDKCall();
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iZombieSoulWearable[i] = INVALID_ENT_REFERENCE;
    }
    g_hCvarOriginals = new StringMap();
    g_hRoundZombieState = new StringMap();

    g_hHudSetup = CreateHudSynchronizer();

    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_win", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_stalemate", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("player_team", Event_PlayerTeam);

    AddCommandListener(Command_JoinTeam, "jointeam");
    AddCommandListener(Command_JoinTeam, "autoteam");
    AddCommandListener(Command_JoinClass, "joinclass");
    AddCommandListener(Command_JoinClass, "join_class");
    AddCommandListener(Command_ZombieSuicide, "kill");
    AddCommandListener(Command_ZombieSuicide, "explode");
    AddCommandListener(Command_ZombieSuicide, "spectate");

    RegAdminCmd("sm_rlze_infect", AdminCmd_ForceInfect, ADMFLAG_SLAY, "sm_rlze_infect <#userid|name> [alpha 0/1] - Force infect a player.");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }

    if (g_bLateLoad)
    {
        RebuildRoundStateAfterReload();
    }
}

public void OnPluginEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        ClearZombieSoul(i);
    }
    RLZE_RestoreConVars(g_hCvarOriginals);
}

// Hot reload mid-round: rebuild round / Zombie state from the live teams instead of starting blank.
// Alpha status and lives used are lost (everyone on RED counts as a regular Zombie).
void RebuildRoundStateAfterReload()
{
    if (!IsModEnabled() || GameRules_GetProp("m_bInWaitingForPlayers") == 1
        || GameRules_GetRoundState() != RoundState_RoundRunning)
    {
        return;
    }

    g_bRoundActive = true;

    // Take the live round timer back, so the round-time natives and its OnFinished hook work again
    int timerEnt = FindEntityByClassname(-1, "team_round_timer");
    if (timerEnt != -1)
    {
        g_iRoundTimerRef = EntIndexToEntRef(timerEnt);
        if (g_iHookedTimerRef != g_iRoundTimerRef)
        {
            HookSingleEntityOutput(timerEnt, "OnFinished", OnRoundTimerFinished, false);
            g_iHookedTimerRef = g_iRoundTimerRef;
        }
    }

    int zombies = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && TF2_GetClientTeam(i) == TFTeam_Red)
        {
            g_bIsZombie[i] = true;
            g_iZombieMaxHP[i] = g_cvZombieHP.IntValue;
            zombies++;
        }
    }

    if (zombies > 0)
    {
        g_bFirstInfectionDone = true;
        LogMessage("Reloaded mid-round: restored %d Zombie(s) from RED.", zombies);
    }
    else
    {
        // Still in setup: restart the outbreak countdown
        g_iSetupCountdown = g_cvSetupTime.IntValue;
        StartSetupCountdown();
        LogMessage("Reloaded during setup: outbreak countdown restarted.");
    }
}

public void OnMapStart()
{
    UpdateMapEligibility();
    for (int i = 1; i <= MaxClients; i++)
    {
        g_iZombieSoulWearable[i] = INVALID_ENT_REFERENCE;
        if (IsClientInGame(i))
        {
            ClearZombieSoul(i);
        }
    }
    g_hSetupTimer = null; // TIMER_FLAG_NO_MAPCHANGE timers are already gone
    g_hRoundZombieState.Clear();
    g_iWorldKillBurst = 0;
    g_bRoundActive = false;
    g_bFirstInfectionDone = false;
    g_bAwaitingRoundEnd = false;
    g_bRespawnBlocked = false;
    g_iMapRoundTime = 0;
    g_iRoundTimerRef = INVALID_ENT_REFERENCE;
    g_iHookedTimerRef = INVALID_ENT_REFERENCE;

    PrecacheSound("vo/nemesis.mp3", true);
    PrecacheSound(SND_LAST_HUMAN, true);
    char outbreakSnd[BUF_MED];
    g_cvOutbreakSound.GetString(outbreakSnd, sizeof(outbreakSnd));
    if (outbreakSnd[0] != '\0')
    {
        PrecacheScriptSound(outbreakSnd);
    }
    PrecacheZombieSoulModels();

    CreateTimer(1.0, Timer_WinConditionWatchdog, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    CreateTimer(0.25, Timer_PlayerScaleClamp, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public void OnConfigsExecuted()
{
    // Server settings are put back to their pre-Redline values on non-ZE maps and on unload
    if (!IsModEnabled())
    {
        RLZE_RestoreConVars(g_hCvarOriginals);
        return;
    }

    RLZE_OverrideConVar(g_hCvarOriginals, "mp_autoteambalance", "0");
    RLZE_OverrideConVar(g_hCvarOriginals, "mp_teams_unbalance_limit", "0");
    RLZE_OverrideConVar(g_hCvarOriginals, "tf_weapon_criticals", "0");
    RLZE_OverrideConVar(g_hCvarOriginals, "tf_avoidteammates", "1");
    RLZE_OverrideConVar(g_hCvarOriginals, "tf_avoidteammates_pushaway", "0");
}

public void OnClientPutInServer(int client)
{
    ResetClientState(client);
    g_bWasAlphaLastRound[client] = false;

    SDKHook(client, SDKHook_OnTakeDamage, OnClientTakeDamage);
    SDKHook(client, SDKHook_GetMaxHealth, OnClientGetMaxHealth);
}

public void OnClientDisconnect(int client)
{
    bool wasActiveZombie = g_bIsZombie[client] && !g_bOutOfLives[client];
    SaveZombieStateForReconnect(client);
    ResetClientState(client);
    g_bWasAlphaLastRound[client] = false;

    if (g_bRoundActive && g_bFirstInfectionDone)
    {
        // Queued before the win check so a replacement Alpha exists by the time it runs
        if (wasActiveZombie)
        {
            RequestFrame(Frame_ReplaceMissingZombies, client);
        }
        // The leaver can still read as in-game on their team next frame: skip them in the count
        RequestFrame(Frame_CheckWinConditions, client);
    }
}

// A Zombie that leaves mid-round keeps its lives used, out-of-lives state and Alpha status for the
// rest of the round, so `retry` can't refill Zombie lives or shed the Alpha suicide block.
void SaveZombieStateForReconnect(int client)
{
    if (!g_bRoundActive || !g_bFirstInfectionDone || !g_bIsZombie[client]
        || !IsClientInGame(client) || IsFakeClient(client))
    {
        return;
    }

    char auth[BUF_MED];
    if (!GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)))
    {
        return;
    }

    SavedZombieState state;
    state.livesUsed = g_iLivesUsed[client];
    state.outOfLives = g_bOutOfLives[client];
    state.alpha = g_bIsAlpha[client];
    g_hRoundZombieState.SetArray(auth, state, sizeof(state));
}

public void OnClientPostAdminCheck(int client)
{
    if (!IsModEnabled() || !g_bRoundActive || !g_bFirstInfectionDone || IsFakeClient(client))
    {
        return;
    }

    char auth[BUF_MED];
    SavedZombieState state;
    if (!GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth))
        || !g_hRoundZombieState.GetArray(auth, state, sizeof(state)))
    {
        return;
    }

    g_bIsZombie[client] = true;
    g_bIsAlpha[client] = state.alpha;
    g_iLivesUsed[client] = state.livesUsed;
    g_bOutOfLives[client] = state.outOfLives;
    g_iZombieMaxHP[client] = state.alpha ? g_cvAlphaHP.IntValue : g_cvZombieHP.IntValue;
    LogMessage("Restored Zombie state for %L after reconnect (lives used %d%s%s).", client, state.livesUsed,
        state.outOfLives ? ", out of lives" : "", state.alpha ? ", Alpha" : "");
}

bool IsZombieLeaveBlocked(int client)
{
    if (!IsModEnabled() || !g_bRoundActive || !g_bFirstInfectionDone
        || client <= 0 || !IsClientInGame(client) || !g_bIsZombie[client] || g_bOutOfLives[client])
    {
        return false;
    }

    int mode = g_cvBlockZombieSuicide.IntValue;
    return (mode == 2 || (mode == 1 && g_bIsAlpha[client]));
}

// ZR-style suicide intercept: an Alpha burning its lives with kill / explode (or ducking into
// spectator) would otherwise hand the Survivors the round.
public Action Command_ZombieSuicide(int client, const char[] command, int argc)
{
    if (IsZombieLeaveBlocked(client))
    {
        PrintToChat(client, "%s \x07FF4040%s can't use that during the round.", RLZE_CHAT_TAG,
            g_bIsAlpha[client] ? "Alpha Zombies" : "Zombies");
        return Plugin_Handled;
    }

    if (StrEqual(command, "spectate", false))
    {
        QueueZombieReplacement(client);
    }
    return Plugin_Continue;
}

// Catches moves to spectator that skip the command listeners (admin move, other plugins).
// A second queued replacement is harmless: it sees the new Alpha on RED and does nothing.
public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    if (event.GetBool("disconnect"))
    {
        return;
    }

    // Any team change mid-round can empty a team (the last Survivor going spectator, the last
    // Zombie switching away): re-check the round once the change has gone through.
    if (IsModEnabled() && g_bRoundActive && g_bFirstInfectionDone)
    {
        RequestFrame(Frame_CheckWinConditions);
    }

    if (event.GetInt("team") != view_as<int>(TFTeam_Spectator))
    {
        return;
    }

    QueueZombieReplacement(GetClientOfUserId(event.GetInt("userid")));
}

void QueueZombieReplacement(int client)
{
    if (IsModEnabled() && g_bRoundActive && g_bFirstInfectionDone
        && client > 0 && client <= MaxClients && g_bIsZombie[client] && !g_bOutOfLives[client])
    {
        RequestFrame(Frame_ReplaceMissingZombies, client);
    }
}

// The last active Zombie left (disconnect / spectator) rather than being beaten: pick a new Alpha
// from the living Survivors so the round carries on. `leaver` is skipped: a disconnecting client
// can still read as in-game on RED for a frame.
public void Frame_ReplaceMissingZombies(int leaver)
{
    // Whatever happens below, re-check the round: a Zombie that left while waiting to respawn fires
    // no player_death, so without this a Zombie-less round could run on until the timer.
    RequestFrame(Frame_CheckWinConditions);

    if (!g_cvAlphaReplace.BoolValue || !IsModEnabled() || !g_bRoundActive || !g_bFirstInfectionDone)
    {
        return;
    }

    int humans[MAXPLAYERS + 1];
    int humanCount = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == leaver || !IsClientInGame(i))
        {
            continue;
        }

        TFTeam team = TF2_GetClientTeam(i);
        if (team == TFTeam_Red && !g_bOutOfLives[i])
        {
            return; // a Zombie is still in play
        }
        if (team == TFTeam_Blue && IsPlayerAlive(i) && !g_bIsZombie[i])
        {
            humans[humanCount++] = i;
        }
    }

    // A lone Survivor keeps the win
    if (humanCount < 2)
    {
        return;
    }

    int chosen = humans[GetRandomInt(0, humanCount - 1)];
    g_bWasAlphaLastRound[chosen] = true;
    PrintToChatAll("%s \x07FF4040The last Zombie left! \x0766CCFF%N \x07EBEBEBbecomes the new Alpha.", RLZE_CHAT_TAG, chosen);
    InfectPlayer(chosen, 0, true, humanCount);
}

void ResetClientState(int client)
{
    ClearZombieSoul(client);
    g_bIsZombie[client] = false;
    g_bIsAlpha[client] = false;
    g_bOutOfLives[client] = false;
    g_iLivesUsed[client] = 0;
    g_iZombieMaxHP[client] = 0;
    g_bWasHumanAtOutbreak[client] = false;
    g_flClassChangeUntil[client] = 0.0;
    g_flTurnStunUntil[client] = 0.0;
    g_bAdminSlain[client] = false;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsModEnabled() || GameRules_GetProp("m_bInWaitingForPlayers") == 1)
    {
        return;
    }

    g_bRoundActive = true;
    g_bFirstInfectionDone = false;
    g_bAwaitingRoundEnd = false;
    g_bRespawnBlocked = false;
    g_bSoloRound = false;
    g_bSoloRestarting = false;
    g_bLastHumanDone = false;
    g_iSetupCountdown = g_cvSetupTime.IntValue;
    g_iWorldKillBurst = 0;
    g_hRoundZombieState.Clear();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
        {
            continue;
        }

        TFTeam team = TF2_GetClientTeam(i);
        bool returnFromElim = g_bOutOfLives[i];
        ResetClientState(i);

        if (team == TFTeam_Red || team == TFTeam_Blue || returnFromElim)
        {
            // Last round's Zombies were already respawned in the RED spawn before this event. Switching
            // them alive would leave the new Survivors standing in the Zombie spawn, so respawn them at
            // a BLU spawn instead (ze_metro_world: RED room teleports out after the outbreak).
            bool movedToBlue = false;
            if (TF2_GetClientTeam(i) != TFTeam_Blue)
            {
                SwitchTeamAlive(i, TFTeam_Blue);
                movedToBlue = true;
            }

            SetEntProp(i, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_PLAYER);
            if (!IsPlayerAlive(i) || movedToBlue)
            {
                TF2_RespawnPlayer(i);
            }
            else
            {
                TF2_RemoveCondition(i, TFCond_Buffed); // last-human buff from the previous round
                ResetHumanVitals(i);
                RequestFrame(Frame_ApplyPlayerScale, GetClientUserId(i));
            }
        }
    }

    int fallbackSecs = IsZmMode() ? g_cvZmRoundTime.IntValue : g_cvDefaultRoundTime.IntValue;
    int roundSecs = (g_iMapRoundTime > 0) ? g_iMapRoundTime : fallbackSecs;
    SpawnOrUpdateRoundTimer(roundSecs);

    StartSetupCountdown();
}

// One countdown at a time: a round restart during setup (mp_restartgame from a map, admin restart)
// would otherwise leave the old timer running too and the outbreak would come twice as fast.
void StartSetupCountdown()
{
    delete g_hSetupTimer;
    g_hSetupTimer = CreateTimer(1.0, Timer_SetupCountdown, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    g_bRoundActive = false;
    g_bFirstInfectionDone = false;
    g_bAwaitingRoundEnd = false;
    g_bRespawnBlocked = false;
}

public Action Timer_SetupCountdown(Handle timer)
{
    if (!IsModEnabled() || !g_bRoundActive || g_bFirstInfectionDone)
    {
        g_hSetupTimer = null;
        return Plugin_Stop;
    }

    if (g_iSetupCountdown > 0)
    {
        SetHudTextParams(-1.0, 0.22, 1.1, 255, 75, 75, 255, 0, 0.0, 0.0, 0.0);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i))
            {
                ShowSyncHudText(i, g_hHudSetup, "Outbreak in %d second%s...", g_iSetupCountdown, (g_iSetupCountdown == 1) ? "" : "s");
            }
        }
        g_iSetupCountdown--;
        return Plugin_Continue;
    }

    g_hSetupTimer = null;
    TriggerFirstInfection();
    return Plugin_Stop;
}

void TriggerFirstInfection()
{
    int candidates[MAXPLAYERS + 1];
    int freshCandidates[MAXPLAYERS + 1];
    int totalCount = 0;
    int freshCount = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        g_bWasHumanAtOutbreak[i] = false;
        if (!IsClientInGame(i))
        {
            continue;
        }

        if (IsPlayerAlive(i) && TF2_GetClientTeam(i) == TFTeam_Blue && !g_bOutOfLives[i])
        {
            g_bWasHumanAtOutbreak[i] = true;
            candidates[totalCount++] = i;
            if (!g_bWasAlphaLastRound[i])
            {
                freshCandidates[freshCount++] = i;
            }
        }
    }

    if (totalCount < g_cvMinPlayers.IntValue)
    {
        g_bSoloRound = true;
        g_bFirstInfectionDone = true;
        PrintToChatAll("%s \x0766CCFFWaiting for players: \x07EBEBEBfree-roam until %d players are on (no infection, the round won't end). Admins can test the Zombie side with \x07FFD700!infect @me\x07EBEBEB.", RLZE_CHAT_TAG, g_cvMinPlayers.IntValue);
        LogMessage("Outbreak with %d player(s): free-roam until a 2nd player joins.", totalCount);
        InfectNonSurvivorsAtOutbreak();
        return;
    }

    int humanTotal = totalCount;
    int targetZombies = RoundToCeil(float(totalCount) * g_cvInfectRatio.FloatValue);
    if (targetZombies < 1)
    {
        targetZombies = 1;
    }
    if (targetZombies >= totalCount)
    {
        targetZombies = totalCount - 1;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        g_bWasAlphaLastRound[i] = false;
    }

    int infectedSoFar = 0;

    while (infectedSoFar < targetZombies && freshCount > 0)
    {
        int pickIdx = GetRandomInt(0, freshCount - 1);
        int chosen = freshCandidates[pickIdx];
        freshCandidates[pickIdx] = freshCandidates[--freshCount];

        g_bWasAlphaLastRound[chosen] = true;
        InfectPlayer(chosen, 0, true, humanTotal);
        infectedSoFar++;
    }

    while (infectedSoFar < targetZombies && totalCount > 0)
    {
        int pickIdx = GetRandomInt(0, totalCount - 1);
        int chosen = candidates[pickIdx];
        candidates[pickIdx] = candidates[--totalCount];

        if (g_bIsZombie[chosen])
        {
            continue;
        }

        g_bWasAlphaLastRound[chosen] = true;
        InfectPlayer(chosen, 0, true, humanTotal);
        infectedSoFar++;
    }

    g_bFirstInfectionDone = true;
    InfectNonSurvivorsAtOutbreak();
    StripSurvivorSpawnRooms();
    PlayOutbreakSound();
    PrintToChatAll("%s \x07FF4040%d Alpha Zombie%s \x07EBEBEBcrossed the Redline! %s", RLZE_CHAT_TAG, infectedSoFar, (infectedSoFar == 1) ? "" : "s",
        IsZmMode() ? "Hold your ground until the timer runs out!" : "Hold the line and escape!");

    Call_StartForward(g_fwdFirstInfection);
    Call_Finish();

    // With very few players the outbreak itself can leave a single Survivor: buff them now
    RequestFrame(Frame_CheckWinConditions);
}

void PlayOutbreakSound()
{
    char snd[BUF_MED];
    g_cvOutbreakSound.GetString(snd, sizeof(snd));
    if (snd[0] != '\0')
    {
        PrecacheScriptSound(snd);
        EmitGameSoundToAll(snd);
    }
}

void InfectNonSurvivorsAtOutbreak()
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client))
        {
            continue;
        }

        TFTeam team = TF2_GetClientTeam(client);
        if (team != TFTeam_Blue && team != TFTeam_Red)
        {
            continue;
        }

        if (g_bWasHumanAtOutbreak[client] || g_bIsZombie[client] || g_bOutOfLives[client])
        {
            continue;
        }

        InfectPlayer(client, 0, false);
    }
}

void InfectPlayer(int victim, int attacker = 0, bool alpha = false, int humanSnapshot = 0)
{
    if (!IsModEnabled() || !IsClientInGame(victim))
    {
        return;
    }

    g_bIsZombie[victim] = true;
    g_bWasHumanAtOutbreak[victim] = false;
    g_bIsAlpha[victim] = alpha;
    g_bOutOfLives[victim] = false;
    g_iLivesUsed[victim] = 0;

    int baseHP = alpha ? g_cvAlphaHP.IntValue : g_cvZombieHP.IntValue;
    if (alpha && humanSnapshot > 4)
    {
        int bonus = (humanSnapshot - 4) * 500;
        baseHP += bonus;
        if (baseHP > 20000)
        {
            baseHP = 20000;
        }
    }
    g_iZombieMaxHP[victim] = baseHP;

    DestroyEngineerBuildings(victim);

    float savedPos[VEC3_LEN];
    float savedAng[VEC3_LEN];
    bool wasAlive = IsPlayerAlive(victim);
    if (wasAlive)
    {
        GetClientAbsOrigin(victim, savedPos);
        GetClientEyeAngles(victim, savedAng);
    }

    SwitchTeamAlive(victim, TFTeam_Red);

    if (!IsPlayerAlive(victim))
    {
        TF2_RespawnPlayer(victim);
    }
    else
    {
        TF2_RegeneratePlayer(victim);
    }

    if (alpha || attacker == 0)
    {
        TeleportToZombieSpawn(victim);
    }
    else if (wasAlive)
    {
        TeleportEntity(victim, savedPos, savedAng, NULL_VECTOR);
    }

    SetEntProp(victim, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_PLAYER);
    RequestFrame(Frame_ApplyZombieLoadout, GetClientUserId(victim));
    RequestFrame(Frame_ApplyPlayerScale, GetClientUserId(victim));
    OpenClassChangeWindow(victim);

    EmitSoundToAll("vo/nemesis.mp3", victim, SNDCHAN_VOICE, SNDLEVEL_SCREAMING);
    SendInfectionFade(victim);

    // Alphas get a stunned + ubered head start at spawn; in-place infections get a short stun so
    // a fresh Zombie can't chain-infect the Survivors standing next to it.
    TF2_RemoveCondition(victim, TFCond_Buffed);
    float stun = 0.0;
    if (alpha)
    {
        stun = g_cvAlphaSpawnStun.FloatValue;
    }
    else if (attacker > 0)
    {
        stun = g_cvInfectStun.FloatValue;
    }
    if (stun > 0.0)
    {
        DataPack pack = new DataPack();
        pack.WriteCell(GetClientUserId(victim));
        pack.WriteFloat(stun);
        pack.WriteCell(alpha);
        RequestFrame(Frame_ApplyTurnStun, pack);
    }

    if (!alpha && attacker >= 1 && attacker <= MaxClients && attacker != victim && IsClientInGame(attacker))
    {
        SendInfectionKillFeed(victim, attacker, g_iInfectCustomKill);
    }

    FireInfectedForward(victim, attacker, alpha);

    if (g_bFirstInfectionDone)
    {
        RequestFrame(Frame_CheckWinConditions);
    }
}

// Infections show in the kill feed (as "Zombie killed Survivor" with the Zombie's melee icon) instead of
// a chat line, which flooded chat. The event goes to clients only: plugins never see it as a death.
// customkill (backstab, taunt kills) is passed on so the client shows TF2's own icon for it.
void SendInfectionKillFeed(int victim, int attacker, int customkill)
{
    Event feed = CreateEvent("player_death", true);
    if (feed == null)
    {
        return;
    }

    char icon[BUF_SMALL] = "skull";
    int melee = GetPlayerWeaponSlot(attacker, TFWeaponSlot_Melee);
    if (melee > MaxClients && IsValidEntity(melee))
    {
        char cls[BUF_MED];
        GetEntityClassname(melee, cls, sizeof(cls));
        if (StrContains(cls, "tf_weapon_", false) == 0)
        {
            strcopy(icon, sizeof(icon), cls[10]);
        }
    }

    feed.SetInt("userid", GetClientUserId(victim));
    feed.SetInt("victim_entindex", victim);
    feed.SetInt("attacker", GetClientUserId(attacker));
    feed.SetInt("inflictor_entindex", attacker);
    feed.SetString("weapon", icon);
    feed.SetString("weapon_logclassname", icon);
    feed.SetInt("customkill", customkill);

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            feed.FireToClient(i);
        }
    }
    feed.Cancel();
}

// ========================================================================
// Zombie class change window: a Zombie that just spawned or turned with a class it doesn't want can
// switch once, on the spot (no trip back to spawn, no life lost), for a few seconds.
// ========================================================================

void OpenClassChangeWindow(int client)
{
    float secs = g_bIsAlpha[client] ? g_cvClassChangeAlpha.FloatValue : g_cvClassChangeZombie.FloatValue;
    g_flClassChangeUntil[client] = (secs > 0.0) ? GetGameTime() + secs : 0.0;
    if (secs > 0.0 && !IsFakeClient(client))
    {
        PrintHintText(client, "You can change class for %.0f seconds (once).", secs);
    }
}

public Action Command_JoinClass(int client, const char[] command, int argc)
{
    if (TrySetupClassChange(client, argc))
    {
        return Plugin_Handled;
    }

    if (!IsModEnabled() || !g_bRoundActive || client <= 0 || !IsClientInGame(client) || argc < 1
        || !IsPlayerAlive(client) || !g_bIsZombie[client] || TF2_GetClientTeam(client) != TFTeam_Red
        || GetGameTime() > g_flClassChangeUntil[client])
    {
        return Plugin_Continue; // stock TF2: the new class applies on the next respawn
    }

    char arg[BUF_SMALL];
    GetCmdArg(1, arg, sizeof(arg));
    TFClassType wanted = TF2_GetClass(arg);
    if (wanted == TFClass_Unknown || wanted == TF2_GetPlayerClass(client))
    {
        return Plugin_Continue;
    }

    g_flClassChangeUntil[client] = 0.0; // once per spawn

    // Keep the share of health they had, so switching class is no free heal
    float frac = 1.0;
    if (g_iZombieMaxHP[client] > 0)
    {
        frac = float(GetClientHealth(client)) / float(g_iZombieMaxHP[client]);
        if (frac > 1.0)
        {
            frac = 1.0;
        }
    }

    TF2_SetPlayerClass(client, wanted, true, true);
    TF2_RegeneratePlayer(client);

    DataPack pack = new DataPack();
    pack.WriteCell(GetClientUserId(client));
    pack.WriteFloat(frac);
    RequestFrame(Frame_FinishZombieClassChange, pack);
    return Plugin_Handled;
}

// Survivors during the setup countdown: stock TF2 would queue the class for a respawn that never comes
// before the outbreak. Respawn them as the new class right away (full health, back at spawn).
bool TrySetupClassChange(int client, int argc)
{
    if (!IsModEnabled() || !g_cvClassChangeSetup.BoolValue || !g_bRoundActive || g_bFirstInfectionDone
        || g_hSetupTimer == null || client <= 0 || !IsClientInGame(client) || argc < 1
        || !IsPlayerAlive(client) || g_bIsZombie[client] || TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        return false;
    }

    char arg[BUF_SMALL];
    GetCmdArg(1, arg, sizeof(arg));
    TFClassType wanted = TF2_GetClass(arg);
    if (wanted == TFClass_Unknown || wanted == TF2_GetPlayerClass(client))
    {
        return false;
    }

    TF2_SetPlayerClass(client, wanted, true, true);
    TF2_RespawnPlayer(client);
    return true;
}

public void Frame_FinishZombieClassChange(DataPack pack)
{
    pack.Reset();
    int userid = pack.ReadCell();
    float frac = pack.ReadFloat();
    delete pack;

    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || !g_bIsZombie[client])
    {
        return;
    }

    Frame_ApplyZombieLoadout(userid);
    ApplyPlayerScale(client);
    int hp = RoundToCeil(float(g_iZombieMaxHP[client]) * frac);
    SetEntityHealth(client, (hp < 1) ? 1 : hp);

    // Switching class must not cut the turn / Alpha spawn stun short: put back whatever is left of it
    float left = g_flTurnStunUntil[client] - GetGameTime();
    if (left > 0.1 && !TF2_IsPlayerInCondition(client, TFCond_Dazed))
    {
        TF2_StunPlayer(client, left, 1.0, TF_STUNFLAGS_NORMALBONK);
    }
    if (left > 0.1 && g_bTurnStunAlpha[client] && !TF2_IsPlayerInCondition(client, TFCond_UberchargedCanteen))
    {
        TF2_AddCondition(client, TFCond_UberchargedCanteen, left);
    }
}

public void Frame_ApplyTurnStun(DataPack pack)
{
    pack.Reset();
    int client = GetClientOfUserId(pack.ReadCell());
    float stun = pack.ReadFloat();
    bool alpha = view_as<bool>(pack.ReadCell());
    delete pack;

    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || !g_bIsZombie[client])
    {
        return;
    }

    TF2_StunPlayer(client, stun, 1.0, TF_STUNFLAGS_NORMALBONK);
    g_flTurnStunUntil[client] = GetGameTime() + stun;
    g_bTurnStunAlpha[client] = alpha;
    if (alpha)
    {
        TF2_AddCondition(client, TFCond_UberchargedCanteen, stun);
    }
}

// Survivors can't hide behind a BLU spawn-room wall or refill at resupply once the outbreak starts.
// Removed entities come back on the next round's map reset.
void StripSurvivorSpawnRooms()
{
    if (!g_cvStripSpawnRooms.BoolValue)
    {
        return;
    }

    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "func_respawnroom")) != -1)
    {
        if (GetEntProp(ent, Prop_Send, "m_iTeamNum") == view_as<int>(TFTeam_Blue))
        {
            RemoveEntity(ent);
        }
    }

    ent = -1;
    while ((ent = FindEntityByClassname(ent, "func_respawnroomvisualizer")) != -1)
    {
        if (GetEntProp(ent, Prop_Send, "m_iTeamNum") == view_as<int>(TFTeam_Blue))
        {
            RemoveEntity(ent);
        }
    }

    ent = -1;
    while ((ent = FindEntityByClassname(ent, "func_regenerate")) != -1)
    {
        AcceptEntityInput(ent, "Disable");
    }
}

void TryLastHumanBuff(int aliveHumans, int activeZombies)
{
    if (g_bLastHumanDone || aliveHumans != 1 || activeZombies == 0 || !g_cvLastHuman.BoolValue)
    {
        return;
    }

    int last = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsPlayerAlive(i) && TF2_GetClientTeam(i) == TFTeam_Blue && !g_bIsZombie[i])
        {
            last = i;
            break;
        }
    }
    if (last == 0)
    {
        return;
    }

    g_bLastHumanDone = true;

    int bonus = g_cvLastHumanHP.IntValue;
    if (bonus > 0)
    {
        SetEntityHealth(last, GetClientHealth(last) + bonus);
    }
    TF2_AddCondition(last, TFCond_Buffed, TFCondDuration_Infinite);
    float uber = g_cvLastHumanUber.FloatValue;
    if (uber > 0.0)
    {
        TF2_AddCondition(last, TFCond_UberchargedCanteen, uber);
    }

    EmitSoundToAll(SND_LAST_HUMAN);
    PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBis the \x07FFD700last Survivor\x07EBEBEB! +%d HP and mini-crits. Make it count!", RLZE_CHAT_TAG, last, bonus);
}

void FireInfectedForward(int victim, int attacker, bool alpha)
{
    Call_StartForward(g_fwdPlayerInfected);
    Call_PushCell(victim);
    Call_PushCell(attacker);
    Call_PushCell(alpha);
    Call_Finish();
}

public void Frame_ApplyZombieLoadout(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || !g_bIsZombie[client])
    {
        return;
    }

    SetEntProp(client, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_PLAYER);

    // Find the Spy's actual invisibility weapon slot rather than assuming a
    // loadout-slot alias. Keep Stock Invis Watch / Dead Ringer, but not C&D (60).
    int spyWatchSlot = -1;
    if (TF2_GetPlayerClass(client) == TFClass_Spy)
    {
        for (int slot = 0; slot <= 7; slot++)
        {
            int weapon = GetPlayerWeaponSlot(client, slot);
            if (weapon <= MaxClients || !IsValidEntity(weapon))
            {
                continue;
            }

            char classname[BUF_MED];
            GetEntityClassname(weapon, classname, sizeof(classname));
            if (StrContains(classname, "tf_weapon_invis", false) == 0)
            {
                if (HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex")
                    && GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex") != 60)
                {
                    spyWatchSlot = slot;
                }
                break;
            }
        }
    }

    // Zombie Heavies may keep their lunchbox (Sandvich, Dalokohs, Steak, Fishcake, Banana...).
    int keepSecondarySlot = -1;
    if (g_cvZombieHeavyFood.BoolValue && TF2_GetPlayerClass(client) == TFClass_Heavy)
    {
        int secondary = GetPlayerWeaponSlot(client, TFWeaponSlot_Secondary);
        if (secondary > MaxClients && IsValidEntity(secondary))
        {
            char classname[BUF_MED];
            GetEntityClassname(secondary, classname, sizeof(classname));
            if (StrContains(classname, "tf_weapon_lunchbox", false) == 0)
            {
                keepSecondarySlot = TFWeaponSlot_Secondary;
            }
        }
    }

    // Keep melee for every Zombie, the permitted invisibility watch for Spies, and Heavy food.
    for (int slot = 0; slot <= 7; slot++)
    {
        if (slot == TFWeaponSlot_Melee || slot == spyWatchSlot || slot == keepSecondarySlot)
        {
            continue;
        }
        if (GetPlayerWeaponSlot(client, slot) != -1)
        {
            TF2_RemoveWeaponSlot(client, slot);
        }
    }

    StripZombieWearableShields(client);
    ReplaceMaxHealthDrainMelee(client);
    ApplyZombieSoulWearable(client);

    int melee = GetPlayerWeaponSlot(client, TFWeaponSlot_Melee);
    if (melee != -1)
    {
        SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", melee);
    }

    if (g_iZombieMaxHP[client] <= 0)
    {
        g_iZombieMaxHP[client] = g_cvZombieHP.IntValue;
    }
    SetEntityHealth(client, g_iZombieMaxHP[client]);
}

void InitZombieSoulSDKCall()
{
    Handle conf = LoadGameConfigFile("sm-tf2.games");
    if (conf == null)
    {
        LogError("Could not load sm-tf2.games for Voodoo-Cursed Soul wearables.");
        return;
    }

    int offset = GameConfGetOffset(conf, "RemoveWearable");
    CloseHandle(conf);
    if (offset == -1)
    {
        LogError("Could not find RemoveWearable offset for Voodoo-Cursed Soul wearables.");
        return;
    }

    StartPrepSDKCall(SDKCall_Player);
    PrepSDKCall_SetVirtual(offset - 1);
    PrepSDKCall_AddParameter(SDKType_CBaseEntity, SDKPass_Pointer);
    g_hSDKEquipWearable = EndPrepSDKCall();
    if (g_hSDKEquipWearable == null)
    {
        LogError("Could not create SDKCall CBasePlayer::EquipWearable.");
    }
}

void PrecacheZombieSoulModels()
{
    for (int i = 1; i < sizeof(g_sZombieSoulModels); i++)
    {
        g_iZombieSoulModelIndex[i] = PrecacheModel(g_sZombieSoulModels[i], true);
    }
}

void ClearZombieSoul(int client)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    int wearable = EntRefToEntIndex(g_iZombieSoulWearable[client]);
    g_iZombieSoulWearable[client] = INVALID_ENT_REFERENCE;
    if (wearable != INVALID_ENT_REFERENCE && IsValidEntity(wearable))
    {
        if (IsClientInGame(client))
        {
            TF2_RemoveWearable(client, wearable);
        }
        if (IsValidEntity(wearable))
        {
            RemoveEntity(wearable);
        }
    }

    if (IsClientInGame(client))
    {
        if (HasEntProp(client, Prop_Send, "m_bForcedSkin"))
        {
            SetEntProp(client, Prop_Send, "m_bForcedSkin", 0);
        }
        if (HasEntProp(client, Prop_Send, "m_nForcedSkin"))
        {
            SetEntProp(client, Prop_Send, "m_nForcedSkin", 0);
        }
    }
}

void ApplyZombieSoulWearable(int client)
{
    ClearZombieSoul(client);

    if (g_cvZombieVoodooSouls == null || !g_cvZombieVoodooSouls.BoolValue)
    {
        return;
    }

    if (TF2_IsPlayerInCondition(client, TFCond_HalloweenGhostMode))
    {
        return;
    }

    int playerClass = view_as<int>(TF2_GetPlayerClass(client));
    if (playerClass <= view_as<int>(TFClass_Unknown) || playerClass >= sizeof(g_iZombieSoulItemDefs))
    {
        return;
    }
    if (g_iZombieSoulModelIndex[playerClass] <= 0 || g_hSDKEquipWearable == null)
    {
        return;
    }

    int wearable = CreateEntityByName("tf_wearable");
    if (wearable == -1 || !IsValidEntity(wearable))
    {
        return;
    }

    SetEntProp(wearable, Prop_Send, "m_iItemDefinitionIndex", g_iZombieSoulItemDefs[playerClass]);
    SetEntProp(wearable, Prop_Send, "m_bInitialized", 1);
    SetEntProp(wearable, Prop_Send, "m_iEntityQuality", 0);
    SetEntProp(wearable, Prop_Send, "m_iEntityLevel", 1);
    DispatchSpawn(wearable);
    SetEntProp(wearable, Prop_Send, "m_nModelIndexOverrides", g_iZombieSoulModelIndex[playerClass]);
    SetEntProp(wearable, Prop_Send, "m_bValidatedAttachedEntity", 1);

    // Not initialized = TF2 leaves the model we set above alone while the definition is borrowed.
    SetEntProp(wearable, Prop_Send, "m_iItemDefinitionIndex", ITEM_UNRESTRICTED_COSMETIC);
    SetEntProp(wearable, Prop_Send, "m_bInitialized", 0);
    SDKCall(g_hSDKEquipWearable, client, wearable);

    // When TF2 refuses a wearable it never gets an owner and is deleted at the end of the frame.
    // Without the soul the zombie skin has see-through holes, so only force the skin with it on.
    if (!IsValidEntity(wearable) || GetEntPropEnt(wearable, Prop_Send, "m_hOwnerEntity") != client)
    {
        LogError("TF2 refused the Voodoo-Cursed Soul for class %d; keeping the normal look.", playerClass);
        if (IsValidEntity(wearable))
        {
            RemoveEntity(wearable);
        }
        return;
    }
    SetEntProp(wearable, Prop_Send, "m_iItemDefinitionIndex", g_iZombieSoulItemDefs[playerClass]);
    SetEntProp(wearable, Prop_Send, "m_bInitialized", 1);
    g_iZombieSoulWearable[client] = EntIndexToEntRef(wearable);

    SetEntProp(client, Prop_Send, "m_bForcedSkin", 1);
    SetEntProp(client, Prop_Send, "m_nForcedSkin",
        (playerClass == view_as<int>(TFClass_Spy)) ? SKIN_ZOMBIE_SPY : SKIN_ZOMBIE);
}

void StripZombieWearableShields(int client)
{
    int ent = -1;
    if (TF2_GetPlayerClass(client) != TFClass_DemoMan)
    {
        while ((ent = FindEntityByClassname(ent, "tf_wearable_demoshield")) != -1)
        {
            if (GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") == client)
            {
                TF2_RemoveWearable(client, ent);
            }
        }
    }

    ent = -1;
    while ((ent = FindEntityByClassname(ent, "tf_wearable_razorback")) != -1)
    {
        if (GetEntPropEnt(ent, Prop_Send, "m_hOwnerEntity") == client)
        {
            TF2_RemoveWearable(client, ent);
        }
    }
}

// GRU / Festive GRU / Bread Bite / Eviction Notice drain max health while active. On a 9000 HP Zombie
// that drain wrecks their health pool, so Zombie Heavies get stock Fists instead.
bool IsMaxHealthDrainMelee(int defIndex)
{
    return (defIndex == 239 || defIndex == 1084 || defIndex == 1100 || defIndex == 426);
}

void ReplaceMaxHealthDrainMelee(int client)
{
    if (TF2_GetPlayerClass(client) != TFClass_Heavy)
    {
        return;
    }

    int melee = GetPlayerWeaponSlot(client, TFWeaponSlot_Melee);
    if (melee <= MaxClients || !IsValidEntity(melee)
        || !HasEntProp(melee, Prop_Send, "m_iItemDefinitionIndex")
        || !IsMaxHealthDrainMelee(GetEntProp(melee, Prop_Send, "m_iItemDefinitionIndex")))
    {
        return;
    }

    if (g_cvZombieDrainMelee.BoolValue)
    {
        // Keep the weapon (and its speed boost) but zero its max-health drain. tf2attributes doesn't run
        // on 64-bit servers, so the attribute is set through VScript.
        SetVariantString("self.AddAttribute(\"mod_maxhealth_drain_rate\", 0.0, -1)");
        AcceptEntityInput(melee, "RunScriptCode");
        return;
    }

    TF2_RemoveWeaponSlot(client, TFWeaponSlot_Melee);

    int fists = CreateEntityByName("tf_weapon_fists");
    if (fists == -1)
    {
        return;
    }

    SetEntProp(fists, Prop_Send, "m_iItemDefinitionIndex", 5);
    SetEntProp(fists, Prop_Send, "m_bInitialized", 1);
    SetEntProp(fists, Prop_Send, "m_iEntityQuality", 0);
    SetEntProp(fists, Prop_Send, "m_iEntityLevel", 1);
    if (HasEntProp(fists, Prop_Send, "m_bValidatedAttachedEntity"))
    {
        SetEntProp(fists, Prop_Send, "m_bValidatedAttachedEntity", 1); // else other players may not see them
    }
    DispatchSpawn(fists);
    EquipPlayerWeapon(client, fists);

    PrintToChat(client, "%s \x07EBEBEBThe GRU / Eviction Notice drain Zombie health, so you got stock \x07FFD700Fists\x07EBEBEB.", RLZE_CHAT_TAG);
}

void DestroyEngineerBuildings(int client)
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "obj_*")) != -1)
    {
        if (HasEntProp(ent, Prop_Send, "m_hBuilder") && GetEntPropEnt(ent, Prop_Send, "m_hBuilder") == client)
        {
            RemoveEntity(ent);
        }
    }
}

void TeleportToZombieSpawn(int client)
{
    ArrayList spawns = new ArrayList();
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "info_player_teamspawn")) != -1)
    {
        if (GetEntProp(ent, Prop_Send, "m_iTeamNum") != view_as<int>(TFTeam_Red))
        {
            continue;
        }
        if (HasEntProp(ent, Prop_Data, "m_bDisabled") && GetEntProp(ent, Prop_Data, "m_bDisabled") != 0)
        {
            continue;
        }
        spawns.Push(ent);
    }

    if (spawns.Length > 0)
    {
        int chosenSpawn = spawns.Get(GetRandomInt(0, spawns.Length - 1));
        float pos[VEC3_LEN];
        float ang[VEC3_LEN];
        float zeroVel[VEC3_LEN];
        GetEntPropVector(chosenSpawn, Prop_Data, "m_vecOrigin", pos);
        GetEntPropVector(chosenSpawn, Prop_Data, "m_angRotation", ang);
        pos[AXIS_Z] += 4.0;
        TeleportEntity(client, pos, ang, zeroVel);
    }

    delete spawns;
}

public Action OnClientGetMaxHealth(int client, int &maxHealth)
{
    if (IsModEnabled() && g_bIsZombie[client] && g_iZombieMaxHP[client] > 0)
    {
        maxHealth = g_iZombieMaxHP[client];
        return Plugin_Changed;
    }
    return Plugin_Continue;
}

public Action OnClientTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[VEC3_LEN], float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsModEnabled() || !g_bRoundActive)
    {
        return Plugin_Continue;
    }

    if (attacker < 1 || attacker > MaxClients || attacker == victim || !IsClientInGame(attacker))
    {
        return Plugin_Continue;
    }

    if (!g_bFirstInfectionDone)
    {
        damage = 0.0;
        return Plugin_Changed;
    }

    bool tauntKill = IsInstakillTaunt(damagecustom);

    // Survivor hitting a Zombie
    if (g_bIsZombie[victim] && !g_bIsZombie[attacker])
    {
        if (damagecustom == TF_CUSTOM_BACKSTAB && g_cvBackstabDamage.FloatValue > 0.0)
        {
            // Stock backstab = 2x current health as a crit; cap it so a stab is a big hit, not a kill
            // The Spy-cicle's own value (350 + freeze) lives in rlze_classes; this plugin owns every other knife
            damagetype &= ~DMG_CRIT;
            if (!IsSpycicle(weapon))
            {
                damage = g_cvBackstabDamage.FloatValue;
            }
            return Plugin_Changed;
        }

        // Survivor taunt kills keep their normal (high, usually 500) damage on Zombies, no instant kill
        return Plugin_Continue;
    }

    // Zombie taunt-killing a Survivor infects instantly
    if (tauntKill && g_cvTauntInstakill.BoolValue && g_bIsZombie[attacker] && !g_bIsZombie[victim]
        && TF2_GetClientTeam(victim) == TFTeam_Blue)
    {
        damage = 0.0;
        g_iInfectCustomKill = damagecustom;
        InfectPlayer(victim, attacker, false);
        g_iInfectCustomKill = 0;
        return Plugin_Handled;
    }

    if (!g_bIsZombie[attacker] || g_bIsZombie[victim] || TF2_GetClientTeam(victim) != TFTeam_Blue)
    {
        return Plugin_Continue;
    }

    if (TF2_IsPlayerInCondition(victim, TFCond_Ubercharged)
        || TF2_IsPlayerInCondition(victim, TFCond_UberchargedCanteen)
        || TF2_IsPlayerInCondition(victim, TFCond_UberchargedHidden)
        || TF2_IsPlayerInCondition(victim, TFCond_UberchargedOnTakeDamage)
        || TF2_IsPlayerInCondition(victim, TFCond_Bonked))
    {
        damage = 0.0;
        return Plugin_Handled;
    }

    int melee = GetPlayerWeaponSlot(attacker, TFWeaponSlot_Melee);
    if (melee <= MaxClients || !IsValidEntity(melee) || weapon != melee)
    {
        return Plugin_Continue;
    }

    // Otakutf style: a Zombie melee hit takes a share of the Survivor's max HP, and a hit
    // that would take them to 0 HP turns them. Most hits are a full share, so they turn at once;
    // Survivor Demomen and Spies have a defense (a smaller share), and Zombie Spies hit softer unless
    // they backstab. The share counts the class's base max HP (Demo 175 at 35% = 3 hits, Spy 125 at
    // 50% = 2 hits), so the agreed hit counts hold from normal health; overheal adds a hit at most.
    float share = GetZombieHitShare(attacker, victim, damagecustom);
    float hit = float(GetBaseMaxHP(victim)) * share;
    int health = GetClientHealth(victim);

    // A Survivor Spy with the Dead Ringer out feigns instead of turning (a backstab still turns them)
    if (damagecustom != TF_CUSTOM_BACKSTAB && TF2_GetPlayerClass(victim) == TFClass_Spy
        && HasEntProp(victim, Prop_Send, "m_bFeignDeathReady")
        && GetEntProp(victim, Prop_Send, "m_bFeignDeathReady") == 1)
    {
        damage = (hit < float(health - 1)) ? hit : float(health - 1);
        damagetype &= ~DMG_CRIT;
        return Plugin_Changed;
    }
    if (share >= 1.0 || RoundToCeil(hit) >= health)
    {
        damage = 0.0;
        g_iInfectCustomKill = damagecustom;
        InfectPlayer(victim, attacker, false);
        g_iInfectCustomKill = 0;
        return Plugin_Handled;
    }

    damage = hit;
    damagetype &= ~DMG_CRIT;
    int hitsLeft = RoundToCeil(float(health - RoundToCeil(hit)) / hit);
    PrintCenterText(victim, "Zombie hit! %d more like that and you turn.", (hitsLeft < 1) ? 1 : hitsLeft);
    return Plugin_Changed;
}

// Taunt kills that should kill outright. The Soldier Kamikaze (TF_CUSTOM_TAUNT_GRENADE) is left out on
// purpose: it only deals its normal damage.
bool IsSpycicle(int weapon)
{
    return weapon > MaxClients && IsValidEntity(weapon)
        && HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex")
        && GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex") == ITEM_SPYCICLE;
}

bool IsInstakillTaunt(int damagecustom)
{
    switch (damagecustom)
    {
        case TF_CUSTOM_TAUNT_HADOUKEN, TF_CUSTOM_TAUNT_HIGH_NOON, TF_CUSTOM_TAUNT_GRAND_SLAM,
             TF_CUSTOM_TAUNT_FENCING, TF_CUSTOM_TAUNT_ARROW_STAB, TF_CUSTOM_TAUNT_BARBARIAN_SWING,
             TF_CUSTOM_TAUNT_UBERSLICE, TF_CUSTOM_TAUNT_ENGINEER_SMASH, TF_CUSTOM_TAUNT_ENGINEER_ARM,
             TF_CUSTOM_TAUNT_ARMAGEDDON, TF_CUSTOM_TAUNT_ALLCLASS_GUITAR_RIFF, TF_CUSTOM_TAUNTATK_GASBLAST:
        {
            return true;
        }
    }
    return false;
}

float GetZombieHitShare(int attacker, int victim, int damagecustom)
{
    if (damagecustom == TF_CUSTOM_BACKSTAB)
    {
        return 1.0;
    }

    bool zombieSpy = TF2_GetPlayerClass(attacker) == TFClass_Spy;
    switch (TF2_GetPlayerClass(victim))
    {
        case TFClass_DemoMan:
        {
            return zombieSpy ? g_cvInfectShareZSpyDefense.FloatValue : g_cvInfectShareDemo.FloatValue;
        }
        case TFClass_Spy:
        {
            return zombieSpy ? g_cvInfectShareZSpyDefense.FloatValue : g_cvInfectShareSpy.FloatValue;
        }
    }
    return zombieSpy ? g_cvInfectShareZSpy.FloatValue : 1.0;
}

// TF2's overheal cap: 1.5x max health, rounded down to a multiple of 5 (Scout 185, Soldier 300, Heavy 450).
int GetBaseMaxHP(int client)
{
    int maxHealth = 0;
    int res = GetPlayerResourceEntity();
    if (res != -1 && HasEntProp(res, Prop_Send, "m_iMaxHealth"))
    {
        maxHealth = GetEntProp(res, Prop_Send, "m_iMaxHealth", _, client);
    }
    if (maxHealth <= 0)
    {
        maxHealth = GetEntProp(client, Prop_Data, "m_iMaxHealth");
    }
    return (maxHealth > 0) ? maxHealth : 1;
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int spawned = GetClientOfUserId(event.GetInt("userid"));
    if (spawned > 0)
    {
        g_flLastSpawnTime[spawned] = GetGameTime();
    }

    if (!IsModEnabled())
    {
        return;
    }

    RequestFrame(Frame_HandlePlayerSpawn, event.GetInt("userid"));
}

public void Frame_HandlePlayerSpawn(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }

    SetEntProp(client, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_PLAYER);
    if (!g_bIsZombie[client])
    {
        ClearZombieSoul(client);
    }

    // Waiting for players (TF2's map-start wait, or our free-roam): everyone plays on BLU
    if (IsBluOnlyPhase() && !g_bIsZombie[client])
    {
        g_bWasHumanAtOutbreak[client] = g_bSoloRound; // free-roam: count them as a Survivor of this round
        if (TF2_GetClientTeam(client) != TFTeam_Blue)
        {
            SwitchTeamAlive(client, TFTeam_Blue);
            TF2_RespawnPlayer(client);
            return;
        }
        if (!g_bRoundActive)
        {
            ApplyPlayerScale(client);
            return;
        }
        ResetHumanVitals(client);
        ApplyPlayerScale(client);
        return;
    }

    if (!g_bRoundActive)
    {
        ApplyPlayerScale(client);
        return;
    }

    if (g_bFirstInfectionDone)
    {
        if (g_bIsZombie[client] || !g_bWasHumanAtOutbreak[client] || TF2_GetClientTeam(client) != TFTeam_Blue)
        {
            if (!g_bIsZombie[client])
            {
                InfectPlayer(client, 0, false);
            }
            else
            {
                if (TF2_GetClientTeam(client) != TFTeam_Red)
                {
                    SwitchTeamAlive(client, TFTeam_Red);
                }
                RequestFrame(Frame_ApplyZombieLoadout, userid);
                ApplyPlayerScale(client);
                OpenClassChangeWindow(client);
            }
            return;
        }
    }
    else if (TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        SwitchTeamAlive(client, TFTeam_Blue);
        TF2_RespawnPlayer(client);
        return;
    }

    ResetHumanVitals(client);
    ApplyPlayerScale(client);
}

void ResetHumanVitals(int client)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    ClearZombieSoul(client);
    if (!IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }

    g_bIsZombie[client] = false;
    g_bIsAlpha[client] = false;
    g_iZombieMaxHP[client] = 0;

    TF2_RegeneratePlayer(client);
    SetEntityHealth(client, GetClassBaseMaxHealth(TF2_GetPlayerClass(client)));
}

int GetClassBaseMaxHealth(TFClassType playerClass)
{
    switch (playerClass)
    {
        case TFClass_Scout, TFClass_Engineer, TFClass_Sniper, TFClass_Spy:
        {
            return 125;
        }
        case TFClass_Soldier:
        {
            return 200;
        }
        case TFClass_Pyro, TFClass_DemoMan:
        {
            return 175;
        }
        case TFClass_Heavy:
        {
            return 300;
        }
        case TFClass_Medic:
        {
            return 150;
        }
    }
    return 125;
}

void ApplyPlayerScale(int client)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }

    char scaleStr[BUF_TINY];
    g_cvPlayerScale.GetString(scaleStr, sizeof(scaleStr));
    SetVariantString(scaleStr);
    AcceptEntityInput(client, "SetModelScale");
}

// Ported BSPs still carry spawn triggers that SetModelScale players to the porter's old 0.75. Shrink
// anyone the map made bigger than sm_rlze_player_scale back down. Never grows a player (a bigger hull
// mid-play could get them stuck), so a map that shrinks players further keeps its smaller size.
public Action Timer_PlayerScaleClamp(Handle timer)
{
    if (!IsModEnabled())
    {
        return Plugin_Continue;
    }

    float target = g_cvPlayerScale.FloatValue;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsPlayerAlive(i)
            && GetEntPropFloat(i, Prop_Send, "m_flModelScale") > target + 0.001)
        {
            ApplyPlayerScale(i);
        }
    }
    return Plugin_Continue;
}

public void Frame_ApplyPlayerScale(int userid)
{
    ApplyPlayerScale(GetClientOfUserId(userid));
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsModEnabled() || !g_bRoundActive)
    {
        return;
    }

    int userid = event.GetInt("userid");
    int victim = GetClientOfUserId(userid);
    if (victim <= 0 || !IsClientInGame(victim))
    {
        return;
    }

    bool adminSlain = g_bAdminSlain[victim];
    g_bAdminSlain[victim] = false;

    // Free-roam: a dead Survivor stays a Survivor. Once no Survivor is left alive the round
    // restarts, so the map resets like a normal round instead of carrying on where they died.
    if (g_bSoloRound && !g_bIsZombie[victim])
    {
        RequestFrame(Frame_CheckSoloWipe);
        return;
    }

    if (!g_bFirstInfectionDone)
    {
        CreateTimer(0.15, Timer_RespawnDuringSetup, userid, TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    if ((event.GetInt("death_flags") & TF_DEATHFLAG_DEADRINGER) != 0)
    {
        return;
    }

    // Stage already beaten: whoever dies now sits out until the next round
    if (g_bRespawnBlocked)
    {
        SitOutRestOfRound(victim);
        RequestFrame(Frame_CheckWinConditions);
        return;
    }

    if (!g_bIsZombie[victim])
    {
        g_bIsZombie[victim] = true;
        g_bWasHumanAtOutbreak[victim] = false;
        g_bIsAlpha[victim] = false;
        g_iLivesUsed[victim] = 0;
        g_iZombieMaxHP[victim] = g_cvZombieHP.IntValue;
        ChangeClientTeam(victim, view_as<int>(TFTeam_Red));
        FireInfectedForward(victim, 0, false);
        PrintToChat(victim, "%s You fell and joined the \x07FF4040Redline Horde\x07EBEBEB!", RLZE_CHAT_TAG);
    }
    else if (adminSlain)
    {
        // An admin slay (unstick, reset a fight...) costs no Zombie life and is never a map wipe
        PrintToChat(victim, "%s An admin slew you: \x0766CCFFno Zombie life used\x07EBEBEB.", RLZE_CHAT_TAG);
    }
    else
    {
        g_iLivesUsed[victim]++;
        int maxLives = IsZmMode() ? g_cvZmZombieLives.IntValue
            : (g_bIsAlpha[victim] ? g_cvAlphaLives.IntValue : g_cvZombieLives.IntValue);
        if (maxLives > 0 && g_iLivesUsed[victim] >= maxLives)
        {
            g_bOutOfLives[victim] = true;
            RequestFrame(Frame_MoveEliminatedZombieToSpec, userid);
            PrintToChat(victim, "%s \x07FF4040Out of Zombie lives (%d/%d)! \x07EBEBEBYou will return next round.", RLZE_CHAT_TAG, g_iLivesUsed[victim], maxLives);
        }

        // Killed by the map (finale nuke, kill pit...) rather than a player
        if (g_cvWorldWipeWin.BoolValue && IsMapHazardKill(event))
        {
            float now = GetGameTime();
            if (g_iWorldKillBurst == 0 || now - g_flWorldKillBurstLast > WORLD_WIPE_WINDOW)
            {
                g_flWorldKillBurstStart = now;
                g_iWorldKillBurst = 0;
            }
            g_flWorldKillBurstLast = now;
            g_iWorldKillBurst++;
            RequestFrame(Frame_CheckZombieWipe);
        }
    }

    RequestFrame(Frame_CheckWinConditions);
}

// A death caused by the map. TF2 credits a map kill (nuke, kill pit) to the last Survivor who hurt the
// Zombie in the seconds before, so the "attacker" alone is not enough: in a finale defense nearly every
// nuked Zombie was just shot, and none of those deaths counted toward the wipe. The thing that dealt the
// killing damage (trigger_hurt, point_hurt, env_explosion, the world...) tells it apart.
bool IsMapHazardKill(Event event)
{
    int killer = GetClientOfUserId(event.GetInt("attacker"));
    if (killer == 0)
    {
        return true;
    }

    int inflictor = event.GetInt("inflictor_entindex");
    if (inflictor == 0)
    {
        return true;   // worldspawn
    }
    if (inflictor <= MaxClients || !IsValidEntity(inflictor))
    {
        return false;  // a player's own hit, or unknown: not the map
    }

    char cls[BUF_MED];
    GetEntityClassname(inflictor, cls, sizeof(cls));
    // Players' weapons, projectiles and buildings are tf_* / obj_*; everything else is map-made
    return (StrContains(cls, "tf_", false) != 0 && StrContains(cls, "obj_", false) != 0
        && !StrEqual(cls, "entityflame", false));
}

// CS:S ZE rule: if every Zombie is dead at the same moment (the finale nuke), the Survivors win, even if
// those Zombies still have lives left to respawn with.
public void Frame_CheckZombieWipe()
{
    if (!g_bRoundActive || !g_bFirstInfectionDone)
    {
        return;
    }

    int aliveHumans = 0;
    int aliveZombies = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i))
        {
            continue;
        }
        TFTeam team = TF2_GetClientTeam(i);
        if (team == TFTeam_Blue)
        {
            aliveHumans++;
        }
        else if (team == TFTeam_Red && g_flLastSpawnTime[i] < g_flWorldKillBurstStart)
        {
            // A Zombie that already respawned during the nuke didn't survive it: TF2 respawns can be
            // quicker than a map's nuke takes to kill everyone, which left the round running.
            aliveZombies++;
        }
    }

    // A wipe is the map killing the horde together (a nuke): at least 2 Zombies (1 if only 1 is in
    // play), and at least half of the Zombies still in play, within WORLD_WIPE_WINDOW seconds. One Zombie falling into a kill pit
    // while the rest wait on respawn timers is not a wipe.
    int activeZombies = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && TF2_GetClientTeam(i) == TFTeam_Red && !g_bOutOfLives[i])
        {
            activeZombies++;
        }
    }
    bool burstRecent = (GetGameTime() - g_flWorldKillBurstLast) <= WORLD_WIPE_WINDOW;
    // With a single Zombie in play (small servers) one map kill is the whole horde, as in CS:S
    int minBurst = (activeZombies < 2) ? 1 : 2;
    bool massKill = burstRecent && g_iWorldKillBurst >= minBurst && (g_iWorldKillBurst * 2) >= activeZombies;

    if (aliveZombies == 0 && aliveHumans > 0 && massKill)
    {
        PrintToChatAll("%s \x0766CCFFEvery Zombie was wiped out! Survivors win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Blue, "map wiped every Zombie (nuke)");
    }
}

public Action Timer_RespawnDuringSetup(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || IsPlayerAlive(client) || !g_bRoundActive)
    {
        return Plugin_Stop;
    }

    if (g_bFirstInfectionDone)
    {
        if (!g_bIsZombie[client])
        {
            InfectPlayer(client, 0, false);
        }
        else
        {
            ChangeClientTeam(client, view_as<int>(TFTeam_Red));
            TF2_RespawnPlayer(client);
        }
        return Plugin_Stop;
    }

    if (TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        ChangeClientTeam(client, view_as<int>(TFTeam_Blue));
    }
    ClearZombieSoul(client);
    g_bIsZombie[client] = false;
    g_iZombieMaxHP[client] = 0;
    TF2_RespawnPlayer(client);
    return Plugin_Stop;
}

void SitOutRestOfRound(int client)
{
    g_bOutOfLives[client] = true;
    RequestFrame(Frame_MoveEliminatedZombieToSpec, GetClientUserId(client));
    PrintToChat(client, "%s \x0766CCFFThe stage is cleared: \x07EBEBEBno respawns until the next round.", RLZE_CHAT_TAG);
}

// The stage-clear win normally ends the round within seconds. If it somehow doesn't (the map undid it,
// the win entity failed...), end it here so a round with no respawns can never run on with nobody left.
public Action Timer_StageClearedEndRound(Handle timer)
{
    if (g_bRespawnBlocked && g_bRoundActive && g_bFirstInfectionDone
        && GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        ForceTeamWin(TFTeam_Blue, "stage cleared, round did not end on its own");
    }
    return Plugin_Stop;
}

public int Native_BlockRespawnsStageCleared(Handle plugin, int numParams)
{
    if (!IsModEnabled() || !g_bRoundActive || !g_bFirstInfectionDone || g_bRespawnBlocked)
    {
        return 0;
    }

    g_bRespawnBlocked = true;
    LogMessage("Stage cleared: respawns blocked for the rest of the round.");

    // Players already dead and waiting to respawn sit out too
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsPlayerAlive(i) && !g_bOutOfLives[i]
            && (TF2_GetClientTeam(i) == TFTeam_Red || TF2_GetClientTeam(i) == TFTeam_Blue))
        {
            SitOutRestOfRound(i);
        }
    }

    CreateTimer(STAGE_CLEAR_END_DELAY, Timer_StageClearedEndRound, _, TIMER_FLAG_NO_MAPCHANGE);
    RequestFrame(Frame_CheckWinConditions);
    return 0;
}

public void Frame_MoveEliminatedZombieToSpec(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client > 0 && IsClientInGame(client) && g_bOutOfLives[client] && g_bRoundActive)
    {
        ChangeClientTeam(client, view_as<int>(TFTeam_Spectator));
    }
}

// TF2's own "Waiting for players" at map start, or our free-roam round (too few players at the outbreak)
bool IsBluOnlyPhase()
{
    if (!IsModEnabled())
    {
        return false;
    }
    return GameRules_GetProp("m_bInWaitingForPlayers") == 1 || (g_bRoundActive && g_bSoloRound);
}

#define SOLO_WIPE_RESTART_DELAY 3

// mp_restartround restarts only the round; mp_restartgame also resets team scores and the round count,
// so it is only the fallback for a game build without the first (rlze_admin's !restartround does the same).
void RestartRoundIn(int seconds)
{
    if (FindConVar("mp_restartround") != null)
    {
        ServerCommand("mp_restartround %d", seconds);
    }
    else
    {
        ServerCommand("mp_restartgame %d", seconds);
    }
}

// A player moved to BLU by our jointeam handler skips TF2's own handler, which is what opens the
// class menu: open it for anyone who has no class yet.
void ShowBlueClassMenuIfNeeded(int client)
{
    if (TF2_GetPlayerClass(client) == TFClass_Unknown && !IsFakeClient(client))
    {
        ShowVGUIPanel(client, "class_blue");
    }
}

public void Frame_CheckSoloWipe()
{
    if (!g_bRoundActive || !g_bSoloRound || g_bSoloRestarting)
    {
        return;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsPlayerAlive(i) && !g_bIsZombie[i] && TF2_GetClientTeam(i) == TFTeam_Blue)
        {
            return;
        }
    }

    g_bSoloRestarting = true;
    PrintToChatAll("%s \x0766CCFFNo Survivor left. \x07EBEBEBThe round restarts in %d seconds.", RLZE_CHAT_TAG, SOLO_WIPE_RESTART_DELAY);
    LogMessage("Free-roam round: no Survivor alive, restarting the round.");
    RestartRoundIn(SOLO_WIPE_RESTART_DELAY);
}

public Action Command_JoinTeam(int client, const char[] command, int argc)
{
    if (!IsModEnabled() || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    char arg[BUF_SMALL];
    if (argc >= 1)
    {
        GetCmdArg(1, arg, sizeof(arg));
    }

    // Waiting for players: any team pick (RED, BLU, Random) puts the player on BLU
    if (IsBluOnlyPhase() && !g_bIsZombie[client] && !StrEqual(arg, "spectate", false))
    {
        if (TF2_GetClientTeam(client) != TFTeam_Blue)
        {
            ChangeClientTeam(client, view_as<int>(TFTeam_Blue));
            if (g_bRoundActive)
            {
                g_bWasHumanAtOutbreak[client] = true;
                TF2_RespawnPlayer(client);
            }
        }
        ShowBlueClassMenuIfNeeded(client);
        return Plugin_Handled;
    }

    if (!g_bRoundActive)
    {
        return Plugin_Continue;
    }

    if (StrEqual(arg, "spectate", false))
    {
        if (IsZombieLeaveBlocked(client))
        {
            PrintToChat(client, "%s \x07FF4040%s can't switch to spectator during the round.", RLZE_CHAT_TAG,
                g_bIsAlpha[client] ? "Alpha Zombies" : "Zombies");
            return Plugin_Handled;
        }
        QueueZombieReplacement(client);
        return Plugin_Continue;
    }

    TFTeam current = TF2_GetClientTeam(client);
    if (!g_bFirstInfectionDone)
    {
        if (current != TFTeam_Blue)
        {
            ChangeClientTeam(client, view_as<int>(TFTeam_Blue));
            TF2_RespawnPlayer(client);
        }
        ShowBlueClassMenuIfNeeded(client);
        return Plugin_Handled;
    }

    if (g_bOutOfLives[client])
    {
        PrintToChat(client, "%s You are out of lives until next round.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    // A living Survivor who opens the team menu (even picking BLU again, or Random) stays a Survivor:
    // only dead, spectating or newly joined players join the horde from here
    if (current == TFTeam_Blue && IsPlayerAlive(client) && !g_bIsZombie[client])
    {
        return Plugin_Handled;
    }

    // An existing Zombie keeps its Alpha status and HP (jointeam must not shed the Alpha suicide block)
    bool wasZombieBefore = g_bIsZombie[client];
    if (!wasZombieBefore)
    {
        g_bIsZombie[client] = true;
        g_bIsAlpha[client] = false;
        g_iZombieMaxHP[client] = g_cvZombieHP.IntValue;
        FireInfectedForward(client, 0, false);
    }
    if (current != TFTeam_Red)
    {
        ChangeClientTeam(client, view_as<int>(TFTeam_Red));
        TF2_RespawnPlayer(client);
    }
    return Plugin_Handled;
}

// skipClient: a player who is leaving this frame and must not be counted (0 = none).
public void Frame_CheckWinConditions(int skipClient)
{
    if (!g_bRoundActive || !g_bFirstInfectionDone || !IsModEnabled())
    {
        return;
    }

    int aliveHumans = 0;
    int activeZombies = 0;
    int players = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == skipClient || !IsClientInGame(i) || IsClientSourceTV(i) || IsClientReplay(i))
        {
            continue;
        }
        TFTeam team = TF2_GetClientTeam(i);
        if (team == TFTeam_Blue && IsPlayerAlive(i))
        {
            aliveHumans++;
        }
        else if (team == TFTeam_Red && !g_bOutOfLives[i])
        {
            activeZombies++;
        }
        if (team == TFTeam_Red || team == TFTeam_Blue || g_bOutOfLives[i])
        {
            players++;
        }
    }

    // Nobody left playing at all: let the map run on, the next player's join restarts things
    if (players == 0)
    {
        return;
    }

    // Free-roam round: no team wins; a 2nd player on a team restarts it for a real outbreak
    if (g_bSoloRound)
    {
        if (players >= g_cvMinPlayers.IntValue && !g_bSoloRestarting)
        {
            g_bSoloRestarting = true;
            PrintToChatAll("%s \x0766CCFFEnough players are here! \x07EBEBEBThe round restarts in %d seconds.", RLZE_CHAT_TAG, SOLO_RESTART_DELAY);
            LogMessage("Free-roam round: %d players now, restarting the round.", players);
            RestartRoundIn(SOLO_RESTART_DELAY);
        }
        return;
    }

    // No Survivor alive (killed, suicided, left or went spectator): Zombies win, even if every
    // Zombie has left too.
    if (aliveHumans == 0)
    {
        PrintToChatAll("%s \x07FF4040All Survivors have fallen! Zombies win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Red, "no Survivor alive");
    }
    else if (activeZombies == 0)
    {
        PrintToChatAll("%s \x0766CCFFThe Zombie Horde was eliminated! Survivors win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Blue, "no Zombie left in play");
    }
    else
    {
        TryLastHumanBuff(aliveHumans, activeZombies);
    }
}

// Safety net for anything that empties a team without an event we act on.
public Action Timer_WinConditionWatchdog(Handle timer)
{
    if (g_bRoundActive && g_bFirstInfectionDone && IsModEnabled()
        && GameRules_GetRoundState() == RoundState_RoundRunning)
    {
        Frame_CheckWinConditions(0);
    }
    return Plugin_Continue;
}

void SpawnOrUpdateRoundTimer(int seconds)
{
    int timerEnt = EntRefToEntIndex(g_iRoundTimerRef);
    if (timerEnt == INVALID_ENT_REFERENCE || !IsValidEntity(timerEnt))
    {
        g_iRoundTimerRef = INVALID_ENT_REFERENCE;
        timerEnt = FindEntityByClassname(-1, "team_round_timer");
        if (timerEnt != -1)
        {
            g_iRoundTimerRef = EntIndexToEntRef(timerEnt);
        }
    }

    if (timerEnt == -1)
    {
        timerEnt = CreateEntityByName("team_round_timer");
        if (timerEnt == -1)
        {
            return;
        }

        char lenStr[BUF_TINY];
        IntToString(seconds, lenStr, sizeof(lenStr));
        DispatchKeyValue(timerEnt, "timer_length", lenStr);
        DispatchKeyValue(timerEnt, "max_length", lenStr);
        DispatchKeyValue(timerEnt, "start_paused", "0");
        DispatchKeyValue(timerEnt, "setup_length", "0");
        DispatchKeyValue(timerEnt, "reset_time", "1");
        DispatchKeyValue(timerEnt, "auto_countdown", "1");
        DispatchSpawn(timerEnt);
        ActivateEntity(timerEnt);
        g_iRoundTimerRef = EntIndexToEntRef(timerEnt);
    }

    if (g_iHookedTimerRef != g_iRoundTimerRef)
    {
        HookSingleEntityOutput(timerEnt, "OnFinished", OnRoundTimerFinished, false);
        g_iHookedTimerRef = g_iRoundTimerRef;
    }

    SetVariantInt(seconds);
    AcceptEntityInput(timerEnt, "SetMaxTime");
    SetVariantInt(seconds);
    AcceptEntityInput(timerEnt, "SetTime");
    SetVariantInt(1);
    AcceptEntityInput(timerEnt, "ShowInHUD");
    AcceptEntityInput(timerEnt, "Resume");
}

public void OnRoundTimerFinished(const char[] output, int caller, int activator, float delay)
{
    if (!g_bRoundActive)
    {
        return;
    }
    if (IsZmMode())
    {
        PrintToChatAll("%s \x0766CCFFThe Survivors held out until the end! Survivors win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Blue, "round timer ran out (ZM)");
    }
    else
    {
        PrintToChatAll("%s \x07FF4040Round time expired! Zombies win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Red, "round timer ran out");
    }
}

void ForceTeamWin(TFTeam team, const char[] reason)
{
    if (!g_bRoundActive)
    {
        return;
    }
    g_bRoundActive = false;

    char mapName[PLATFORM_MAX_PATH];
    GetCurrentMap(mapName, sizeof(mapName));
    LogMessage("Round end on %s: %s win (%s).", mapName, (team == TFTeam_Red) ? "Zombies" : "Survivors", reason);

    g_bAwaitingRoundEnd = true;
    g_tPendingWinTeam = team;
    FireRoundWin(team, false);

    // If the win didn't take, the round would run on with every Redline check switched off (deaths
    // no longer infect, nothing can end it): look again shortly and retry.
    CreateTimer(1.5, Timer_VerifyRoundWin, 1, TIMER_FLAG_NO_MAPCHANGE);
}

// Always our own entity with force_map_reset: a map's own game_round_win may be set not to reset
// the map, and then the next round starts with last round's map state (used items, opened doors...).
// useMapEntity: retry through one of the map's own game_round_win entities instead.
void FireRoundWin(TFTeam team, bool useMapEntity)
{
    int winEnt = -1;
    if (useMapEntity)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, "game_round_win")) != -1)
        {
            if (EntIndexToEntRef(ent) != g_iRoundWinRef)
            {
                winEnt = ent;
                break;
            }
        }
        if (winEnt != -1)
        {
            DispatchKeyValue(winEnt, "force_map_reset", "1");
        }
    }

    if (winEnt == -1)
    {
        winEnt = EntRefToEntIndex(g_iRoundWinRef);
        if (useMapEntity && winEnt != INVALID_ENT_REFERENCE && IsValidEntity(winEnt))
        {
            // Retry with a fresh entity rather than one that already failed once
            AcceptEntityInput(winEnt, "Kill");
            winEnt = INVALID_ENT_REFERENCE;
        }
        if (winEnt == INVALID_ENT_REFERENCE || !IsValidEntity(winEnt))
        {
            winEnt = CreateEntityByName("game_round_win");
            if (winEnt == -1)
            {
                LogError("Could not create game_round_win.");
                return;
            }
            DispatchKeyValue(winEnt, "targetname", "rlze_round_win");
            DispatchKeyValue(winEnt, "force_map_reset", "1");
            DispatchSpawn(winEnt);
            ActivateEntity(winEnt);
            g_iRoundWinRef = EntIndexToEntRef(winEnt);
        }
    }

    SetVariantInt(view_as<int>(team));
    AcceptEntityInput(winEnt, "SetTeam");
    AcceptEntityInput(winEnt, "RoundWin");
}

public Action Timer_VerifyRoundWin(Handle timer, int attempt)
{
    if (!g_bAwaitingRoundEnd)
    {
        return Plugin_Stop; // the round ended (or a new one started)
    }

    RoundState state = GameRules_GetRoundState();
    if (state != RoundState_RoundRunning && state != RoundState_Stalemate)
    {
        g_bAwaitingRoundEnd = false;
        return Plugin_Stop; // ended, we just missed the event
    }

    char mapName[PLATFORM_MAX_PATH];
    GetCurrentMap(mapName, sizeof(mapName));

    if (attempt == 1)
    {
        LogError("Round win did not take on %s (round state %d): retrying through the map's game_round_win.", mapName, view_as<int>(state));
        FireRoundWin(g_tPendingWinTeam, true);
        CreateTimer(1.5, Timer_VerifyRoundWin, 2, TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    // Last resort: no win screen, but the round restarts instead of running on half-dead
    LogError("Round win still did not take on %s (round state %d): restarting the round.", mapName, view_as<int>(state));
    PrintToChatAll("%s The round could not end normally, restarting it.", RLZE_CHAT_TAG);
    g_bAwaitingRoundEnd = false;
    RestartRoundIn(1);
    return Plugin_Stop;
}

void SwitchTeamAlive(int client, TFTeam team)
{
    int lifeState = GetEntProp(client, Prop_Send, "m_lifeState");
    SetEntProp(client, Prop_Send, "m_lifeState", 2);
    ChangeClientTeam(client, view_as<int>(team));
    SetEntProp(client, Prop_Send, "m_lifeState", lifeState);
}

void SendInfectionFade(int client)
{
    Handle msg = StartMessageOne("Fade", client);
    if (msg != null)
    {
        BfWrite bf = UserMessageToBfWrite(msg);
        bf.WriteShort(400);
        bf.WriteShort(150);
        bf.WriteShort(0x0001);
        bf.WriteByte(255);
        bf.WriteByte(50);
        bf.WriteByte(50);
        bf.WriteByte(90);
        EndMessage();
    }
}

public Action AdminCmd_ForceInfect(int client, int args)
{
    if (!IsModEnabled())
    {
        ReplyToCommand(client, "[Redline] Redline ZE is disabled on this map.");
        return Plugin_Handled;
    }

    if (args < 1)
    {
        ReplyToCommand(client, "[Redline] Usage: sm_rlze_infect <#userid|name> [alpha 0/1]");
        return Plugin_Handled;
    }

    char targetArg[BUF_MED];
    GetCmdArg(1, targetArg, sizeof(targetArg));

    bool alpha = true;
    if (args >= 2)
    {
        char alphaArg[BUF_TINY];
        GetCmdArg(2, alphaArg, sizeof(alphaArg));
        alpha = (StringToInt(alphaArg) != 0);
    }

    // Forcing the round flags here used to cancel the Alpha wave when run during setup
    if (!g_bRoundActive || !g_bFirstInfectionDone)
    {
        ReplyToCommand(client, "[Redline] Wait for the outbreak: infecting only works once the round's Alpha Zombies are out.");
        return Plugin_Handled;
    }

    // Admin immunity applies: a lower admin can't infect a higher one
    int target = FindTarget(client, targetArg, false, true);
    if (target == -1)
    {
        return Plugin_Handled;
    }

    InfectPlayer(target, client, alpha, GetClientCount(true));
    return Plugin_Handled;
}

public int Native_IsEnabled(Handle plugin, int numParams)
{
    return IsModEnabled();
}

public int Native_IsPlayerZombie(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    return (client >= 1 && client <= MaxClients && g_bIsZombie[client]);
}

public int Native_IsAlphaZombie(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    return (client >= 1 && client <= MaxClients && g_bIsAlpha[client]);
}

public int Native_IsRoundActive(Handle plugin, int numParams)
{
    return g_bRoundActive;
}

public int Native_SetRoundTime(Handle plugin, int numParams)
{
    if (!IsModEnabled())
    {
        return 0;
    }

    int secs = GetNativeCell(1);
    if (secs < 30)
    {
        secs = 30;
    }
    g_iMapRoundTime = secs;
    if (g_bRoundActive)
    {
        SpawnOrUpdateRoundTimer(secs);
    }
    return 0;
}

public int Native_InfectClient(Handle plugin, int numParams)
{
    if (!IsModEnabled())
    {
        return 0;
    }

    int victim = GetNativeCell(1);
    int attacker = GetNativeCell(2);
    bool alpha = view_as<bool>(GetNativeCell(3));
    if (victim >= 1 && victim <= MaxClients && IsClientInGame(victim))
    {
        InfectPlayer(victim, attacker, alpha);
    }
    return 0;
}

// ========================================================================
// Admin natives (used by rlze_admin). Each one goes through the same paths the round engine uses, so
// lives, Alpha status, the win checks and the round-end watchdog stay consistent.
// ========================================================================

public int Native_HasOutbreakStarted(Handle plugin, int numParams)
{
    return (IsModEnabled() && g_bRoundActive && g_bFirstInfectionDone);
}

public int Native_ForceRoundWin(Handle plugin, int numParams)
{
    TFTeam team = view_as<TFTeam>(GetNativeCell(1));
    if (!IsModEnabled() || !g_bRoundActive || (team != TFTeam_Red && team != TFTeam_Blue)
        || GameRules_GetRoundState() != RoundState_RoundRunning)
    {
        return false;
    }

    char reason[BUF_LARGE];
    GetNativeString(2, reason, sizeof(reason));
    ForceTeamWin(team, reason);
    return true;
}

public int Native_AdminSlay(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return false;
    }

    g_bAdminSlain[client] = true;
    ForcePlayerSuicide(client);
    g_bAdminSlain[client] = false; // player_death already ran (or the slay didn't take)
    return !IsPlayerAlive(client);
}

public int Native_RespawnPlayer(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!IsModEnabled() || client < 1 || client > MaxClients || !IsClientInGame(client) || IsPlayerAlive(client))
    {
        return false;
    }

    // Players who chose spectator stay there; Zombies moved there for running out of lives come back
    TFTeam team = TF2_GetClientTeam(client);
    if (team != TFTeam_Red && team != TFTeam_Blue && !g_bOutOfLives[client])
    {
        return false;
    }

    if (!g_bRoundActive)
    {
        TF2_RespawnPlayer(client);
        return true;
    }

    if (!g_bFirstInfectionDone)
    {
        if (team != TFTeam_Blue)
        {
            ChangeClientTeam(client, view_as<int>(TFTeam_Blue));
        }
        ClearZombieSoul(client);
        g_bIsZombie[client] = false;
        g_iZombieMaxHP[client] = 0;
        TF2_RespawnPlayer(client);
        return true;
    }

    // After the outbreak everyone respawns as a Zombie. An out-of-lives Zombie gets one more life:
    // lives used stay as they were, so the next death puts them out again.
    g_bOutOfLives[client] = false;
    if (!g_bIsZombie[client])
    {
        InfectPlayer(client, 0, false);
    }
    else
    {
        ChangeClientTeam(client, view_as<int>(TFTeam_Red));
        TF2_RespawnPlayer(client);
    }
    return true;
}

public int Native_MakeHuman(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (!IsModEnabled() || client < 1 || client > MaxClients || !IsClientInGame(client))
    {
        return false;
    }

    TFTeam team = TF2_GetClientTeam(client);
    if (team != TFTeam_Red && team != TFTeam_Blue && !g_bOutOfLives[client])
    {
        return false;
    }

    bool wasAlive = (team == TFTeam_Red || team == TFTeam_Blue) && IsPlayerAlive(client);
    float savedPos[VEC3_LEN];
    float savedAng[VEC3_LEN];
    if (wasAlive)
    {
        GetClientAbsOrigin(client, savedPos);
        GetClientEyeAngles(client, savedAng);
    }

    ResetClientState(client);
    g_bWasHumanAtOutbreak[client] = true; // the spawn handler keeps them a Survivor after the outbreak

    if (team != TFTeam_Blue)
    {
        if (wasAlive)
        {
            SwitchTeamAlive(client, TFTeam_Blue);
        }
        else
        {
            ChangeClientTeam(client, view_as<int>(TFTeam_Blue));
        }
    }

    // A fresh spawn gives back the Survivor loadout and HP; a living player stays where they stood
    TF2_RespawnPlayer(client);
    if (wasAlive)
    {
        TeleportEntity(client, savedPos, savedAng, view_as<float>({0.0, 0.0, 0.0}));
    }

    if (g_bRoundActive && g_bFirstInfectionDone)
    {
        RequestFrame(Frame_CheckWinConditions); // the last Zombie turned back ends the round
    }
    return true;
}

int GetRoundTimerEntity()
{
    int timerEnt = EntRefToEntIndex(g_iRoundTimerRef);
    return (timerEnt != INVALID_ENT_REFERENCE && IsValidEntity(timerEnt)) ? timerEnt : -1;
}

public int Native_GetRoundTimeLeft(Handle plugin, int numParams)
{
    int timerEnt = GetRoundTimerEntity();
    if (!IsModEnabled() || !g_bRoundActive || timerEnt == -1)
    {
        return -1;
    }

    float left;
    if (GetEntProp(timerEnt, Prop_Send, "m_bTimerPaused"))
    {
        left = GetEntPropFloat(timerEnt, Prop_Send, "m_flTimeRemaining");
    }
    else
    {
        left = GetEntPropFloat(timerEnt, Prop_Send, "m_flTimerEndTime") - GetGameTime();
    }
    return (left > 0.0) ? RoundToCeil(left) : 0;
}

// This round only: unlike RLZE_SetRoundTime (the map's roundtime_new) the next round starts with the
// map's normal round time again.
public int Native_SetRoundTimeLeft(Handle plugin, int numParams)
{
    if (!IsModEnabled() || !g_bRoundActive)
    {
        return false;
    }

    int secs = GetNativeCell(1);
    if (secs < 10)
    {
        secs = 10;
    }
    SpawnOrUpdateRoundTimer(secs);
    return true;
}
