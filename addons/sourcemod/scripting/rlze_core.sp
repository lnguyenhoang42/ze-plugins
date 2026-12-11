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
    version     = "1.3.9",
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
ConVar g_cvBlockZombieSuicide;
ConVar g_cvAlphaReplace;
ConVar g_cvLastHuman;
ConVar g_cvLastHumanHP;
ConVar g_cvLastHumanUber;
ConVar g_cvInfectStun;
ConVar g_cvAlphaSpawnStun;
ConVar g_cvStripSpawnRooms;

bool g_bLastHumanDone;

// World-kill burst tracking for the "every Zombie wiped at once" rule (finale nukes)
#define WORLD_WIPE_WINDOW 1.5
float g_flWorldKillBurstStart;
int   g_iWorldKillBurst;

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

bool IsModEnabled()
{
    return g_cvEnabled != null && g_cvZeMapsOnly != null
        && g_cvEnabled.BoolValue
        && (!g_cvZeMapsOnly.BoolValue || g_bIsZeMap);
}

void UpdateMapEligibility()
{
    char mapName[PLATFORM_MAX_PATH];
    GetCurrentMap(mapName, sizeof(mapName));
    g_bIsZeMap = StrContains(mapName, "ze_", false) == 0
        || StrContains(mapName, "/ze_", false) != -1;
}

bool g_bIsZombie[MAXPLAYERS + 1];
bool g_bIsAlpha[MAXPLAYERS + 1];
bool g_bWasAlphaLastRound[MAXPLAYERS + 1];
bool g_bOutOfLives[MAXPLAYERS + 1];
int  g_iLivesUsed[MAXPLAYERS + 1];
int  g_iZombieMaxHP[MAXPLAYERS + 1];
bool g_bWasHumanAtOutbreak[MAXPLAYERS + 1];

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;
    CreateNative("RLZE_IsEnabled", Native_IsEnabled);
    CreateNative("RLZE_IsPlayerZombie", Native_IsPlayerZombie);
    CreateNative("RLZE_IsAlphaZombie", Native_IsAlphaZombie);
    CreateNative("RLZE_IsRoundActive", Native_IsRoundActive);
    CreateNative("RLZE_SetRoundTime", Native_SetRoundTime);
    CreateNative("RLZE_InfectClient", Native_InfectClient);

    g_fwdFirstInfection = new GlobalForward("RLZE_OnFirstInfection", ET_Ignore);
    g_fwdPlayerInfected = new GlobalForward("RLZE_OnPlayerInfected", ET_Ignore, Param_Cell, Param_Cell, Param_Cell);

    RegPluginLibrary("redline_ze");
    return APLRes_Success;
}

public void OnPluginStart()
{
    g_cvEnabled          = CreateConVar("sm_rlze_enabled", "1", "Enable Redline: Zombie Escape core.", _, true, 0.0, true, 1.0);
    g_cvZeMapsOnly       = CreateConVar("sm_rlze_ze_maps_only", "1", "Only activate Redline ZE on maps with a ze_ prefix.", _, true, 0.0, true, 1.0);
    g_cvSetupTime        = CreateConVar("sm_rlze_setup_time", "9", "Seconds before Alpha Zombies are infected.", _, true, 3.0, true, 30.0);
    g_cvInfectRatio      = CreateConVar("sm_rlze_infect_ratio", "0.15", "Ratio of Humans chosen as Alpha Zombies (~15%).", _, true, 0.05, true, 0.50);
    g_cvAlphaHP          = CreateConVar("sm_rlze_alpha_hp", "15000", "Base HP for Alpha Zombies.", _, true, 1000.0, true, 50000.0);
    g_cvZombieHP         = CreateConVar("sm_rlze_zombie_hp", "9000", "Base HP for Regular Zombies.", _, true, 500.0, true, 50000.0);
    g_cvAlphaLives       = CreateConVar("sm_rlze_alpha_lives", "4", "Max lives per round for Alpha Zombies (0 = infinite).", _, true, 0.0, true, 20.0);
    g_cvZombieLives      = CreateConVar("sm_rlze_zombie_lives", "3", "Max lives per round for Regular Zombies (0 = infinite).", _, true, 0.0, true, 20.0);
    g_cvDefaultRoundTime = CreateConVar("sm_rlze_default_roundtime", "900", "Fallback round time in seconds if map omits roundtime_new.", _, true, 60.0, true, 7200.0);
    g_cvPlayerScale       = CreateConVar("sm_rlze_player_scale", "0.78", "Uniform player model and collision-hull scale.", _, true, 0.5, true, 1.0);
    g_cvBackstabDamage    = CreateConVar("sm_rlze_backstab_damage", "600", "Damage a Survivor Spy backstab deals to a Zombie (0 = stock instant kill).", _, true, 0.0, true, 50000.0);
    g_cvTauntInstakill    = CreateConVar("sm_rlze_taunt_instakill", "1", "Zombie taunt kills infect Survivors instantly (Survivor taunts on Zombies keep normal damage; Kamikaze excluded).", _, true, 0.0, true, 1.0);
    g_cvWorldWipeWin      = CreateConVar("sm_rlze_world_wipe_win", "1", "Survivors win when every Zombie is dead at once after a map hazard kill (e.g. the finale nuke).", _, true, 0.0, true, 1.0);
    g_cvZombieHeavyFood   = CreateConVar("sm_rlze_zombie_heavy_food", "1", "Zombie Heavies keep their lunchbox secondary (Sandvich, Dalokohs, Steak...).", _, true, 0.0, true, 1.0);

    g_cvBlockZombieSuicide = CreateConVar("sm_rlze_block_zombie_suicide", "1", "After the outbreak, block kill / explode / spectate for Zombies (0 = off, 1 = Alpha Zombies only, 2 = all Zombies).", _, true, 0.0, true, 2.0);
    g_cvAlphaReplace      = CreateConVar("sm_rlze_alpha_replace", "1", "If the last Zombie leaves (disconnect / spectate) a random Survivor becomes a new Alpha instead of handing the Survivors the round.", _, true, 0.0, true, 1.0);

    g_cvLastHuman         = CreateConVar("sm_rlze_lasthuman", "1", "Buff the last Survivor standing (bonus HP, mini-crits, short uber).", _, true, 0.0, true, 1.0);
    g_cvLastHumanHP       = CreateConVar("sm_rlze_lasthuman_hp", "585", "Bonus (overheal) HP given to the last Survivor.", _, true, 0.0, true, 5000.0);
    g_cvLastHumanUber     = CreateConVar("sm_rlze_lasthuman_uber", "2.0", "Seconds of uber given to the last Survivor (0 = none).", _, true, 0.0, true, 10.0);
    g_cvInfectStun        = CreateConVar("sm_rlze_infect_stun", "3.0", "Seconds a Survivor infected in place is stunned (can't move or attack) after turning (0 = off).", _, true, 0.0, true, 10.0);
    g_cvAlphaSpawnStun    = CreateConVar("sm_rlze_alpha_spawn_stun", "3.0", "Seconds Alpha Zombies are stunned and ubered after spawning, giving Survivors a head start (0 = off).", _, true, 0.0, true, 20.0);
    g_cvStripSpawnRooms   = CreateConVar("sm_rlze_strip_spawnrooms", "1", "At the outbreak, remove BLU respawn rooms / visualizers and disable every resupply cabinet so Survivors can't hide or refill.", _, true, 0.0, true, 1.0);

    AutoExecConfig(true, "redline_ze_core");
    UpdateMapEligibility();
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
    g_hSetupTimer = null; // TIMER_FLAG_NO_MAPCHANGE timers are already gone
    g_hRoundZombieState.Clear();
    g_iWorldKillBurst = 0;
    g_bRoundActive = false;
    g_bFirstInfectionDone = false;
    g_iMapRoundTime = 0;
    g_iRoundTimerRef = INVALID_ENT_REFERENCE;
    g_iHookedTimerRef = INVALID_ENT_REFERENCE;

    PrecacheSound("vo/nemesis.mp3", true);
    PrecacheSound(SND_LAST_HUMAN, true);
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
        RequestFrame(Frame_CheckWinConditions);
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
    if (event.GetBool("disconnect") || event.GetInt("team") != view_as<int>(TFTeam_Spectator))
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
    g_bIsZombie[client] = false;
    g_bIsAlpha[client] = false;
    g_bOutOfLives[client] = false;
    g_iLivesUsed[client] = 0;
    g_iZombieMaxHP[client] = 0;
    g_bWasHumanAtOutbreak[client] = false;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsModEnabled() || GameRules_GetProp("m_bInWaitingForPlayers") == 1)
    {
        return;
    }

    g_bRoundActive = true;
    g_bFirstInfectionDone = false;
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
            if (TF2_GetClientTeam(i) != TFTeam_Blue)
            {
                SwitchTeamAlive(i, TFTeam_Blue);
            }

            SetEntProp(i, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_PLAYER);
            if (!IsPlayerAlive(i))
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

    int roundSecs = (g_iMapRoundTime > 0) ? g_iMapRoundTime : g_cvDefaultRoundTime.IntValue;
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

    if (totalCount < 2)
    {
        PrintToChatAll("%s Solo test mode (need 2+ players for auto-infect). Use \x07FFD700!rlze_infect @me \x07EBEBEBto test Zombie side!", RLZE_CHAT_TAG);
        g_bFirstInfectionDone = true;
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
    PrintToChatAll("%s \x07FF4040%d Alpha Zombie%s \x07EBEBEBcrossed the Redline! Hold the line and escape!", RLZE_CHAT_TAG, infectedSoFar, (infectedSoFar == 1) ? "" : "s");

    Call_StartForward(g_fwdFirstInfection);
    Call_Finish();

    // With very few players the outbreak itself can leave a single Survivor: buff them now
    RequestFrame(Frame_CheckWinConditions);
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

    if (attacker >= 1 && attacker <= MaxClients && IsClientInGame(attacker))
    {
        PrintToChatAll("%s \x07FF4040%N \x07EBEBEBinfected \x0766CCFF%N\x07EBEBEB!", RLZE_CHAT_TAG, attacker, victim);
    }

    FireInfectedForward(victim, attacker, alpha);

    if (g_bFirstInfectionDone)
    {
        RequestFrame(Frame_CheckWinConditions);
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
        InfectPlayer(victim, attacker, false);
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

    bool demoknightCharge = TF2_GetPlayerClass(attacker) == TFClass_DemoMan
        && TF2_IsPlayerInCondition(attacker, TFCond_Charging);
    Action result = Plugin_Continue;

    if (demoknightCharge)
    {
        if (damage > 95.0)
        {
            damage = 95.0;
            result = Plugin_Changed;
        }
    }
    else
    {
        if ((damagetype & DMG_CRIT) != 0)
        {
            damagetype &= ~DMG_CRIT;
            result = Plugin_Changed;
        }

        float maxDamage = GetZombieMeleeDamageCap(TF2_GetPlayerClass(attacker));
        if (damage > maxDamage)
        {
            damage = maxDamage;
            result = Plugin_Changed;
        }
    }

    if (TF2_GetPlayerClass(victim) == TFClass_Spy
        && HasEntProp(victim, Prop_Send, "m_bFeignDeathReady")
        && GetEntProp(victim, Prop_Send, "m_bFeignDeathReady") == 1)
    {
        if (damage > 65.0)
        {
            damage = 65.0;
        }
        return Plugin_Changed;
    }

    if (RoundToCeil(damage) >= GetClientHealth(victim))
    {
        damage = 0.0;
        InfectPlayer(victim, attacker, false);
        return Plugin_Handled;
    }

    return result;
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

float GetZombieMeleeDamageCap(TFClassType zombieClass)
{
    switch (zombieClass)
    {
        case TFClass_Scout:
        {
            return 50.0;
        }
        case TFClass_Heavy:
        {
            return 85.0;
        }
        case TFClass_Soldier, TFClass_DemoMan:
        {
            return 80.0;
        }
        case TFClass_Pyro:
        {
            return 75.0;
        }
        case TFClass_Medic, TFClass_Sniper:
        {
            return 70.0;
        }
        case TFClass_Spy, TFClass_Engineer:
        {
            return 65.0;
        }
    }
    return 75.0;
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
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
    if (client <= 0 || client > MaxClients || !IsClientInGame(client) || !IsPlayerAlive(client))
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

    if (!g_bFirstInfectionDone)
    {
        CreateTimer(0.15, Timer_RespawnDuringSetup, userid, TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    if ((event.GetInt("death_flags") & TF_DEATHFLAG_DEADRINGER) != 0)
    {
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
    else
    {
        g_iLivesUsed[victim]++;
        int maxLives = g_bIsAlpha[victim] ? g_cvAlphaLives.IntValue : g_cvZombieLives.IntValue;
        if (maxLives > 0 && g_iLivesUsed[victim] >= maxLives)
        {
            g_bOutOfLives[victim] = true;
            RequestFrame(Frame_MoveEliminatedZombieToSpec, userid);
            PrintToChat(victim, "%s \x07FF4040Out of Zombie lives (%d/%d)! \x07EBEBEBYou will return next round.", RLZE_CHAT_TAG, g_iLivesUsed[victim], maxLives);
        }

        // Killed by the map (finale nuke, kill pit...) rather than a player
        int killer = GetClientOfUserId(event.GetInt("attacker"));
        if (g_cvWorldWipeWin.BoolValue && killer == 0)
        {
            float now = GetGameTime();
            if (g_iWorldKillBurst == 0 || now - g_flWorldKillBurstStart > WORLD_WIPE_WINDOW)
            {
                g_flWorldKillBurstStart = now;
                g_iWorldKillBurst = 0;
            }
            g_iWorldKillBurst++;
            RequestFrame(Frame_CheckZombieWipe);
        }
    }

    RequestFrame(Frame_CheckWinConditions);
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
        else if (team == TFTeam_Red)
        {
            aliveZombies++;
        }
    }

    // A wipe is the map killing the horde together (a nuke): at least 2 Zombies, and at least half of
    // the Zombies still in play, within WORLD_WIPE_WINDOW seconds. One Zombie falling into a kill pit
    // while the rest wait on respawn timers is not a wipe.
    int activeZombies = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && TF2_GetClientTeam(i) == TFTeam_Red && !g_bOutOfLives[i])
        {
            activeZombies++;
        }
    }
    bool burstRecent = (GetGameTime() - g_flWorldKillBurstStart) <= WORLD_WIPE_WINDOW;
    bool massKill = burstRecent && g_iWorldKillBurst >= 2 && (g_iWorldKillBurst * 2) >= activeZombies;

    if (aliveZombies == 0 && aliveHumans > 0 && massKill)
    {
        PrintToChatAll("%s \x0766CCFFEvery Zombie was wiped out! Survivors win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Blue);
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
    g_bIsZombie[client] = false;
    g_iZombieMaxHP[client] = 0;
    TF2_RespawnPlayer(client);
    return Plugin_Stop;
}

public void Frame_MoveEliminatedZombieToSpec(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client > 0 && IsClientInGame(client) && g_bOutOfLives[client] && g_bRoundActive)
    {
        ChangeClientTeam(client, view_as<int>(TFTeam_Spectator));
    }
}

public Action Command_JoinTeam(int client, const char[] command, int argc)
{
    if (!IsModEnabled() || !g_bRoundActive || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    char arg[BUF_SMALL];
    if (argc >= 1)
    {
        GetCmdArg(1, arg, sizeof(arg));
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
        return Plugin_Handled;
    }

    if (g_bOutOfLives[client])
    {
        PrintToChat(client, "%s You are out of lives until next round.", RLZE_CHAT_TAG);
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

public void Frame_CheckWinConditions()
{
    if (!g_bRoundActive || !g_bFirstInfectionDone)
    {
        return;
    }

    int aliveHumans = 0;
    int activeZombies = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
        {
            continue;
        }
        if (TF2_GetClientTeam(i) == TFTeam_Blue && IsPlayerAlive(i))
        {
            aliveHumans++;
        }
        else if (TF2_GetClientTeam(i) == TFTeam_Red && !g_bOutOfLives[i])
        {
            activeZombies++;
        }
    }

    if (aliveHumans == 0 && activeZombies > 0)
    {
        PrintToChatAll("%s \x07FF4040All Survivors have fallen! Zombies win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Red);
    }
    else if (activeZombies == 0 && aliveHumans > 0)
    {
        PrintToChatAll("%s \x0766CCFFThe Zombie Horde was eliminated! Survivors win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Blue);
    }
    else
    {
        TryLastHumanBuff(aliveHumans, activeZombies);
    }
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
    if (g_bRoundActive)
    {
        PrintToChatAll("%s \x07FF4040Round time expired! Zombies win!", RLZE_CHAT_TAG);
        ForceTeamWin(TFTeam_Red);
    }
}

void ForceTeamWin(TFTeam team)
{
    if (!g_bRoundActive)
    {
        return;
    }
    g_bRoundActive = false;

    int winEnt = FindEntityByClassname(-1, "game_round_win");
    if (winEnt == -1)
    {
        winEnt = CreateEntityByName("game_round_win");
        if (winEnt == -1)
        {
            return;
        }
        DispatchKeyValue(winEnt, "force_map_reset", "1");
        DispatchSpawn(winEnt);
    }

    SetVariantInt(view_as<int>(team));
    AcceptEntityInput(winEnt, "SetTeam");
    AcceptEntityInput(winEnt, "RoundWin");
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

    int target = FindTarget(client, targetArg, false, false);
    if (target == -1)
    {
        return Plugin_Handled;
    }

    g_bRoundActive = true;
    g_bFirstInfectionDone = true;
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
