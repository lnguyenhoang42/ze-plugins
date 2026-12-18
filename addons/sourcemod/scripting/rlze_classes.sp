#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <tf2>
#include <tf2_stocks>
// rlze_core is optional: every native call below checks LibraryExists("redline_ze") first
#undef REQUIRE_PLUGIN
#include <redline_ze>
#define REQUIRE_PLUGIN

#define METAL_AMMO_OFFSET   3
#define MAX_LOOSENED_BUILDINGS 64
#define COLLISION_GROUP_DEBRIS_TRIGGER_ID 2

public Plugin myinfo =
{
    name        = "[Redline ZE] Special Class Kits & Tactical Leader",
    author      = RLZE_AUTHOR,
    description = "Engineer Mini-Sentry & metal regen, Spy Freeze Mines & Spy-cicle, Zombie ESP, and !vl Leader.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

enum struct FreezeMine
{
    bool  active;
    bool  armed;
    int   propRef;
    int   ownerUserId;
    float pos[VEC3_LEN];
}

ConVar g_cvForceMiniSentry;
ConVar g_cvEngiMetalRegen;
ConVar g_cvSpyMinesMax;
ConVar g_cvMineRadius;
ConVar g_cvMineSlowDur;
ConVar g_cvZombieEsp;
ConVar g_cvCloakTimeScale;
ConVar g_cvPersonalTeleporters;
ConVar g_cvLeaderCooldown;
ConVar g_cvClassInfo;
ConVar g_cvBuildingPassThrough;
ConVar g_cvNoBuildTeleRadius;

// Engineer buildings that Survivors (other than the builder) walk through, see "Building pass-through"
ArrayList g_hBuildings;                    // entity references of every obj_* building
int    g_iLoosenedRef[MAXPLAYERS + 1][MAX_LOOSENED_BUILDINGS];
int    g_iLoosenedGroup[MAXPLAYERS + 1][MAX_LOOSENED_BUILDINGS];
int    g_iLoosenedCount[MAXPLAYERS + 1];

// Class info box: which (team, class) pages a player has seen this map, and whether they hid them
int    g_iInfoShownMask[MAXPLAYERS + 1];
bool   g_bInfoHidden[MAXPLAYERS + 1];

int    g_iBeamSprite = -1;
int    g_iHaloSprite = -1;
Handle g_hHudEsp;

int    g_iLeaderClient;
int    g_iVoteTarget[MAXPLAYERS + 1];   // userid of the Survivor this player voted for (0 = none)
int    g_iMinesLeft[MAXPLAYERS + 1];
bool   g_bMinesGrantedThisRound[MAXPLAYERS + 1];
float  g_flNextMineDeploy[MAXPLAYERS + 1];
float  g_flNextLeaderCmd[MAXPLAYERS + 1];
float  g_flNextLeaderVote[MAXPLAYERS + 1];  // a voter can change their !vl vote again after this (no chat spam)
float  g_flNextCloakWarning[MAXPLAYERS + 1];
float  g_flNextBanNotice[MAXPLAYERS + 1];
float  g_flCloakMeterSet[MAXPLAYERS + 1];   // cloak meter we left a cloaked Spy at last tick (-1 = not tracking)

ArrayList g_hMines;

bool IsRedlineEnabled()
{
    return LibraryExists("redline_ze") && RLZE_IsEnabled();
}

bool IsRedlineRound()
{
    return IsRedlineEnabled() && RLZE_IsRoundActive();
}

public void OnPluginStart()
{
    g_cvForceMiniSentry = CreateConVar("sm_rlze_mini_sentry_only", "1", "Force Survivor Engineers to build Mini-Sentries.", _, true, 0.0, true, 1.0);
    g_cvEngiMetalRegen  = CreateConVar("sm_rlze_engi_metal_regen", "10", "Passive metal regenerated every 2 seconds for Survivor Engineers.", _, true, 0.0, true, 100.0);
    g_cvSpyMinesMax     = CreateConVar("sm_rlze_spy_mines", "2", "Freeze Tripmines granted to Survivor Spies per round.", _, true, 0.0, true, 5.0);
    g_cvMineRadius      = CreateConVar("sm_rlze_mine_radius", "160.0", "Trigger and freeze radius for Spy Tripmines.", _, true, 60.0, true, 400.0);
    g_cvMineSlowDur     = CreateConVar("sm_rlze_mine_freeze_dur", "2.5", "Freeze-slow duration in seconds for Spy Tripmines.", _, true, 0.5, true, 8.0);
    g_cvZombieEsp       = CreateConVar("sm_rlze_zombie_esp", "1", "Show Survivor HP readout when Zombies aim at undisguised Survivors.", _, true, 0.0, true, 1.0);
    g_cvCloakTimeScale  = CreateConVar("sm_rlze_cloak_time_scale", "0.75", "How long Spy cloak lasts compared to stock TF2, for Survivors and Zombies (0.75 = 75%, 1.0 = stock). Works for every watch.", _, true, 0.2, true, 1.0);
    g_cvPersonalTeleporters = CreateConVar("sm_rlze_personal_teleporters", "1", "Restrict each Engineer teleporter to its living Human builder.", _, true, 0.0, true, 1.0);
    g_cvLeaderCooldown  = CreateConVar("sm_rlze_leader_cooldown", "8.0", "Seconds between Tactical Leader voice-command beacon callouts.", _, true, 1.0, true, 60.0);

    g_cvClassInfo       = CreateConVar("sm_rlze_class_info", "1", "Show a short info box about Redline's changes the first time a player spawns as each class (per team, per map).", _, true, 0.0, true, 1.0);

    g_cvBuildingPassThrough = CreateConVar("sm_rlze_building_passthrough", "1", "Survivors walk through Engineer buildings they didn't build (an Engineer still collides with his own). Zombies are still blocked.", _, true, 0.0, true, 1.0);
    g_cvNoBuildTeleRadius = CreateConVar("sm_rlze_nobuild_teleport_radius", "192.0", "Engineers can't place a building this close to a map teleport destination, so Zombies can't be trapped where they land (0 = off).", _, true, 0.0, true, 1000.0);

    AutoExecConfig(true, "redline_ze_classes");

    g_hMines  = new ArrayList(sizeof(FreezeMine));
    g_hBuildings = new ArrayList();
    g_hHudEsp = CreateHudSynchronizer();

    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_win", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_stalemate", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("post_inventory_application", Event_PostInventoryApplication);
    HookEvent("player_builtobject", Event_PlayerBuiltObject);
    HookEvent("player_builtobject", Event_CheckNoBuildZone);
    HookEvent("player_dropobject", Event_CheckNoBuildZone);

    AddCommandListener(Command_VoiceMenu, "voicemenu");

    RegConsoleCmd("sm_vl", Cmd_VoteLeader, "Vote for a Survivor Tactical Leader.");
    RegConsoleCmd("sm_classinfo", Cmd_ClassInfo, "Show what Redline changes about your current class.");
    RegConsoleCmd("sm_ci", Cmd_ClassInfo, "Show what Redline changes about your current class.");
    RegAdminCmd("sm_rlze_leader", AdminCmd_SetLeader, ADMFLAG_GENERIC, "sm_rlze_leader <#userid|name> - Force assign the Round Leader.");

    CreateTimer(2.0, Timer_EngiMetalRegen, _, TIMER_REPEAT);
    CreateTimer(0.2, Timer_DrainSpyCloak, _, TIMER_REPEAT);
    CreateTimer(0.15, Timer_ScanFreezeMines, _, TIMER_REPEAT);
    CreateTimer(0.25, Timer_UpdateZombieEsp, _, TIMER_REPEAT);

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }
    HookExistingTeleporters();
    TrackExistingBuildings();
}

public void OnMapStart()
{
    HookExistingTeleporters();
    TrackExistingBuildings();
    g_iBeamSprite = PrecacheModel("materials/sprites/laserbeam.vmt", true);
    g_iHaloSprite = PrecacheModel("materials/sprites/glow01.vmt", true);
    PrecacheModel("models/buildables/sapper_placed.mdl", true);
    PrecacheSound("weapons/sapper_plant.wav", true);
    PrecacheSound("weapons/icicle_freeze_victim_01.wav", true);

    ClearAllMines();
    ResetLeaderState();
    for (int i = 1; i <= MaxClients; i++)
    {
        g_bMinesGrantedThisRound[i] = false;
        g_iMinesLeft[i] = 0;
        g_iInfoShownMask[i] = 0;
        g_bInfoHidden[i] = false;
    }
}

public void OnClientPutInServer(int client)
{
    g_iInfoShownMask[client]  = 0;
    g_bInfoHidden[client]     = false;
    g_iVoteTarget[client]     = 0;
    g_iMinesLeft[client]      = 0;
    g_bMinesGrantedThisRound[client] = false;
    g_flNextMineDeploy[client] = 0.0;
    g_flNextLeaderCmd[client] = 0.0;
    g_flNextCloakWarning[client] = 0.0;
    g_flNextBanNotice[client] = 0.0;
    g_flCloakMeterSet[client] = -1.0;
    g_iLoosenedCount[client] = 0;

    SDKHook(client, SDKHook_OnTakeDamage, OnClientTakeDamage);
    SDKHook(client, SDKHook_PreThink, OnClientPreThink);
    SDKHook(client, SDKHook_PostThinkPost, OnClientPostThinkPost);
}

public void OnClientDisconnect(int client)
{
    RestoreLoosenedBuildings(client);
    g_iVoteTarget[client] = 0;
    g_flNextLeaderVote[client] = 0.0;
    g_iMinesLeft[client] = 0;
    g_bMinesGrantedThisRound[client] = false;
    if (g_iLeaderClient == client)
    {
        g_iLeaderClient = 0;
        PrintToChatAll("%s The Tactical Leader disconnected. Type \x07FFD700!vl \x07EBEBEBto elect a new Leader!", RLZE_CHAT_TAG);
    }
}

// A reload would otherwise orphan the placed mine props (the new instance can't track them)
public void OnPluginEnd()
{
    ClearAllMines();
    for (int i = 1; i <= MaxClients; i++)
    {
        RestoreLoosenedBuildings(i);
    }
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    ClearAllMines();
    ResetLeaderState();
    for (int i = 1; i <= MaxClients; i++)
    {
        g_bMinesGrantedThisRound[i] = false;
        g_iMinesLeft[i] = 0;
    }
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    ClearAllMines();
    ResetLeaderState();
}

public void RLZE_OnPlayerInfected(int victim, int attacker, bool alpha)
{
    g_iMinesLeft[victim] = 0;
    QueueClassInfo(victim);
    if (victim == g_iLeaderClient)
    {
        g_iLeaderClient = 0;
        PrintToChatAll("%s \x07FF4040Tactical Leader %N has fallen! \x07EBEBEBUse \x07FFD700!vl \x07EBEBEBto elect a new Leader!", RLZE_CHAT_TAG, victim);
    }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!IsRedlineEnabled() || client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }

    // Jumper bans apply all the time on ZE maps, including the waiting-for-players warmup
    RequestFrame(Frame_EnforceWeaponRules, GetClientUserId(client));
    QueueClassInfo(client);

    if (!IsRedlineRound() || RLZE_IsPlayerZombie(client)
        || TF2_GetPlayerClass(client) != TFClass_Spy
        || g_bMinesGrantedThisRound[client])
    {
        return;
    }

    g_iMinesLeft[client] = g_cvSpyMinesMax.IntValue;
    g_bMinesGrantedThisRound[client] = true;

    if (g_iMinesLeft[client] > 0)
    {
        PrintToChat(client, "%s Spy Kit: Hold your \x0766CCFFSapper \x07EBEBEBand press \x07FFD700R / Attack \x07EBEBEBto plant Freeze Mines (%d left).", RLZE_CHAT_TAG, g_iMinesLeft[client]);
    }
}


int GetSpyWatchEntity(int client)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client)
        || TF2_GetPlayerClass(client) != TFClass_Spy)
    {
        return -1;
    }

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
            return weapon;
        }
    }

    return -1;
}

public void Event_PostInventoryApplication(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (IsRedlineEnabled() && client > 0 && IsClientInGame(client) && IsPlayerAlive(client))
    {
        RequestFrame(Frame_EnforceWeaponRules, GetClientUserId(client));
    }
}

public void Frame_EnforceWeaponRules(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || !IsRedlineEnabled())
    {
        return;
    }

    int activeWeapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    bool removedActive = false;
    bool removedJumper = false;
    int replacementActive = -1;

    for (int slot = 0; slot <= 7; slot++)
    {
        int weapon = GetPlayerWeaponSlot(client, slot);
        if (weapon <= MaxClients || !IsValidEntity(weapon)
            || !HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex"))
        {
            continue;
        }

        int defIdx = GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex");
        if (defIdx == 237 || defIdx == 265 || defIdx == 1179)
        {
            bool wasActive = (weapon == activeWeapon);
            TF2_RemoveWeaponSlot(client, slot);
            removedJumper = true;

            // Give the class's stock weapon back so Survivors are never left without a gun
            int stockWeapon = -1;
            if (!RLZE_IsPlayerZombie(client))
            {
                switch (defIdx)
                {
                    case 237:  stockWeapon = GiveStockWeapon(client, "tf_weapon_rocketlauncher", 18, 4, 20);   // Rocket Jumper -> Rocket Launcher
                    case 265:  stockWeapon = GiveStockWeapon(client, "tf_weapon_pipebomblauncher", 20, 8, 24); // Sticky Jumper -> Stickybomb Launcher
                    case 1179: stockWeapon = GiveStockWeapon(client, "tf_weapon_shotgun_pyro", 12, 6, 32);     // Thermal Thruster -> Shotgun
                }
            }

            if (wasActive)
            {
                if (stockWeapon != -1)
                {
                    replacementActive = stockWeapon;
                }
                else
                {
                    removedActive = true;
                }
            }
        }
    }

    if (replacementActive != -1)
    {
        SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", replacementActive);
    }
    else if (removedActive)
    {
        int preferredSlots[4] = { TFWeaponSlot_Melee, TFWeaponSlot_Secondary, TFWeaponSlot_Primary, TFWeaponSlot_PDA };
        for (int i = 0; i < sizeof(preferredSlots); i++)
        {
            int candidate = GetPlayerWeaponSlot(client, preferredSlots[i]);
            if (candidate > MaxClients && IsValidEntity(candidate))
            {
                SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", candidate);
                break;
            }
        }
    }

    if (removedJumper && GetGameTime() >= g_flNextBanNotice[client])
    {
        PrintToChat(client, "%s Rocket Jumper, Sticky Jumper and Thermal Thruster are banned in Zombie Escape. You got the stock weapon instead.", RLZE_CHAT_TAG);
        g_flNextBanNotice[client] = GetGameTime() + 3.0;
    }

    if (TF2_GetPlayerClass(client) == TFClass_Spy)
    {
        int watch = GetSpyWatchEntity(client);
        if (watch > MaxClients && IsValidEntity(watch)
            && HasEntProp(watch, Prop_Send, "m_iItemDefinitionIndex")
            && GetEntProp(watch, Prop_Send, "m_iItemDefinitionIndex") == 60)
        {
            SetEntPropFloat(client, Prop_Send, "m_flCloakMeter", 0.0);
            TF2_RemoveCondition(client, TFCond_Cloaked);
            WarnCloakAndDagger(client);
        }
    }
}

// Create a stock (Normal quality) weapon without TF2Items and equip it with a full clip and reserve.
int GiveStockWeapon(int client, const char[] classname, int defIndex, int clip, int reserve)
{
    int weapon = CreateEntityByName(classname);
    if (weapon == -1)
    {
        return -1;
    }

    SetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex", defIndex);
    SetEntProp(weapon, Prop_Send, "m_bInitialized", 1);
    SetEntProp(weapon, Prop_Send, "m_iEntityQuality", 0);
    SetEntProp(weapon, Prop_Send, "m_iEntityLevel", 1);
    if (HasEntProp(weapon, Prop_Send, "m_bValidatedAttachedEntity"))
    {
        SetEntProp(weapon, Prop_Send, "m_bValidatedAttachedEntity", 1);
    }
    DispatchSpawn(weapon);
    EquipPlayerWeapon(client, weapon);

    if (HasEntProp(weapon, Prop_Send, "m_iClip1"))
    {
        SetEntProp(weapon, Prop_Send, "m_iClip1", clip);
    }
    if (HasEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType"))
    {
        int ammoType = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
        if (ammoType > 0)
        {
            SetEntProp(client, Prop_Send, "m_iAmmo", reserve, _, ammoType);
        }
    }
    return weapon;
}

void WarnCloakAndDagger(int client)
{
    float now = GetGameTime();
    if (now >= g_flNextCloakWarning[client])
    {
        PrintToChat(client, "%s Cloak and Dagger is disabled in ZE. Equip Stock Invis Watch or Dead Ringer.", RLZE_CHAT_TAG);
        g_flNextCloakWarning[client] = now + 5.0;
    }
}

// Cloak lasts sm_rlze_cloak_time_scale of its stock time. The game's own drain since the last tick is
// measured (it differs per watch) and drained again by the missing share, so every watch is scaled alike.
public Action Timer_DrainSpyCloak(Handle timer)
{
    float scale = g_cvCloakTimeScale.FloatValue;
    bool active = IsRedlineRound() && scale < 0.999;

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!active || !IsClientInGame(client) || !IsPlayerAlive(client)
            || TF2_GetPlayerClass(client) != TFClass_Spy
            || !TF2_IsPlayerInCondition(client, TFCond_Cloaked))
        {
            g_flCloakMeterSet[client] = -1.0;
            continue;
        }

        float meter = GetEntPropFloat(client, Prop_Send, "m_flCloakMeter");
        float last = g_flCloakMeterSet[client];
        g_flCloakMeterSet[client] = meter;
        if (last < 0.0 || meter >= last)
        {
            continue; // first tick of this cloak, or the meter went up (pickup): nothing to scale
        }

        meter -= (last - meter) * (1.0 / scale - 1.0);
        if (meter <= 0.0)
        {
            SetEntPropFloat(client, Prop_Send, "m_flCloakMeter", 0.0);
            TF2_RemoveCondition(client, TFCond_Cloaked);
            g_flCloakMeterSet[client] = -1.0;
        }
        else
        {
            SetEntPropFloat(client, Prop_Send, "m_flCloakMeter", meter);
            g_flCloakMeterSet[client] = meter;
        }
    }

    return Plugin_Continue;
}

// ========================================================================
// 1. Engineer Kit
// ========================================================================
// 1. Engineer Kit: True Pre-Spawn Mini-Sentry & Live HUD Metal Regen
// ========================================================================

public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity > MaxClients && StrContains(classname, "obj_", false) == 0 && g_hBuildings != null)
    {
        g_hBuildings.Push(EntIndexToEntRef(entity));
    }

    if (StrEqual(classname, "obj_teleporter", false))
    {
        SDKHook(entity, SDKHook_StartTouch, OnTeleporterTouch);
        SDKHook(entity, SDKHook_Touch, OnTeleporterTouch);
    }

    if (IsRedlineRound() && g_cvForceMiniSentry != null && g_cvForceMiniSentry.BoolValue && StrEqual(classname, "obj_sentrygun", false))
    {
        SDKHook(entity, SDKHook_Spawn, OnSentrySpawnPre);
    }
}

void HookExistingTeleporters()
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "obj_teleporter")) != -1)
    {
        SDKHook(ent, SDKHook_StartTouch, OnTeleporterTouch);
        SDKHook(ent, SDKHook_Touch, OnTeleporterTouch);
    }
}

public Action OnTeleporterTouch(int entity, int other)
{
    if (!g_cvPersonalTeleporters.BoolValue || !IsRedlineRound()
        || other < 1 || other > MaxClients || !IsClientInGame(other))
    {
        return Plugin_Continue;
    }

    int builder = -1;
    if (HasEntProp(entity, Prop_Send, "m_hBuilder"))
    {
        builder = GetEntPropEnt(entity, Prop_Send, "m_hBuilder");
    }

    if (other != builder || builder <= 0 || !IsClientInGame(builder) || !IsPlayerAlive(builder)
        || TF2_GetPlayerClass(builder) != TFClass_Engineer
        || TF2_GetClientTeam(builder) != TFTeam_Blue
        || RLZE_IsPlayerZombie(other) || RLZE_IsPlayerZombie(builder))
    {
        return Plugin_Handled;
    }

    return Plugin_Continue;
}

// ------------------------------------------------------------------------
// Building pass-through: Survivors walk through Engineer buildings they didn't build, so a teammate's
// teleporter or sentry can't block a corridor (Zombies are still blocked, and every Engineer still
// stands on his own buildings and teleporter). TF2 can't make a building solid to one player and not
// another, so while a Survivor's own movement runs (PreThink .. PostThinkPost) the other Engineers'
// buildings are switched to a collision group player movement ignores, then switched back.
// ------------------------------------------------------------------------

void TrackExistingBuildings()
{
    if (g_hBuildings == null)
    {
        return;
    }
    g_hBuildings.Clear();
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "obj_*")) != -1)
    {
        g_hBuildings.Push(EntIndexToEntRef(ent));
    }
}

public void OnClientPreThink(int client)
{
    RestoreLoosenedBuildings(client); // normally already done by PostThinkPost; never lose a saved group
    if (g_hBuildings.Length == 0 || !g_cvBuildingPassThrough.BoolValue || !IsPlayerAlive(client)
        || TF2_GetClientTeam(client) != TFTeam_Blue || !IsRedlineRound() || RLZE_IsPlayerZombie(client))
    {
        return;
    }

    for (int i = g_hBuildings.Length - 1; i >= 0; i--)
    {
        int ref = g_hBuildings.Get(i);
        int building = EntRefToEntIndex(ref);
        if (building == INVALID_ENT_REFERENCE || !IsValidEntity(building))
        {
            g_hBuildings.Erase(i);
            continue;
        }
        if (g_iLoosenedCount[client] >= MAX_LOOSENED_BUILDINGS
            || !HasEntProp(building, Prop_Send, "m_hBuilder")
            || GetEntPropEnt(building, Prop_Send, "m_hBuilder") == client)
        {
            continue;
        }

        int n = g_iLoosenedCount[client]++;
        g_iLoosenedRef[client][n] = ref;
        g_iLoosenedGroup[client][n] = GetEntProp(building, Prop_Send, "m_CollisionGroup");
        SetEntProp(building, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_DEBRIS_TRIGGER_ID);
    }
}

public void OnClientPostThinkPost(int client)
{
    RestoreLoosenedBuildings(client);
}

// Puts back the collision group of every building loosened for this player's think. Also run on
// disconnect and unload so a building can never stay non-solid if a think was cut short.
void RestoreLoosenedBuildings(int client)
{
    for (int n = g_iLoosenedCount[client] - 1; n >= 0; n--)
    {
        int building = EntRefToEntIndex(g_iLoosenedRef[client][n]);
        if (building != INVALID_ENT_REFERENCE && IsValidEntity(building))
        {
            SetEntProp(building, Prop_Send, "m_CollisionGroup", g_iLoosenedGroup[client][n]);
        }
    }
    g_iLoosenedCount[client] = 0;
}

// ------------------------------------------------------------------------
// No-build zones: a building placed (or redeployed) next to where a map teleport drops players would
// trap Zombies the moment they arrive (best_korea). It is removed, its metal refunded.
// ------------------------------------------------------------------------

public void Event_CheckNoBuildZone(Event event, const char[] name, bool dontBroadcast)
{
    float radius = g_cvNoBuildTeleRadius.FloatValue;
    if (radius <= 0.0 || !IsRedlineRound())
    {
        return;
    }

    int builder = GetClientOfUserId(event.GetInt("userid"));
    int building = event.GetInt("index");
    if (builder <= 0 || !IsClientInGame(builder) || building <= MaxClients || !IsValidEntity(building))
    {
        return;
    }

    float pos[VEC3_LEN];
    GetEntPropVector(building, Prop_Data, "m_vecAbsOrigin", pos);
    if (!IsNearTeleportDestination(pos, radius))
    {
        return;
    }

    int cost = 0;
    switch (view_as<TFObjectType>(GetEntProp(building, Prop_Send, "m_iObjectType")))
    {
        case TFObject_Dispenser: cost = 100;
        case TFObject_Teleporter: cost = 50;
        case TFObject_Sentry: cost = 100;
    }

    // Only a new building cost metal: re-placing a carried one (player_dropobject) is free, so no refund
    bool refund = StrEqual(name, "player_builtobject") && cost > 0;
    RemoveEntity(building);
    if (IsPlayerAlive(builder) && refund)
    {
        int metal = GetEntProp(builder, Prop_Data, "m_iAmmo", 4, METAL_AMMO_OFFSET) + cost;
        SetEntProp(builder, Prop_Send, "m_iAmmo", (metal > 200) ? 200 : metal, 4, METAL_AMMO_OFFSET);
    }
    PrintToChat(builder, "%s \x07FF4040You can't build this close to a map teleport exit.%s", RLZE_CHAT_TAG,
        refund ? " \x07EBEBEBYour metal was refunded." : "");
}

// Every place a trigger_teleport sends players to (info_teleport_destination or any named target)
bool IsNearTeleportDestination(const float pos[VEC3_LEN], float radius)
{
    StringMap targets = new StringMap();
    char name[BUF_MED];
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "trigger_teleport")) != -1)
    {
        GetEntPropString(ent, Prop_Data, "m_target", name, sizeof(name));
        if (name[0] != '\0')
        {
            StrToLower(name);
            targets.SetValue(name, 1);
        }
    }

    bool near = false;
    int maxEnts = GetMaxEntities();
    for (ent = MaxClients + 1; targets.Size > 0 && ent < maxEnts && !near; ent++)
    {
        if (!IsValidEntity(ent) || !HasEntProp(ent, Prop_Data, "m_iName"))
        {
            continue;
        }
        GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
        int dummy;
        StrToLower(name);
        if (name[0] == '\0' || !targets.GetValue(name, dummy))
        {
            continue;
        }

        float destPos[VEC3_LEN];
        GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", destPos);
        near = GetVectorDistance(pos, destPos) <= radius;
    }

    delete targets;
    return near;
}

void StrToLower(char[] str)
{
    for (int i = 0; str[i] != '\0'; i++)
    {
        str[i] = CharToLower(str[i]);
    }
}

public Action OnSentrySpawnPre(int entity)
{
    if (!IsRedlineRound() || !g_cvForceMiniSentry.BoolValue
        || !HasEntProp(entity, Prop_Send, "m_hBuilder"))
    {
        return Plugin_Continue;
    }

    int builder = GetEntPropEnt(entity, Prop_Send, "m_hBuilder");
    if (builder <= 0 || builder > MaxClients || !IsClientInGame(builder)
        || RLZE_IsPlayerZombie(builder) || TF2_GetClientTeam(builder) != TFTeam_Blue)
    {
        return Plugin_Continue;
    }

    SetEntProp(entity, Prop_Send, "m_bMiniBuilding", 1);
    return Plugin_Continue;
}

public void Event_PlayerBuiltObject(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsRedlineRound() || !g_cvForceMiniSentry.BoolValue
        || event.GetInt("object") != view_as<int>(TFObject_Sentry))
    {
        return;
    }

    int builder = GetClientOfUserId(event.GetInt("userid"));
    if (builder <= 0 || !IsClientInGame(builder) || !IsPlayerAlive(builder)
        || RLZE_IsPlayerZombie(builder) || TF2_GetClientTeam(builder) != TFTeam_Blue)
    {
        return;
    }

    int sentry = event.GetInt("index");
    if (sentry <= MaxClients || !IsValidEntity(sentry))
    {
        return;
    }

    SetEntProp(sentry, Prop_Send, "m_bMiniBuilding", 1);
    SetEntProp(sentry, Prop_Send, "m_iHighestUpgradeLevel", 1);
    SetEntPropFloat(sentry, Prop_Send, "m_flModelScale", 0.75);
    RequestFrame(Frame_ClampMiniSentryHealth, EntIndexToEntRef(sentry));
}

public void Frame_ClampMiniSentryHealth(int entRef)
{
    int sentry = EntRefToEntIndex(entRef);
    if (sentry == INVALID_ENT_REFERENCE || !IsValidEntity(sentry))
    {
        return;
    }

    SetEntProp(sentry, Prop_Data, "m_iMaxHealth", 100);
    if (GetEntProp(sentry, Prop_Send, "m_iHealth") > 100)
    {
        SetVariantInt(100);
        AcceptEntityInput(sentry, "SetHealth");
    }
}

public Action Timer_EngiMetalRegen(Handle timer)
{
    int regen = g_cvEngiMetalRegen.IntValue;
    if (regen <= 0 || !IsRedlineRound())
    {
        return Plugin_Continue;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i) || RLZE_IsPlayerZombie(i))
        {
            continue;
        }
        if (TF2_GetPlayerClass(i) != TFClass_Engineer)
        {
            continue;
        }

        int metal = GetEntProp(i, Prop_Data, "m_iAmmo", 4, METAL_AMMO_OFFSET);
        if (metal < 200)
        {
            int nextMetal = metal + regen;
            if (nextMetal > 200)
            {
                nextMetal = 200;
            }
            SetEntProp(i, Prop_Send, "m_iAmmo", nextMetal, 4, METAL_AMMO_OFFSET);
        }
    }
    return Plugin_Continue;
}

// ========================================================================
// 2. Spy Kit: Sapper Freeze Tripmines & Spy-cicle (#649) Backstab Freeze
// ========================================================================


public Action OnPlayerRunCmd(int client, int &buttons)
{
    if (!IsRedlineRound() || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return Plugin_Continue;
    }

    Action result = Plugin_Continue;
    if (TF2_GetPlayerClass(client) == TFClass_Spy)
    {
        int watch = GetSpyWatchEntity(client);
        if (watch > MaxClients && IsValidEntity(watch)
            && HasEntProp(watch, Prop_Send, "m_iItemDefinitionIndex")
            && GetEntProp(watch, Prop_Send, "m_iItemDefinitionIndex") == 60)
        {
            if ((buttons & IN_ATTACK2) != 0)
            {
                buttons &= ~IN_ATTACK2;
                result = Plugin_Changed;
            }
            SetEntPropFloat(client, Prop_Send, "m_flCloakMeter", 0.0);
            if (TF2_IsPlayerInCondition(client, TFCond_Cloaked))
            {
                TF2_RemoveCondition(client, TFCond_Cloaked);
            }
            WarnCloakAndDagger(client);
        }
    }

    if (TF2_GetPlayerClass(client) != TFClass_Spy || RLZE_IsPlayerZombie(client))
    {
        return result;
    }

    if ((buttons & (IN_ATTACK | IN_RELOAD)) == 0 || g_iMinesLeft[client] <= 0)
    {
        return result;
    }

    if ((GetEntityFlags(client) & FL_ONGROUND) == 0)
    {
        return result;
    }

    float now = GetGameTime();
    if (now < g_flNextMineDeploy[client])
    {
        return result;
    }

    int activeWep = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (activeWep <= MaxClients || !IsValidEntity(activeWep))
    {
        return result;
    }

    char wepClass[BUF_MED];
    GetEntityClassname(activeWep, wepClass, sizeof(wepClass));
    if (StrContains(wepClass, "tf_weapon_builder", false) != 0 && StrContains(wepClass, "tf_weapon_sapper", false) != 0)
    {
        return result;
    }

    g_flNextMineDeploy[client] = now + 1.5;
    DeploySpyFreezeMine(client);
    return result;
}

void DeploySpyFreezeMine(int client)
{
    int prop = CreateEntityByName("prop_dynamic_override");
    if (prop == -1)
    {
        return;
    }

    float pos[VEC3_LEN];
    GetClientAbsOrigin(client, pos);
    pos[AXIS_Z] += 2.0;

    DispatchKeyValue(prop, "model", "models/buildables/sapper_placed.mdl");
    DispatchKeyValue(prop, "solid", "0");
    DispatchSpawn(prop);
    TeleportEntity(prop, pos, NULL_VECTOR, NULL_VECTOR);
    SetEntityRenderColor(prop, 80, 220, 255, 255);

    FreezeMine mine;
    mine.active      = true;
    mine.armed       = false;
    mine.propRef     = EntIndexToEntRef(prop);
    mine.ownerUserId = GetClientUserId(client);
    mine.pos[AXIS_X] = pos[AXIS_X];
    mine.pos[AXIS_Y] = pos[AXIS_Y];
    mine.pos[AXIS_Z] = pos[AXIS_Z];

    g_hMines.PushArray(mine);
    g_iMinesLeft[client]--;

    EmitSoundToAll("weapons/sapper_plant.wav", prop);
    PrintHintText(client, "Freeze Mine planted! (%d remaining)", g_iMinesLeft[client]);

    CreateTimer(1.2, Timer_ArmMine, mine.propRef, TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ArmMine(Handle timer, int propRef)
{
    for (int i = 0; i < g_hMines.Length; i++)
    {
        FreezeMine mine;
        g_hMines.GetArray(i, mine);
        if (mine.active && mine.propRef == propRef)
        {
            mine.armed = true;
            g_hMines.SetArray(i, mine);
            break;
        }
    }
    return Plugin_Stop;
}

public Action Timer_ScanFreezeMines(Handle timer)
{
    if (g_hMines.Length == 0 || !IsRedlineRound())
    {
        return Plugin_Continue;
    }

    float radius   = g_cvMineRadius.FloatValue;
    float trigDist = radius * 0.75;

    for (int idx = g_hMines.Length - 1; idx >= 0; idx--)
    {
        FreezeMine mine;
        g_hMines.GetArray(idx, mine);

        int prop = EntRefToEntIndex(mine.propRef);
        if (!mine.active || prop == INVALID_ENT_REFERENCE || !IsValidEntity(prop))
        {
            g_hMines.Erase(idx);
            continue;
        }

        if (!mine.armed)
        {
            continue;
        }

        bool triggered = false;
        for (int z = 1; z <= MaxClients; z++)
        {
            if (!IsClientInGame(z) || !IsPlayerAlive(z) || !RLZE_IsPlayerZombie(z))
            {
                continue;
            }
            float zPos[VEC3_LEN];
            GetClientAbsOrigin(z, zPos);
            if (GetVectorDistance(mine.pos, zPos) <= trigDist && MineCanSee(mine.pos, zPos))
            {
                triggered = true;
                break;
            }
        }

        if (triggered)
        {
            DetonateFreezeMine(mine, prop, radius);
            g_hMines.Erase(idx);
        }
    }
    return Plugin_Continue;
}

// Mines don't reach through walls or floors: world / brush geometry between the mine and the
// Zombie's body blocks both the trigger and the freeze.
bool MineCanSee(const float minePos[VEC3_LEN], const float zombieFeet[VEC3_LEN])
{
    float from[VEC3_LEN];
    float to[VEC3_LEN];
    from = minePos;
    from[AXIS_Z] += 16.0;
    to = zombieFeet;
    to[AXIS_Z] += 40.0;

    Handle tr = TR_TraceRayFilterEx(from, to, MASK_SOLID_BRUSHONLY, RayType_EndPoint, TraceFilter_MineLos);
    bool clear = !TR_DidHit(tr);
    delete tr;
    return clear;
}

public bool TraceFilter_MineLos(int entity, int contentsMask)
{
    return entity == 0 || entity > MaxClients;
}

void DetonateFreezeMine(FreezeMine mine, int prop, float radius)
{
    int   owner = GetClientOfUserId(mine.ownerUserId);
    float dur   = g_cvMineSlowDur.FloatValue;
    int   color[RGBA_LEN] = { 80, 225, 255, 255 };

    SpawnBeaconRing(mine.pos, radius * 2.0, color);
    EmitSoundToAll("weapons/icicle_freeze_victim_01.wav", prop);

    for (int z = 1; z <= MaxClients; z++)
    {
        if (!IsClientInGame(z) || !IsPlayerAlive(z) || !RLZE_IsPlayerZombie(z))
        {
            continue;
        }
        float zPos[VEC3_LEN];
        GetClientAbsOrigin(z, zPos);
        if (GetVectorDistance(mine.pos, zPos) <= radius && MineCanSee(mine.pos, zPos))
        {
            TF2_StunPlayer(z, dur, 0.85, TF_STUNFLAG_SLOWDOWN, (owner > 0) ? owner : 0);
        }
    }

    RemoveEntity(prop);
}

void ClearAllMines()
{
    if (g_hMines == null)
    {
        return;
    }

    for (int i = 0; i < g_hMines.Length; i++)
    {
        FreezeMine mine;
        g_hMines.GetArray(i, mine);
        int prop = EntRefToEntIndex(mine.propRef);
        if (prop != INVALID_ENT_REFERENCE && IsValidEntity(prop))
        {
            RemoveEntity(prop);
        }
    }
    g_hMines.Clear();
}

public Action OnClientTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[VEC3_LEN], float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsRedlineRound())
    {
        return Plugin_Continue;
    }

    if (damagecustom == TF_CUSTOM_BACKSTAB && RLZE_IsPlayerZombie(victim) && attacker >= 1 && attacker <= MaxClients && weapon > MaxClients && IsValidEntity(weapon))
    {
        if (HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex") && GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex") == ITEM_SPYCICLE)
        {
            damage = 350.0;
            damagetype &= ~DMG_CRIT;
            TF2_StunPlayer(victim, 3.0, 1.0, TF_STUNFLAGS_SMALLBONK, attacker);
            EmitSoundToAll("weapons/icicle_freeze_victim_01.wav", victim);
            return Plugin_Changed;
        }
        // Every other knife: rlze_core owns the damage (sm_rlze_backstab_damage)
    }

    return Plugin_Continue;
}

// ========================================================================
// 3. Zombie Target ESP (Undisguised Survivor HP Readout)
// ========================================================================

public Action Timer_UpdateZombieEsp(Handle timer)
{
    if (!g_cvZombieEsp.BoolValue || !IsRedlineRound())
    {
        return Plugin_Continue;
    }

    SetHudTextParams(-1.0, 0.56, 0.35, 255, 255, 255, 220, 0, 0.0, 0.0, 0.0);

    for (int z = 1; z <= MaxClients; z++)
    {
        if (!IsClientInGame(z) || IsFakeClient(z) || !IsPlayerAlive(z) || !RLZE_IsPlayerZombie(z))
        {
            continue;
        }

        int target = GetClientAimTarget(z, true);
        if (target < 1 || target > MaxClients || !IsPlayerAlive(target) || RLZE_IsPlayerZombie(target))
        {
            continue;
        }

        if (TF2_IsPlayerInCondition(target, TFCond_Cloaked) || TF2_IsPlayerInCondition(target, TFCond_Disguised))
        {
            continue;
        }

        ShowSyncHudText(z, g_hHudEsp, "%N — %d HP", target, GetClientHealth(target));
    }
    return Plugin_Continue;
}

// ========================================================================
// 4. Tactical Leader System (!vl Voting & Voice-Command Beacon Rings)
// ========================================================================

void ResetLeaderState()
{
    g_iLeaderClient = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        g_iVoteTarget[i] = 0;
        g_flNextLeaderVote[i] = 0.0;
        g_flNextLeaderCmd[i] = 0.0;
    }
}

public Action Cmd_VoteLeader(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (!IsRedlineRound())
    {
        PrintToChat(client, "%s Tactical Leader voting is only available during a Redline ZE round.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    if (RLZE_IsPlayerZombie(client) || TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        PrintToChat(client, "%s Only Survivors can vote for a Tactical Leader.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    Menu menu = new Menu(MenuHandler_VoteLeader);
    menu.SetTitle("Vote Tactical Leader (!vl):");

    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || !IsPlayerAlive(i))
        {
            continue;
        }
        if (RLZE_IsPlayerZombie(i) || TF2_GetClientTeam(i) != TFTeam_Blue)
        {
            continue;
        }

        char uidStr[BUF_TINY];
        char dispName[BUF_MED];
        IntToString(GetClientUserId(i), uidStr, sizeof(uidStr));
        GetClientName(i, dispName, sizeof(dispName));
        menu.AddItem(uidStr, dispName);
        count++;
    }

    if (count == 0)
    {
        delete menu;
        PrintToChat(client, "%s No eligible Survivors available right now.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    menu.Display(client, 15);
    return Plugin_Handled;
}

public int MenuHandler_VoteLeader(Menu menu, MenuAction action, int param1, int param2)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        if (!IsRedlineRound() || !IsClientInGame(param1) || RLZE_IsPlayerZombie(param1))
        {
            return 0;
        }

        char uidStr[BUF_TINY];
        menu.GetItem(param2, uidStr, sizeof(uidStr));
        int candidate = GetClientOfUserId(StringToInt(uidStr));
        if (candidate <= 0 || !IsClientInGame(candidate) || !IsPlayerAlive(candidate)
            || RLZE_IsPlayerZombie(candidate) || TF2_GetClientTeam(candidate) != TFTeam_Blue)
        {
            return 0;
        }

        // Every vote is announced to everyone, so re-voting the same player does nothing and a change
        // of vote waits a few seconds: picking back and forth can't flood the chat
        int candidateUid = GetClientUserId(candidate);
        if (g_iVoteTarget[param1] == candidateUid)
        {
            PrintToChat(param1, "%s \x07EBEBEBYou already voted for \x07FFD700%N\x07EBEBEB.", RLZE_CHAT_TAG, candidate);
            return 0;
        }
        float now = GetGameTime();
        if (now < g_flNextLeaderVote[param1])
        {
            PrintToChat(param1, "%s \x07EBEBEBYou can change your vote in %.0f seconds.", RLZE_CHAT_TAG, g_flNextLeaderVote[param1] - now);
            return 0;
        }
        g_flNextLeaderVote[param1] = now + 5.0;
        g_iVoteTarget[param1] = candidateUid;

        int votes      = 0;
        int humanTotal = 0;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i) && !RLZE_IsPlayerZombie(i) && TF2_GetClientTeam(i) == TFTeam_Blue)
            {
                humanTotal++;
                if (g_iVoteTarget[i] == GetClientUserId(candidate))
                {
                    votes++;
                }
            }
        }

        int needed = (humanTotal / 3) + 1;
        if (needed < 1)
        {
            needed = 1;
        }

        PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBvoted for \x07FFD700%N \x07EBEBEBas Tactical Leader (%d/%d).", RLZE_CHAT_TAG, param1, candidate, votes, needed);

        if (votes >= needed && g_iLeaderClient != candidate)
        {
            PromoteLeader(candidate);
        }
    }
    return 0;
}

public Action AdminCmd_SetLeader(int client, int args)
{
    if (!IsRedlineRound())
    {
        ReplyToCommand(client, "[Redline] Tactical Leader assignment is only available during a Redline ZE round.");
        return Plugin_Handled;
    }

    if (args < 1)
    {
        ReplyToCommand(client, "[Redline] Usage: sm_rlze_leader <#userid|name>");
        return Plugin_Handled;
    }

    char arg[BUF_MED];
    GetCmdArg(1, arg, sizeof(arg));
    int target = FindTarget(client, arg, true, true); // admin immunity applies
    if (target != -1)
    {
        if (RLZE_IsPlayerZombie(target) || TF2_GetClientTeam(target) != TFTeam_Blue)
        {
            ReplyToCommand(client, "[Redline] The Tactical Leader must be a Survivor.");
            return Plugin_Handled;
        }
        PromoteLeader(target);
    }
    return Plugin_Handled;
}

void PromoteLeader(int client)
{
    if (!IsRedlineRound() || client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client)
        || RLZE_IsPlayerZombie(client) || TF2_GetClientTeam(client) != TFTeam_Blue)
    {
        return;
    }

    g_iLeaderClient = client;
    g_flNextLeaderCmd[client] = 0.0;
    PrintToChatAll("%s \x07FFD700%N \x07EBEBEBis now the \x0766CCFFTactical Leader\x07EBEBEB! (Voice commands drop tactical rings)", RLZE_CHAT_TAG, client);
}

public Action Command_VoiceMenu(int client, const char[] command, int argc)
{
    if (!IsRedlineRound())
    {
        return Plugin_Continue;
    }

    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    if (RLZE_IsPlayerZombie(client))
    {
        if (g_iLeaderClient == client)
        {
            g_iLeaderClient = 0;
        }
        return Plugin_Continue;
    }

    if (client != g_iLeaderClient || !IsPlayerAlive(client) || argc < 2)
    {
        return Plugin_Continue;
    }

    char catStr[BUF_TINY];
    char subStr[BUF_TINY];
    GetCmdArg(1, catStr, sizeof(catStr));
    GetCmdArg(2, subStr, sizeof(subStr));

    int cat = StringToInt(catStr);
    int sub = StringToInt(subStr);

    bool isBeaconCommand = (cat == 0 && sub == 0) || (cat == 2 && sub == 0)
        || (cat == 0 && sub == 2) || (cat == 1 && sub == 0);
    if (!isBeaconCommand)
    {
        return Plugin_Continue;
    }

    float now = GetGameTime();
    if (now < g_flNextLeaderCmd[client])
    {
        return Plugin_Continue;
    }
    g_flNextLeaderCmd[client] = now + g_cvLeaderCooldown.FloatValue;

    float pos[VEC3_LEN];
    GetClientAbsOrigin(client, pos);
    pos[AXIS_Z] += 10.0;

    if ((cat == 0 && sub == 0) || (cat == 2 && sub == 0))
    {
        int green[RGBA_LEN] = { 60, 255, 90, 255 };
        SpawnBeaconRing(pos, 320.0, green);
        PrintToChatAll("%s \x07FFD700[LEADER] %N: \x073EFF3EDEFEND THIS POSITION!", RLZE_CHAT_TAG, client);
    }
    else if (cat == 0 && sub == 2)
    {
        int blue[RGBA_LEN] = { 80, 180, 255, 255 };
        SpawnBeaconRing(pos, 320.0, blue);
        PrintToChatAll("%s \x07FFD700[LEADER] %N: \x0766CCFFFALL BACK / MOVE OUT!", RLZE_CHAT_TAG, client);
    }
    else if (cat == 1 && sub == 0)
    {
        int red[RGBA_LEN] = { 255, 65, 65, 255 };
        SpawnBeaconRing(pos, 320.0, red);
        PrintToChatAll("%s \x07FFD700[LEADER] %N: \x07FF4040ZOMBIES INCOMING — WATCH FLANKS!", RLZE_CHAT_TAG, client);
    }

    return Plugin_Continue;
}

void SpawnBeaconRing(const float center[VEC3_LEN], float endRadius, const int color[RGBA_LEN])
{
    if (g_iBeamSprite == -1 || g_iHaloSprite == -1)
    {
        return;
    }

    TE_SetupBeamRingPoint(center, 16.0, endRadius, g_iBeamSprite, g_iHaloSprite, 0, 15, 3.0, 10.0, 0.0, color, 10, 0);
    TE_SendToAll();
}

// ========================================================================
// 6. Class Info Box (what Redline changes about your class)
// ========================================================================

float GetCvarFloat(const char[] name, float fallback)
{
    ConVar cv = FindConVar(name);
    return (cv != null) ? cv.FloatValue : fallback;
}

int ClassInfoBit(bool zombie, TFClassType cls)
{
    return 1 << ((zombie ? 10 : 0) + view_as<int>(cls));
}

void QueueClassInfo(int client)
{
    if (!g_cvClassInfo.BoolValue || g_bInfoHidden[client] || IsFakeClient(client))
    {
        return;
    }
    // Wait for the team switch / loadout of the spawn or infection to settle first
    CreateTimer(1.5, Timer_ShowClassInfo, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

public Action Timer_ShowClassInfo(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || g_bInfoHidden[client]
        || !IsRedlineEnabled() || IsVoteInProgress())
    {
        return Plugin_Stop;
    }

    TFClassType cls = TF2_GetPlayerClass(client);
    if (cls == TFClass_Unknown)
    {
        return Plugin_Stop;
    }

    bool zombie = RLZE_IsPlayerZombie(client);
    int bit = ClassInfoBit(zombie, cls);
    if ((g_iInfoShownMask[client] & bit) != 0)
    {
        return Plugin_Stop;
    }
    g_iInfoShownMask[client] |= bit;

    ShowClassInfo(client, zombie, cls, true);
    return Plugin_Stop;
}

public Action Cmd_ClassInfo(int client, int args)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    TFClassType cls = TF2_GetPlayerClass(client);
    if (cls == TFClass_Unknown)
    {
        PrintToChat(client, "%s \x07EBEBEBPick a class first.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    g_bInfoHidden[client] = false;
    ShowClassInfo(client, IsRedlineEnabled() && RLZE_IsPlayerZombie(client), cls, false);
    return Plugin_Handled;
}

void ShowClassInfo(int client, bool zombie, TFClassType cls, bool automatic)
{
    static const char classNames[][] = { "", "Scout", "Sniper", "Soldier", "Demoman", "Medic", "Heavy", "Pyro", "Spy", "Engineer" };

    Panel panel = new Panel();
    char line[BUF_TEXT];
    Format(line, sizeof(line), "%s %s - Redline changes", zombie ? "Zombie" : "Survivor", classNames[view_as<int>(cls)]);
    panel.SetTitle(line);
    panel.DrawText(" ");

    if (zombie)
    {
        AddZombieClassLines(panel, cls);
        panel.DrawText(" ");
        panel.DrawText("All Zombies: one melee hit infects a Survivor (Survivor Demoman / Spy take more).");
        panel.DrawText("Taunt kills infect instantly. Aim at a Human to see their HP.");
    }
    else
    {
        AddHumanClassLines(panel, cls);
        panel.DrawText(" ");
        panel.DrawText("All Survivors: shooting Zombies knocks them back.");
        // Items are picked up by walking into them; the use key is rlze_items' sm_rlze_item_use_key
        ConVar cvUseKey = FindConVar("sm_rlze_item_use_key");
        int useKey = (cvUseKey != null) ? cvUseKey.IntValue : 0;
        Format(line, sizeof(line), "Walk into a glowing orb to grab a map item, %s (or !item) uses it.",
            (useKey == 1) ? "R" : ((useKey == 2) ? "Mouse3" : "E"));
        panel.DrawText(line);
    }

    panel.DrawText(" ");
    panel.DrawItem("Got it");
    panel.DrawItem("Hide these for the rest of the map");
    panel.DrawText(" ");
    panel.DrawText("Type !ci to see this again.");

    panel.Send(client, ClassInfoPanelHandler, automatic ? 20 : 30);
    delete panel;
}

public int ClassInfoPanelHandler(Menu menu, MenuAction action, int param1, int param2)
{
    if (action == MenuAction_Select && param2 == 2 && param1 > 0 && param1 <= MaxClients)
    {
        g_bInfoHidden[param1] = true;
        PrintToChat(param1, "%s \x07EBEBEBClass info hidden for this map. Type \x07FFD700!ci \x07EBEBEBto see it again.", RLZE_CHAT_TAG);
    }
    return 0;
}

void AddInfoLine(Panel panel, const char[] fmt, any ...)
{
    char buf[BUF_TEXT];
    VFormat(buf, sizeof(buf), fmt, 3);
    panel.DrawText(buf);
}

void AddHumanClassLines(Panel panel, TFClassType cls)
{
    switch (cls)
    {
        case TFClass_Scout:
        {
            AddInfoLine(panel, "- You run at %d%% of normal Scout speed.", RoundToNearest(GetCvarFloat("sm_rlze_scout_speed_scale", 0.85) * 100.0));
            AddInfoLine(panel, "- Only The Atomizer gives a mid-air jump.");
            if (GetCvarFloat("sm_rlze_fon_boost_scale", 1.0) < 0.999)
            {
                AddInfoLine(panel, "- Force-a-Nature self-push in the air is reduced.");
            }
        }
        case TFClass_Soldier:
        {
            if (GetCvarFloat("sm_rlze_soldier_air_control", 0.5) < 0.999)
            {
                AddInfoLine(panel, "- Less air control while rocket jumping (%d%%).", RoundToNearest(GetCvarFloat("sm_rlze_soldier_air_control", 0.5) * 100.0));
            }
            AddInfoLine(panel, "- The Rocket Jumper is swapped for the stock launcher.");
        }
        case TFClass_Pyro:
        {
            AddInfoLine(panel, "- Airblast has a %.1fs cooldown.", GetCvarFloat("sm_rlze_airblast_cooldown", 3.5));
            AddInfoLine(panel, "- The Thermal Thruster is swapped for the stock shotgun.");
        }
        case TFClass_DemoMan:
        {
            AddInfoLine(panel, "- The Sticky Jumper is swapped for the stock launcher.");
            AddInfoLine(panel, "- Defense: a Zombie hit takes %d%% of your overhealed HP", RoundToNearest(GetCvarFloat("sm_rlze_infect_share_demo", 0.35) * 100.0));
            AddInfoLine(panel, "  instead of turning you (a backstab still does).");
        }
        case TFClass_Heavy:
        {
            AddInfoLine(panel, "- Your minigun's knockback is the best way to hold a door.");
            AddInfoLine(panel, "- No other changes: stand in front and keep firing.");
        }
        case TFClass_Engineer:
        {
            AddInfoLine(panel, "- You can only build Mini-Sentries.");
            AddInfoLine(panel, "- You regain %d metal every 2 seconds.", g_cvEngiMetalRegen.IntValue);
            if (g_cvNoBuildTeleRadius.FloatValue > 0.0)
            {
                AddInfoLine(panel, "- No building next to map teleport exits.");
            }
            if (g_cvBuildingPassThrough.BoolValue)
            {
                AddInfoLine(panel, "- Other Survivors walk through your buildings.");
            }
            if (g_cvPersonalTeleporters.BoolValue)
            {
                AddInfoLine(panel, "- Your teleporter only works for you.");
            }
        }
        case TFClass_Medic:
        {
            AddInfoLine(panel, "- No class changes. Heal and Uber the team at chokepoints.");
        }
        case TFClass_Sniper:
        {
            if (GetCvarFloat("sm_rlze_bow_explosion", 1.0) > 0.0)
            {
                AddInfoLine(panel, "- Huntsman / Fortified Compound arrows explode");
                AddInfoLine(panel, "  on impact (%d damage to nearby Zombies).", RoundToNearest(GetCvarFloat("sm_rlze_bow_explosion_damage", 90.0)));
            }
            AddInfoLine(panel, "- You cannot wall-climb (only Zombie Snipers can).");
        }
        case TFClass_Spy:
        {
            AddInfoLine(panel, "- Hold the Sapper, press R or M1 on the ground to plant");
            AddInfoLine(panel, "  a Freeze Tripmine (%d per round).", g_cvSpyMinesMax.IntValue);
            AddInfoLine(panel, "- Backstab: %d damage. Spy-cicle: 350 + freeze.", RoundToNearest(GetCvarFloat("sm_rlze_backstab_damage", 600.0)));
            AddInfoLine(panel, "- Defense: a Zombie hit takes %d%% of your overhealed HP", RoundToNearest(GetCvarFloat("sm_rlze_infect_share_spy", 0.50) * 100.0));
            AddInfoLine(panel, "  instead of turning you. Dead Ringer ready: you feign, never turn.");
            AddInfoLine(panel, "- Cloak lasts %d%% of normal. Cloak and Dagger is disabled.", RoundToNearest(g_cvCloakTimeScale.FloatValue * 100.0));
        }
    }

    AddInfoLine(panel, "- Fall damage is %d%% of normal.", RoundToNearest(GetCvarFloat("sm_rlze_falldamage_scale", 0.25) * 100.0));
}

void AddZombieClassLines(Panel panel, TFClassType cls)
{
    switch (cls)
    {
        case TFClass_Scout:
        {
            AddInfoLine(panel, "- Fastest Zombie, but knocked back 10%% more.");
        }
        case TFClass_Soldier:
        {
            AddInfoLine(panel, "- Takes 15%% less knockback.");
        }
        case TFClass_Pyro:
        {
            AddInfoLine(panel, "- Takes 15%% less knockback.");
        }
        case TFClass_DemoMan:
        {
            AddInfoLine(panel, "- Takes 15%% less knockback. You keep your shield.");
        }
        case TFClass_Heavy:
        {
            AddInfoLine(panel, "- The tank: takes %d%% less knockback.", RoundToNearest((1.0 - GetCvarFloat("sm_rlze_kb_heavy_mult", 0.5)) * 100.0));
            AddInfoLine(panel, "- You keep your Sandvich / food.");
            if (GetCvarFloat("sm_rlze_zombie_drain_melee", 1.0) > 0.0)
            {
                AddInfoLine(panel, "- The GRU and other health-drain melees don't drain you.");
            }
            else
            {
                AddInfoLine(panel, "- The GRU and other health-drain melees become Fists.");
            }
        }
        case TFClass_Medic:
        {
            AddInfoLine(panel, "- Knocked back 10%% more.");
        }
        case TFClass_Sniper:
        {
            AddInfoLine(panel, "- Swing your melee at a wall to climb it: one boost every %.1fs,", GetCvarFloat("sm_rlze_sniper_climb_cooldown", 1.5));
            AddInfoLine(panel, "  up to %d before you have to land.", RoundToNearest(GetCvarFloat("sm_rlze_sniper_climb_max", 3.0)));
            AddInfoLine(panel, "- Knocked back 10%% more.");
        }
        case TFClass_Spy:
        {
            AddInfoLine(panel, "- You keep the Invis Watch / Dead Ringer (cloak lasts %d%% of normal).", RoundToNearest(g_cvCloakTimeScale.FloatValue * 100.0));
            AddInfoLine(panel, "- Knocked back 10%% more. A backstab infects at once;");
            AddInfoLine(panel, "  other hits take %d%% of a Survivor's overhealed HP.", RoundToNearest(GetCvarFloat("sm_rlze_infect_share_zspy", 0.50) * 100.0));
        }
    }
    AddInfoLine(panel, "- Zombies take no fall damage.");
}
