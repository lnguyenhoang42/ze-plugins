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

public Plugin myinfo =
{
    name        = "[Redline ZE] Combat, Knockback & Movement Physics",
    author      = RLZE_AUTHOR,
    description = "Redline ZE knockback scaling, Scout Atomizer jump cap, CS:S ladder movement, stun immunity, blast nerf, and infinite ammo.",
    version     = "1.3.9",
    url         = "https://github.com/redline-ze/ze-plugins"
};

ConVar g_cvKbScale;
ConVar g_cvKbHeavyMult;
ConVar g_cvKbSentryMult;
ConVar g_cvKbMaxHoriz;
ConVar g_cvKbUpwardLift;
ConVar g_cvBlastJumpScale;
ConVar g_cvBlastSelfDmgFloor;
ConVar g_cvBlastSelfDmgWall;
ConVar g_cvInfiniteAmmo;
ConVar g_cvScoutAtomizerOnly;
StringMap g_hCvarOriginals;
ConVar g_cvLadders;
ConVar g_cvLadderSpeed;
ConVar g_cvLadderStrafe;
ConVar g_cvSniperClimb;
ConVar g_cvAirblastCooldown;
ConVar g_cvFallDamageScale;
ConVar g_cvScoutSpeedScale;
ConVar g_cvFonBoostScale;
ConVar g_cvBowExplosion;
ConVar g_cvBowExplosionDmg;
ConVar g_cvBowExplosionRadius;

#define ITEM_FORCE_OF_NATURE       45
#define ITEM_FESTIVE_FORCE_NATURE  1078
#define BOW_EXPLOSION_SND          "weapons/explode1.wav"

float g_vLastSafePos[MAXPLAYERS + 1][VEC3_LEN];
bool  g_bHasSafePos[MAXPLAYERS + 1];
float g_flSafePosTime[MAXPLAYERS + 1];
#define STUCK_SAFEPOS_MAX_AGE      4.0
#define STUCK_SAFEPOS_MAX_DIST     256.0
float g_flNextStuckUse[MAXPLAYERS + 1];

#define STUCK_COOLDOWN             8.0
#define STUCK_SEARCH_MAX_RADIUS    192.0
#define STUCK_SEARCH_STEP          16.0
#define STUCK_SEARCH_ANGLES        12

float g_flFonPrevVel[MAXPLAYERS + 1][VEC3_LEN];
bool  g_bFonPending[MAXPLAYERS + 1];
float g_flScoutSpeedAttr[MAXPLAYERS + 1];   // "move speed bonus" value we put on the player (1.0 = none)

float g_flPreDamageVel[MAXPLAYERS + 1][VEC3_LEN];
bool  g_bBlastJumpPending[MAXPLAYERS + 1];
bool  g_bConfigsExecuted; // this map's server.cfg / map configs have run
int   g_iBlastPreHealth[MAXPLAYERS + 1];
float g_flBlastDmgCap[MAXPLAYERS + 1];
ConVar g_cvKamikazeKbScale;
ConVar g_cvKbApproachBrake;
ConVar g_cvLadderBrushName;
#define MAX_LADDER_BRUSHES 128
int   g_iLadderBrushRef[MAX_LADDER_BRUSHES];
int   g_iLadderBrushCount;
int   g_iSpawnPrimaryAmmo[MAXPLAYERS + 1];
int   g_iSpawnSecondaryAmmo[MAXPLAYERS + 1];
int   g_iAirJumpsUsed[MAXPLAYERS + 1];
int   g_iPrevButtons[MAXPLAYERS + 1];
bool  g_bOnLadder[MAXPLAYERS + 1];
float g_flLadderDetachUntil[MAXPLAYERS + 1];
float g_flNextSyringeStun[MAXPLAYERS + 1];
float g_flNextAirblast[MAXPLAYERS + 1];
float g_flPreNextSecondary[MAXPLAYERS + 1];   // weapon's next-secondary time before this tick's command
int   g_iPreAirblastWeapon[MAXPLAYERS + 1];
float g_flNextAirblastHint[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_hCvarOriginals = new StringMap();
    g_cvKbScale           = CreateConVar("sm_rlze_kb_scale", "10.0", "Base Zombie knockback multiplier per damage point.", _, true, 0.1, true, 20.0);
    g_cvKbHeavyMult       = CreateConVar("sm_rlze_kb_heavy_mult", "0.50", "Knockback multiplier on Zombie Heavy (0.50 = 50% resist).", _, true, 0.1, true, 2.0);
    g_cvKbSentryMult      = CreateConVar("sm_rlze_kb_sentry_mult", "0.35", "Knockback multiplier for Sentry Guns to prevent sky-launches.", _, true, 0.05, true, 2.0);
    g_cvKbMaxHoriz        = CreateConVar("sm_rlze_kb_max_speed", "950.0", "Maximum horizontal knockback speed on Zombies.", _, true, 150.0, true, 1200.0);
    g_cvKbUpwardLift      = CreateConVar("sm_rlze_kb_upward_lift", "165.0", "Small upward lift when knocking back grounded Zombies.", _, true, 0.0, true, 350.0);
    g_cvBlastJumpScale    = CreateConVar("sm_rlze_blastjump_scale", "0.40", "Multiplier applied to Survivor rocket/sticky jump impulse.", _, true, 0.1, true, 1.0);
    g_cvBlastSelfDmgFloor = CreateConVar("sm_rlze_blastjump_selfdmg_floor", "60", "Max self-damage of a Survivor rocket/sticky jump off the floor (explosion below the player). 0 = stock.", _, true, 0.0, true, 500.0);
    g_cvBlastSelfDmgWall  = CreateConVar("sm_rlze_blastjump_selfdmg_wall", "30", "Max self-damage of a Survivor rocket/sticky jump off a wall or ceiling. 0 = stock.", _, true, 0.0, true, 500.0);
    g_cvInfiniteAmmo      = CreateConVar("sm_rlze_infinite_ammo", "1", "Refill Survivor primary and secondary reserve ammo.", _, true, 0.0, true, 1.0);
    g_cvScoutAtomizerOnly = CreateConVar("sm_rlze_scout_atomizer_jump", "1", "Restrict Scout air-jump unless The Atomizer is equipped.", _, true, 0.0, true, 1.0);
    g_cvLadders           = CreateConVar("sm_rlze_ladders", "1", "Enable CS:S func_ladder climbing movement.", _, true, 0.0, true, 1.0);
    g_cvLadderSpeed       = CreateConVar("sm_rlze_ladder_speed", "310.0", "Vertical movement speed on CS:S func_ladders.", _, true, 100.0, true, 600.0);
    g_cvLadderStrafe      = CreateConVar("sm_rlze_ladder_strafe", "190.0", "Horizontal movement speed while strafing on ladders.", _, true, 0.0, true, 400.0);
    g_cvSniperClimb       = CreateConVar("sm_rlze_sniper_climb", "1", "Allow Zombie Snipers (not Humans) to wall-climb with melee swings.", _, true, 0.0, true, 1.0);
    g_cvAirblastCooldown  = CreateConVar("sm_rlze_airblast_cooldown", "3.5", "Minimum time between Human Pyro airblasts.", _, true, 0.5, true, 15.0);
    g_cvFallDamageScale   = CreateConVar("sm_rlze_falldamage_scale", "0.25", "Fall damage multiplier for Human Survivors (Zombies take none).", _, true, 0.0, true, 1.0);

    g_cvScoutSpeedScale    = CreateConVar("sm_rlze_scout_speed_scale", "0.85", "Speed multiplier for Human Scouts (1.0 = stock TF2 Scout speed).", _, true, 0.5, true, 1.5);
    g_cvFonBoostScale      = CreateConVar("sm_rlze_fon_boost_scale", "0.55", "Scales the upward self-push from Force-of-Nature shots while airborne (1.0 = stock).", _, true, 0.0, true, 1.0);
    g_cvBowExplosion       = CreateConVar("sm_rlze_bow_explosion", "1", "Human Huntsman / Fortified Compound arrows explode on impact.", _, true, 0.0, true, 1.0);
    g_cvBowExplosionDmg    = CreateConVar("sm_rlze_bow_explosion_damage", "90.0", "Explosion damage dealt to Zombies in radius by bow arrows.", _, true, 0.0, true, 500.0);
    g_cvBowExplosionRadius = CreateConVar("sm_rlze_bow_explosion_radius", "170.0", "Explosion radius of bow arrows in Hammer units.", _, true, 40.0, true, 500.0);

    g_cvKamikazeKbScale    = CreateConVar("sm_rlze_kamikaze_kb_scale", "0.25", "Knockback scale on Zombies hit by the Soldier Kamikaze taunt (1.0 = full 500-damage push).", _, true, 0.0, true, 1.0);
    g_cvKbApproachBrake    = CreateConVar("sm_rlze_kb_approach_brake", "1.0", "Share of a Zombie's run toward the shooter cancelled on each hit (1.0 = full stop, 0.75 = old value).", _, true, 0.0, true, 1.0);
    g_cvLadderBrushName    = CreateConVar("sm_rlze_ladder_brush_name", "ladder", "func_brush entities whose name contains this text act as climbable ladders (TF2 ZE maps like ze_metro use 'ze_ladder'). Empty = off.");

    AutoExecConfig(true, "redline_ze_combat");
    g_cvScoutAtomizerOnly.AddChangeHook(OnScoutAtomizerCvarChanged);

    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("teamplay_round_start", Event_RoundStartLadders, EventHookMode_PostNoCopy);

    CreateTimer(1.0, Timer_ScanLadderBrushes);
    CreateTimer(1.0, Timer_RefillHumanAmmo, _, TIMER_REPEAT);
    CreateTimer(0.5, Timer_RecordSafePositions, _, TIMER_REPEAT);

    RegConsoleCmd("sm_stuck", Command_Stuck, "Free yourself when stuck in a prop or wall.");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }
}

// Fail closed: without rlze_core (missing, failed, mid-reload) none of the combat rules apply.
bool IsRedlineEnabled()
{
    return (LibraryExists("redline_ze") && RLZE_IsEnabled());
}

// Scouts get 0 native air jumps; The Atomizer's own +1 air-dash attribute then gives exactly one
// (double jump). Setting the replicated cvar keeps client prediction in sync (no phantom 2nd jump).
void ApplyScoutAirDashCap()
{
    if (IsRedlineEnabled() && g_cvScoutAtomizerOnly.BoolValue)
    {
        RLZE_OverrideConVar(g_hCvarOriginals, "tf_scout_air_dash_count", "0");
    }
}

public void OnScoutAtomizerCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (convar.BoolValue)
    {
        ApplyScoutAirDashCap();
    }
    else
    {
        ConVar cvDash = FindConVar("tf_scout_air_dash_count");
        char orig[BUF_TINY];
        if (cvDash != null && g_hCvarOriginals.GetString("tf_scout_air_dash_count", orig, sizeof(orig)))
        {
            cvDash.SetString(orig);
            g_hCvarOriginals.Remove("tf_scout_air_dash_count");
        }
    }
}

public void OnPluginEnd()
{
    RLZE_RestoreConVars(g_hCvarOriginals);

    // Don't leave the Scout speed attribute on players after unload
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && FloatAbs(g_flScoutSpeedAttr[i] - 1.0) >= 0.001 && g_flScoutSpeedAttr[i] > 0.0)
        {
            SetPlayerSpeedAttribute(i, 1.0);
            g_flScoutSpeedAttr[i] = 1.0;
        }
    }
}

// rlze_core unloaded: put the server settings this module changed back (the Scout speed attribute
// drops by itself on the next think, since IsRedlineEnabled() is now false).
public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "redline_ze"))
    {
        RLZE_RestoreConVars(g_hCvarOriginals);
    }
}

public void OnLibraryAdded(const char[] name)
{
    // At boot rlze_core loads before server.cfg runs: wait for OnConfigsExecuted so the values we
    // remember as "pre-Redline" are the operator's, not engine defaults.
    if (StrEqual(name, "redline_ze") && g_bConfigsExecuted)
    {
        OnConfigsExecuted();
    }
}

public void OnConfigsExecuted()
{
    g_bConfigsExecuted = true;
    if (!IsRedlineEnabled())
    {
        RLZE_RestoreConVars(g_hCvarOriginals);
        return;
    }

    ApplyScoutAirDashCap();
    RLZE_OverrideConVar(g_hCvarOriginals, "tf_use_fixed_weaponspreads", "1");
}

public void OnClientPutInServer(int client)
{
    g_iSpawnPrimaryAmmo[client]   = 0;
    g_iSpawnSecondaryAmmo[client] = 0;
    g_iAirJumpsUsed[client]       = 0;
    g_iPrevButtons[client]        = 0;
    g_bOnLadder[client]          = false;
    g_flLadderDetachUntil[client] = 0.0;
    g_flNextSyringeStun[client] = 0.0;
    g_flNextAirblast[client] = 0.0;
    g_flNextAirblastHint[client] = 0.0;
    g_iPreAirblastWeapon[client] = -1;
    SetEntityGravity(client, 1.0);

    g_bFonPending[client]      = false;
    g_bBlastJumpPending[client] = false;
    g_flScoutSpeedAttr[client] = 1.0;
    g_bHasSafePos[client]      = false;
    g_flNextStuckUse[client]   = 0.0;

    SDKHook(client, SDKHook_OnTakeDamage, OnClientTakeDamage);
    SDKHook(client, SDKHook_OnTakeDamageAlive, OnClientTakeDamageAlive);
    SDKHook(client, SDKHook_OnTakeDamagePost, OnClientTakeDamagePost);
    SDKHook(client, SDKHook_PostThinkPost, OnClientPostThinkPost);
}

public void OnMapEnd()
{
    g_bConfigsExecuted = false;
}

public void OnMapStart()
{
    PrecacheSound(BOW_EXPLOSION_SND, true);
    CreateTimer(1.0, Timer_ScanLadderBrushes, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void Event_RoundStartLadders(Event event, const char[] name, bool dontBroadcast)
{
    CreateTimer(0.5, Timer_ScanLadderBrushes, _, TIMER_FLAG_NO_MAPCHANGE);
}

// TF2 has no func_ladder entity, so TF2-made ZE maps (ze_metro...) build ladders from func_brush
// entities named like "ze_ladder". Remember them so the ladder movement code can climb them.
public Action Timer_ScanLadderBrushes(Handle timer)
{
    g_iLadderBrushCount = 0;

    char pattern[BUF_SMALL];
    g_cvLadderBrushName.GetString(pattern, sizeof(pattern));
    if (pattern[0] == '\0')
    {
        return Plugin_Stop;
    }

    int found = 0;
    int ent = -1;
    char name[BUF_MED];
    while ((ent = FindEntityByClassname(ent, "func_brush")) != -1)
    {
        if (g_iLadderBrushCount >= MAX_LADDER_BRUSHES)
        {
            break;
        }
        GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
        if (name[0] != '\0' && StrContains(name, pattern, false) != -1)
        {
            g_iLadderBrushRef[g_iLadderBrushCount++] = EntIndexToEntRef(ent);
            found++;
        }
    }

    if (found > 0)
    {
        LogMessage("[Redline ZE] %d ladder brush(es) found on this map.", found);
    }
    return Plugin_Stop;
}

// ========================================================================
// !stuck - free players trapped in props / glitched into walls
// ========================================================================

public bool TraceFilter_StuckCheck(int entity, int contentsMask, any data)
{
    return entity > MaxClients && entity != data;
}

bool IsHullBlocked(int client, const float pos[VEC3_LEN])
{
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    GetEntPropVector(client, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(client, Prop_Send, "m_vecMaxs", maxs);

    Handle tr = TR_TraceHullFilterEx(pos, pos, mins, maxs, MASK_PLAYERSOLID, TraceFilter_StuckCheck, client);
    bool blocked = TR_DidHit(tr);
    delete tr;
    return blocked;
}

bool HasGroundBelow(int client, const float pos[VEC3_LEN])
{
    float down[VEC3_LEN];
    down[AXIS_X] = pos[AXIS_X];
    down[AXIS_Y] = pos[AXIS_Y];
    down[AXIS_Z] = pos[AXIS_Z] - 160.0;

    Handle tr = TR_TraceRayFilterEx(pos, down, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilter_StuckCheck, client);
    bool hit = TR_DidHit(tr);
    delete tr;
    return hit;
}

// The player's hull must be able to slide from `from` to `to` without hitting world / doors / props,
// so a free spot found on the far side of a wall or closed door is rejected.
bool HasClearPath(int client, const float from[VEC3_LEN], const float to[VEC3_LEN])
{
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    GetEntPropVector(client, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(client, Prop_Send, "m_vecMaxs", maxs);

    Handle tr = TR_TraceHullFilterEx(from, to, mins, maxs, MASK_PLAYERSOLID, TraceFilter_StuckCheck, client);
    bool clear = !TR_DidHit(tr) && !TR_StartSolid(tr);
    delete tr;
    return clear;
}

// Searched spots must be reachable from `anchor`, a point the player was standing on freely moments ago
bool FindFreeSpotNear(int client, const float origin[VEC3_LEN], const float anchor[VEC3_LEN], float dest[VEC3_LEN])
{
    float zOffsets[5] = { 0.0, 20.0, 40.0, 64.0, -20.0 };

    for (float radius = STUCK_SEARCH_STEP; radius <= STUCK_SEARCH_MAX_RADIUS; radius += STUCK_SEARCH_STEP)
    {
        for (int z = 0; z < sizeof(zOffsets); z++)
        {
            for (int a = 0; a < STUCK_SEARCH_ANGLES; a++)
            {
                float ang = (6.2831853 / float(STUCK_SEARCH_ANGLES)) * float(a);
                float cand[VEC3_LEN];
                cand[AXIS_X] = origin[AXIS_X] + (Cosine(ang) * radius);
                cand[AXIS_Y] = origin[AXIS_Y] + (Sine(ang) * radius);
                cand[AXIS_Z] = origin[AXIS_Z] + zOffsets[z];

                if (!IsHullBlocked(client, cand) && HasGroundBelow(client, cand)
                    && HasClearPath(client, anchor, cand))
                {
                    dest = cand;
                    return true;
                }
            }
        }
    }
    return false;
}

public Action Timer_RecordSafePositions(Handle timer)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i) || g_bOnLadder[i]
            || (GetEntityFlags(i) & FL_ONGROUND) == 0)
        {
            continue;
        }

        float pos[VEC3_LEN];
        GetClientAbsOrigin(i, pos);
        if (!IsHullBlocked(i, pos))
        {
            g_vLastSafePos[i] = pos;
            g_bHasSafePos[i]  = true;
            g_flSafePosTime[i] = GetGameTime();
        }
    }
    return Plugin_Continue;
}

public Action Command_Stuck(int client, int args)
{
    if (client < 1 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    if (!IsPlayerAlive(client))
    {
        PrintToChat(client, "%s \x07EBEBEBYou must be alive to use \x07FFD700!stuck\x07EBEBEB.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    float now = GetGameTime();
    if (now < g_flNextStuckUse[client])
    {
        PrintToChat(client, "%s \x07EBEBEB!stuck is on cooldown (\x07FFD700%.0fs\x07EBEBEB).", RLZE_CHAT_TAG, g_flNextStuckUse[client] - now);
        return Plugin_Handled;
    }

    float pos[VEC3_LEN];
    GetClientAbsOrigin(client, pos);
    if (!IsHullBlocked(client, pos))
    {
        PrintToChat(client, "%s \x07EBEBEBYou don't appear to be stuck. Try moving first, then use \x07FFD700!stuck\x07EBEBEB again.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    // Only a recent, nearby safe spot counts: it is on the player's own side of whatever trapped them.
    // Without one there is nothing to check a path against, so !stuck refuses rather than risk putting
    // the player through a door or wall (a Zombie pinched by a closing gate must not land behind it).
    bool safeUsable = g_bHasSafePos[client]
        && (now - g_flSafePosTime[client]) <= STUCK_SAFEPOS_MAX_AGE
        && GetVectorDistance(pos, g_vLastSafePos[client]) <= STUCK_SAFEPOS_MAX_DIST
        && !IsHullBlocked(client, g_vLastSafePos[client]);

    float dest[VEC3_LEN];
    bool found = false;
    if (safeUsable)
    {
        float anchor[VEC3_LEN];
        anchor = g_vLastSafePos[client];
        found = FindFreeSpotNear(client, pos, anchor, dest);
        if (!found)
        {
            dest  = anchor;
            found = true;
        }
    }

    if (!found)
    {
        PrintToChat(client, "%s \x07FF5050No safe spot found nearby. Ask an admin or wait for the next round.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    float stopVel[VEC3_LEN];
    TeleportEntity(client, dest, NULL_VECTOR, stopVel);
    g_flNextStuckUse[client] = now + STUCK_COOLDOWN;
    PrintToChat(client, "%s \x07EBEBEBYou have been freed.", RLZE_CHAT_TAG);
    return Plugin_Handled;
}

// Human Scouts: slow them through a real TF2 attribute instead of overwriting m_flMaxspeed.
// The attribute is networked, so the client predicts the same speed as the server (no rubber-banding).
// tf2attributes doesn't run on 64-bit servers, so it is added through VScript.
public void OnClientPostThinkPost(int client)
{
    float want = 1.0;
    if (IsPlayerAlive(client) && TF2_GetPlayerClass(client) == TFClass_Scout && IsRedlineEnabled()
        && !(LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client)))
    {
        want = g_cvScoutSpeedScale.FloatValue;
    }

    if (FloatAbs(want - g_flScoutSpeedAttr[client]) < 0.001)
    {
        return;
    }

    float prev = g_flScoutSpeedAttr[client];
    g_flScoutSpeedAttr[client] = want;
    SetPlayerSpeedAttribute(client, want);

    // TF2 recomputes max speed on its own schedule; scale the current value once so the change is immediate.
    float cur = GetEntPropFloat(client, Prop_Send, "m_flMaxspeed");
    if (IsPlayerAlive(client) && cur > 1.0 && prev > 0.0)
    {
        SetEntPropFloat(client, Prop_Send, "m_flMaxspeed", cur * want / prev);
    }
}

void SetPlayerSpeedAttribute(int client, float value)
{
    char code[96];
    if (FloatAbs(value - 1.0) < 0.001)
    {
        strcopy(code, sizeof(code), "self.RemoveCustomAttribute(\"move speed bonus\")");
    }
    else
    {
        FormatEx(code, sizeof(code), "self.AddCustomAttribute(\"move speed bonus\", %.3f, -1)", value);
    }
    SetVariantString(code);
    AcceptEntityInput(client, "RunScriptCode");
}

// Force-of-Nature: after a shot fired while airborne, cut the upward part of the self-knockback.
void HandleForceOfNature(int client, int buttons)
{
    if (g_bFonPending[client])
    {
        g_bFonPending[client] = false;
        float vel[VEC3_LEN];
        GetEntPropVector(client, Prop_Data, "m_vecVelocity", vel);
        float dz = vel[AXIS_Z] - g_flFonPrevVel[client][AXIS_Z];
        if (dz > 0.0)
        {
            vel[AXIS_Z] = g_flFonPrevVel[client][AXIS_Z] + (dz * g_cvFonBoostScale.FloatValue);
            TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, vel);
        }
    }

    if ((buttons & IN_ATTACK) == 0 || TF2_GetPlayerClass(client) != TFClass_Scout
        || (GetEntityFlags(client) & FL_ONGROUND) != 0)
    {
        return;
    }

    int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (weapon <= MaxClients || !IsValidEntity(weapon))
    {
        return;
    }

    int def = GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex");
    if ((def == ITEM_FORCE_OF_NATURE || def == ITEM_FESTIVE_FORCE_NATURE)
        && GetGameTime() >= GetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack"))
    {
        GetEntPropVector(client, Prop_Data, "m_vecVelocity", g_flFonPrevVel[client]);
        g_bFonPending[client] = true;
    }
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity > MaxClients && StrEqual(classname, "tf_projectile_arrow"))
    {
        SDKHook(entity, SDKHook_StartTouch, OnArrowStartTouch);
    }
}

public Action OnArrowStartTouch(int arrow, int other)
{
    if (!g_cvBowExplosion.BoolValue || !IsRedlineEnabled() || !LibraryExists("redline_ze"))
    {
        return Plugin_Continue;
    }

    int owner = GetEntPropEnt(arrow, Prop_Send, "m_hOwnerEntity");
    if (owner < 1 || owner > MaxClients || !IsClientInGame(owner) || !IsPlayerAlive(owner)
        || RLZE_IsPlayerZombie(owner) || other == owner)
    {
        return Plugin_Continue;
    }

    if (other > MaxClients)
    {
        char otherCls[BUF_MED];
        GetEntityClassname(other, otherCls, sizeof(otherCls));
        if (StrContains(otherCls, "trigger_") == 0 || StrContains(otherCls, "func_ladder") == 0)
        {
            return Plugin_Continue;
        }
    }

    int launcher = GetEntPropEnt(arrow, Prop_Send, "m_hOriginalLauncher");
    if (launcher <= MaxClients || !IsValidEntity(launcher))
    {
        return Plugin_Continue;
    }

    char wepCls[BUF_MED];
    GetEntityClassname(launcher, wepCls, sizeof(wepCls));
    if (!StrEqual(wepCls, "tf_weapon_compound_bow"))
    {
        return Plugin_Continue;
    }

    float pos[VEC3_LEN];
    GetEntPropVector(arrow, Prop_Send, "m_vecOrigin", pos);

    // The arrow sits on (or slightly in) the surface it hit: start the blast a few units back along
    // its flight path so the line-of-sight checks don't begin inside the wall.
    float vel[VEC3_LEN];
    GetEntPropVector(arrow, Prop_Data, "m_vecAbsVelocity", vel);
    if (GetVectorLength(vel) > 1.0)
    {
        NormalizeVector(vel, vel);
        for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
        {
            pos[axis] -= vel[axis] * 8.0;
        }
    }

    SDKUnhook(arrow, SDKHook_StartTouch, OnArrowStartTouch);
    DoBowExplosion(owner, launcher, pos);
    return Plugin_Continue;
}

// Only world / brush geometry blocks a blast (props and players don't), like a stock explosion
bool HasBlastLineOfSight(const float from[VEC3_LEN], const float to[VEC3_LEN])
{
    Handle tr = TR_TraceRayFilterEx(from, to, MASK_SOLID_BRUSHONLY, RayType_EndPoint, TraceFilter_BlastLos);
    bool clear = !TR_DidHit(tr);
    delete tr;
    return clear;
}

public bool TraceFilter_BlastLos(int entity, int contentsMask)
{
    return entity == 0 || entity > MaxClients;
}

void DoBowExplosion(int owner, int launcher, const float pos[VEC3_LEN])
{
    float radius = g_cvBowExplosionRadius.FloatValue;
    float dmg    = g_cvBowExplosionDmg.FloatValue;

    for (int z = 1; z <= MaxClients; z++)
    {
        if (!IsClientInGame(z) || !IsPlayerAlive(z) || !RLZE_IsPlayerZombie(z))
        {
            continue;
        }

        float zPos[VEC3_LEN];
        GetClientAbsOrigin(z, zPos);
        zPos[AXIS_Z] += 40.0;
        if (GetVectorDistance(pos, zPos) > radius || !HasBlastLineOfSight(pos, zPos))
        {
            continue;
        }

        SDKHooks_TakeDamage(z, owner, owner, dmg, DMG_BLAST, launcher, NULL_VECTOR, pos);
    }

    EmitSoundToAll(BOW_EXPLOSION_SND, SOUND_FROM_WORLD, SNDCHAN_AUTO, SNDLEVEL_NORMAL, SND_NOFLAGS, 0.8, SNDPITCH_NORMAL, -1, pos);

    int fx = CreateEntityByName("info_particle_system");
    if (fx != -1)
    {
        DispatchKeyValue(fx, "effect_name", "ExplosionCore_MidAir");
        TeleportEntity(fx, pos, NULL_VECTOR, NULL_VECTOR);
        DispatchSpawn(fx);
        ActivateEntity(fx);
        AcceptEntityInput(fx, "Start");
        SetVariantString("OnUser1 !self:Kill::1.5:1");
        AcceptEntityInput(fx, "AddOutput");
        AcceptEntityInput(fx, "FireUser1");
    }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int userid = event.GetInt("userid");
    int client = GetClientOfUserId(userid);
    if (client > 0)
    {
        ResetPlayerLadderState(client);
        g_iAirJumpsUsed[client] = 0;
        g_iPrevButtons[client] = 0;
        g_bHasSafePos[client] = false;
        g_flScoutSpeedAttr[client] = 0.0;   // force a re-check (apply or remove) on the next think
    }

    if (!IsRedlineEnabled())
    {
        return;
    }

    RequestFrame(Frame_SnapshotSpawnAmmo, userid);
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0)
    {
        ResetPlayerLadderState(client);
    }
}

public void OnClientDisconnect(int client)
{
    ResetPlayerLadderState(client);
}

void ResetPlayerLadderState(int client)
{
    if (client <= 0 || client > MaxClients)
    {
        return;
    }

    g_bOnLadder[client] = false;
    g_flLadderDetachUntil[client] = 0.0;
    if (IsClientInGame(client))
    {
        SetEntityGravity(client, 1.0);
    }
}

public void Frame_SnapshotSpawnAmmo(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return;
    }

    g_iAirJumpsUsed[client]     = 0;
    g_bOnLadder[client]         = false;
    g_flLadderDetachUntil[client] = 0.0;
    SetEntityGravity(client, 1.0);

    if (LibraryExists("redline_ze") && !RLZE_IsPlayerZombie(client))
    {
        g_iSpawnPrimaryAmmo[client]   = GetEntProp(client, Prop_Data, "m_iAmmo", 4, AMMO_SLOT_PRIMARY);
        g_iSpawnSecondaryAmmo[client] = GetEntProp(client, Prop_Data, "m_iAmmo", 4, AMMO_SLOT_SECONDARY);
    }
}

public Action Timer_RefillHumanAmmo(Handle timer)
{
    if (!g_cvInfiniteAmmo.BoolValue || !IsRedlineEnabled() || !LibraryExists("redline_ze") || !RLZE_IsRoundActive())
    {
        return Plugin_Continue;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i) || RLZE_IsPlayerZombie(i))
        {
            continue;
        }

        if (g_iSpawnPrimaryAmmo[i] > 0)
        {
            int curPri = GetEntProp(i, Prop_Data, "m_iAmmo", 4, AMMO_SLOT_PRIMARY);
            if (curPri < g_iSpawnPrimaryAmmo[i])
            {
                SetEntProp(i, Prop_Send, "m_iAmmo", g_iSpawnPrimaryAmmo[i], 4, AMMO_SLOT_PRIMARY);
            }
        }

        if (g_iSpawnSecondaryAmmo[i] > 0)
        {
            int curSec = GetEntProp(i, Prop_Data, "m_iAmmo", 4, AMMO_SLOT_SECONDARY);
            if (curSec < g_iSpawnSecondaryAmmo[i])
            {
                SetEntProp(i, Prop_Send, "m_iAmmo", g_iSpawnSecondaryAmmo[i], 4, AMMO_SLOT_SECONDARY);
            }
        }
    }

    return Plugin_Continue;
}

public Action OnPlayerRunCmd(int client, int &buttons)
{
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    Action runResult = HandleAirblastCooldown(client, buttons);

    if (!IsPlayerAlive(client))
    {
        if (g_bOnLadder[client])
        {
            ResetPlayerLadderState(client);
        }
        g_iPrevButtons[client] = buttons;
        return runResult;
    }

    if (IsRedlineEnabled() && g_cvFonBoostScale.FloatValue < 1.0
        && !(LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client)))
    {
        HandleForceOfNature(client, buttons);
    }

    bool wasOnLadder = g_bOnLadder[client];
    if (HandleLadderMovement(client, buttons))
    {
        g_iAirJumpsUsed[client] = 0;
        g_iPrevButtons[client] = buttons;
        return runResult;
    }

    if (wasOnLadder)
    {
        g_iAirJumpsUsed[client] = 0;
    }

    if (!g_cvScoutAtomizerOnly.BoolValue || !IsRedlineEnabled()
        || TF2_GetPlayerClass(client) != TFClass_Scout)
    {
        g_iPrevButtons[client] = buttons;
        return runResult;
    }

    bool onGround = (GetEntityFlags(client) & FL_ONGROUND) != 0;
    if (onGround || g_bOnLadder[client])
    {
        g_iAirJumpsUsed[client] = 0;
        g_iPrevButtons[client] = buttons;
        return runResult;
    }

    int melee = GetPlayerWeaponSlot(client, TFWeaponSlot_Melee);
    bool hasAtomizer = (melee != -1 && IsValidEntity(melee)
        && GetEntProp(melee, Prop_Send, "m_iItemDefinitionIndex") == ITEM_ATOMIZER);
    int maxAirJumps = hasAtomizer ? 1 : 0;

    if (g_iAirJumpsUsed[client] >= maxAirJumps)
    {
        SetEntProp(client, Prop_Send, "m_iAirDash", 10);
        if ((buttons & IN_JUMP) != 0)
        {
            buttons &= ~IN_JUMP;
            runResult = Plugin_Changed;
        }
    }
    else if ((buttons & IN_JUMP) != 0 && (g_iPrevButtons[client] & IN_JUMP) == 0)
    {
        g_iAirJumpsUsed[client]++;
        SetEntProp(client, Prop_Send, "m_iAirDash", 0);
    }

    g_iPrevButtons[client] = buttons;
    return runResult;
}

// Returns the Human Pyro's active airblast-capable weapon, or -1.
int GetAirblastWeapon(int client)
{
    if (!IsRedlineEnabled() || !LibraryExists("redline_ze") || !RLZE_IsRoundActive()
        || !IsPlayerAlive(client) || RLZE_IsPlayerZombie(client)
        || TF2_GetPlayerClass(client) != TFClass_Pyro)
    {
        return -1;
    }

    int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (weapon <= MaxClients || !IsValidEntity(weapon) || !HasEntProp(weapon, Prop_Send, "m_flNextSecondaryAttack"))
    {
        return -1;
    }

    char classname[BUF_MED];
    GetEntityClassname(weapon, classname, sizeof(classname));
    if (StrContains(classname, "tf_weapon_flamethrower", false) != 0
        && StrContains(classname, "tf_weapon_rocketlauncher_fireball", false) != 0)
    {
        return -1;
    }
    return weapon;
}

// Airblast cooldown, part 1 (before the weapon runs): while recharging, M2 is taken away.
// The cooldown itself starts in OnPlayerRunCmdPost, once an airblast has really happened: starting it
// here, before the weapon sees the press, would block the very airblast that started it.
Action HandleAirblastCooldown(int client, int &buttons)
{
    g_iPreAirblastWeapon[client] = -1;
    if ((buttons & IN_ATTACK2) == 0)
    {
        return Plugin_Continue;
    }

    int weapon = GetAirblastWeapon(client);
    if (weapon == -1)
    {
        return Plugin_Continue;
    }

    float now = GetGameTime();
    float nextUse = g_flNextAirblast[client];
    if (now < nextUse)
    {
        buttons &= ~IN_ATTACK2;
        if (now >= g_flNextAirblastHint[client])
        {
            PrintHintText(client, "Airblast recharging: %.1f seconds", nextUse - now);
            g_flNextAirblastHint[client] = now + 0.5;
        }
        return Plugin_Changed;
    }

    g_iPreAirblastWeapon[client] = weapon;
    g_flPreNextSecondary[client] = GetEntPropFloat(weapon, Prop_Send, "m_flNextSecondaryAttack");
    return Plugin_Continue;
}

// Airblast cooldown, part 2: the weapon pushed its own next-secondary time forward this tick, so an
// airblast just fired. Start our cooldown and line the weapon's timer up with it.
public void OnPlayerRunCmdPost(int client, int buttons)
{
    int weapon = g_iPreAirblastWeapon[client];
    if (weapon == -1)
    {
        return;
    }
    g_iPreAirblastWeapon[client] = -1;

    if (!IsClientInGame(client) || !IsValidEntity(weapon)
        || GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon") != weapon)
    {
        return;
    }

    float nextSecondary = GetEntPropFloat(weapon, Prop_Send, "m_flNextSecondaryAttack");
    if (nextSecondary <= g_flPreNextSecondary[client] + 0.01)
    {
        return; // no airblast this tick
    }

    float now = GetGameTime();
    float cooldown = g_cvAirblastCooldown.FloatValue;
    g_flNextAirblast[client] = now + cooldown;
    if (nextSecondary < now + cooldown)
    {
        SetEntPropFloat(weapon, Prop_Send, "m_flNextSecondaryAttack", now + cooldown);
    }
}

bool HandleLadderMovement(int client, int buttons)
{
    if (!g_cvLadders.BoolValue || !IsRedlineEnabled())
    {
        if (g_bOnLadder[client])
        {
            g_bOnLadder[client] = false;
            SetEntityGravity(client, 1.0);
        }
        return false;
    }

    float now = GetGameTime();
    if (now < g_flLadderDetachUntil[client])
    {
        return false;
    }

    float ladderNormal[VEC3_LEN];
    bool touchingLadder = IsPlayerTouchingLadder(client, ladderNormal);
    if (!touchingLadder)
    {
        if (g_bOnLadder[client])
        {
            g_bOnLadder[client] = false;
            SetEntityGravity(client, 1.0);
        }
        return false;
    }

    g_bOnLadder[client] = true;
    SetEntityGravity(client, 0.001);

    float eyeAngles[VEC3_LEN];
    float flatAngles[VEC3_LEN];
    float vecForward[VEC3_LEN];
    float vecRight[VEC3_LEN];
    GetClientEyeAngles(client, eyeAngles);
    flatAngles[AXIS_X] = 0.0;
    flatAngles[AXIS_Y] = eyeAngles[AXIS_Y];
    flatAngles[AXIS_Z] = 0.0;
    GetAngleVectors(flatAngles, vecForward, vecRight, NULL_VECTOR);

    float velocity[VEC3_LEN];
    GetEntPropVector(client, Prop_Data, "m_vecVelocity", velocity);

    if ((buttons & IN_JUMP) != 0)
    {
        ladderNormal[AXIS_Z] = 0.0;
        float normalLength = SquareRoot(
            ladderNormal[AXIS_X] * ladderNormal[AXIS_X]
            + ladderNormal[AXIS_Y] * ladderNormal[AXIS_Y]
        );

        if (normalLength < 0.01)
        {
            ladderNormal[AXIS_X] = -vecForward[AXIS_X];
            ladderNormal[AXIS_Y] = -vecForward[AXIS_Y];
            normalLength = SquareRoot(
                ladderNormal[AXIS_X] * ladderNormal[AXIS_X]
                + ladderNormal[AXIS_Y] * ladderNormal[AXIS_Y]
            );
        }

        if (normalLength < 0.01)
        {
            ladderNormal[AXIS_X] = 1.0;
            ladderNormal[AXIS_Y] = 0.0;
            normalLength = 1.0;
        }

        ladderNormal[AXIS_X] /= normalLength;
        ladderNormal[AXIS_Y] /= normalLength;

        velocity[AXIS_X] = ladderNormal[AXIS_X] * 210.0;
        velocity[AXIS_Y] = ladderNormal[AXIS_Y] * 210.0;
        velocity[AXIS_Z] = 240.0;

        TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
        g_bOnLadder[client] = false;
        SetEntityGravity(client, 1.0);
        g_flLadderDetachUntil[client] = now + 0.28;
        return true;
    }

    float climbSpeed = 0.0;
    bool moveForward = (buttons & IN_FORWARD) != 0;
    bool moveBack = (buttons & IN_BACK) != 0;
    if (moveForward && !moveBack)
    {
        climbSpeed = g_cvLadderSpeed.FloatValue;
    }
    else if (moveBack && !moveForward)
    {
        climbSpeed = -g_cvLadderSpeed.FloatValue;
    }

    if (eyeAngles[AXIS_X] > 35.0)
    {
        climbSpeed *= -1.0;
    }

    bool strafeLeft = (buttons & IN_MOVELEFT) != 0;
    bool strafeRight = (buttons & IN_MOVERIGHT) != 0;
    if (strafeLeft != strafeRight)
    {
        float strafeSpeed = g_cvLadderStrafe.FloatValue;
        float direction = strafeRight ? 1.0 : -1.0;
        velocity[AXIS_X] = vecRight[AXIS_X] * strafeSpeed * direction;
        velocity[AXIS_Y] = vecRight[AXIS_Y] * strafeSpeed * direction;
    }
    else
    {
        velocity[AXIS_X] *= 0.20;
        velocity[AXIS_Y] *= 0.20;
    }

    velocity[AXIS_Z] = climbSpeed;
    TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
    return true;
}

bool IsPlayerTouchingLadder(int client, float ladderNormal[VEC3_LEN])
{
    float origin[VEC3_LEN];
    float end[VEC3_LEN];
    float eyeAngles[VEC3_LEN];
    float flatAngles[VEC3_LEN];
    float vecForward[VEC3_LEN];
    float hullMins[VEC3_LEN];
    float hullMaxs[VEC3_LEN];

    GetClientAbsOrigin(client, origin);
    GetClientMins(client, hullMins);
    GetClientMaxs(client, hullMaxs);

    hullMins[AXIS_X] -= 4.0;
    hullMins[AXIS_Y] -= 4.0;
    hullMins[AXIS_Z] += 2.0;
    hullMaxs[AXIS_X] += 4.0;
    hullMaxs[AXIS_Y] += 4.0;

    GetClientEyeAngles(client, eyeAngles);
    flatAngles[AXIS_X] = 0.0;
    flatAngles[AXIS_Y] = eyeAngles[AXIS_Y];
    flatAngles[AXIS_Z] = 0.0;
    GetAngleVectors(flatAngles, vecForward, NULL_VECTOR, NULL_VECTOR);

    end[AXIS_X] = origin[AXIS_X] + (vecForward[AXIS_X] * 4.0);
    end[AXIS_Y] = origin[AXIS_Y] + (vecForward[AXIS_Y] * 4.0);
    end[AXIS_Z] = origin[AXIS_Z];

    Handle trace = TR_TraceHullFilterEx(
        origin,
        end,
        hullMins,
        hullMaxs,
        CONTENTS_LADDER,
        TraceFilter_WorldOnly,
        client
    );

    bool hit = (TR_DidHit(trace) || TR_StartSolid(trace));
    if (hit)
    {
        TR_GetPlaneNormal(trace, ladderNormal);
    }
    delete trace;

    if (!hit)
    {
        hit = IsTouchingLadderBrush(origin, end, hullMins, hullMaxs, ladderNormal);
    }
    return hit;
}

// Named func_brush ladders: clip the player hull against each ladder brush on its own. A filtered world
// trace is not enough, because the engine always tests world geometry and every wall would count.
bool IsTouchingLadderBrush(const float origin[VEC3_LEN], const float end[VEC3_LEN], const float hullMins[VEC3_LEN], const float hullMaxs[VEC3_LEN], float ladderNormal[VEC3_LEN])
{
    for (int i = 0; i < g_iLadderBrushCount; i++)
    {
        int brush = EntRefToEntIndex(g_iLadderBrushRef[i]);
        if (brush == INVALID_ENT_REFERENCE || !IsValidEntity(brush))
        {
            continue;
        }

        float brushPos[VEC3_LEN];
        GetEntPropVector(brush, Prop_Data, "m_vecAbsOrigin", brushPos);
        if (GetVectorDistance(origin, brushPos) > 600.0)
        {
            continue;
        }

        Handle trace = TR_ClipRayHullToEntityEx(origin, end, hullMins, hullMaxs, MASK_PLAYERSOLID, brush);
        bool hit = (TR_DidHit(trace) || TR_StartSolid(trace));
        if (hit)
        {
            TR_GetPlaneNormal(trace, ladderNormal);
        }
        delete trace;

        if (hit)
        {
            return true;
        }
    }
    return false;
}

public bool TraceFilter_WorldOnly(int entity, int contentsMask, any data)
{
    if (entity == 0)
    {
        return true;
    }

    // CS:S func_ladder brush entities are not world entity 0; include only those
    // ladder volumes while excluding players and unrelated moving entities.
    if (entity > MaxClients && IsValidEntity(entity))
    {
        char classname[BUF_SMALL];
        GetEntityClassname(entity, classname, sizeof(classname));
        return StrEqual(classname, "func_ladder", false);
    }

    return false;
}

// Floor jump = the explosion is mostly below the player's center; anything else is a wall/ceiling jump.
bool IsFloorBlast(int client, const float blastPos[VEC3_LEN])
{
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    float center[VEC3_LEN];
    GetClientAbsOrigin(client, center);
    GetClientMins(client, mins);
    GetClientMaxs(client, maxs);
    center[AXIS_Z] += (mins[AXIS_Z] + maxs[AXIS_Z]) * 0.5;

    float dir[VEC3_LEN];
    SubtractVectors(center, blastPos, dir);
    if (GetVectorLength(dir) < 1.0)
    {
        return true;
    }
    NormalizeVector(dir, dir);
    return dir[AXIS_Z] > 0.6;
}

bool IsSurvivorSafe(int client)
{
    return !(LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client));
}

public Action OnClientTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[VEC3_LEN], float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsRedlineEnabled() || !IsPlayerAlive(victim))
    {
        return Plugin_Continue;
    }

    // Blast-jump nerf applies on every ZE map at all times (also while waiting for players),
    // otherwise stock rocket / sticky jumps skip whole map sections.
    if (victim == attacker && IsSurvivorSafe(victim) && (damagetype & DMG_BLAST) != 0)
    {
        GetEntPropVector(victim, Prop_Data, "m_vecVelocity", g_flPreDamageVel[victim]);
        g_bBlastJumpPending[victim] = true;

        // Self-damage is capped by refunding health after the hit (see Post), so TF2's own
        // self-damage reduction and the jump push stay stock before our impulse scale.
        g_iBlastPreHealth[victim] = GetClientHealth(victim);
        g_flBlastDmgCap[victim] = IsFloorBlast(victim, damagePosition) ? g_cvBlastSelfDmgFloor.FloatValue : g_cvBlastSelfDmgWall.FloatValue;
        // A hit that would kill is clamped in OnClientTakeDamageAlive, which sees the damage after
        // TF2's self-damage reduction and falloff (this hook only sees the raw value).
        return Plugin_Continue;
    }

    if (!LibraryExists("redline_ze") || !RLZE_IsRoundActive())
    {
        return Plugin_Continue;
    }

    if (attacker == 0 && (damagetype & DMG_FALL) != 0)
    {
        if (RLZE_IsPlayerZombie(victim))
        {
            damage = 0.0;
            return Plugin_Handled;
        }

        damage *= g_cvFallDamageScale.FloatValue;
        return Plugin_Changed;
    }

    if (RLZE_IsPlayerZombie(victim) && attacker >= 1 && attacker <= MaxClients && attacker != victim && !RLZE_IsPlayerZombie(attacker))
    {
        damagetype |= DMG_PREVENT_PHYSICS_FORCE;
        return Plugin_Changed;
    }

    return Plugin_Continue;
}

// A self-blast that would kill never reaches the Post refund (the victim is dead by then), so clamp
// it here, on the final damage. Only truly lethal hits lose a bit of push; other jumps stay stock.
public Action OnClientTakeDamageAlive(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
    if (!g_bBlastJumpPending[victim] || victim != attacker || (damagetype & DMG_BLAST) == 0)
    {
        return Plugin_Continue;
    }

    float cap = g_flBlastDmgCap[victim];
    if (cap > 0.0 && damage > cap && damage >= float(GetClientHealth(victim)))
    {
        damage = cap;
        return Plugin_Changed;
    }
    return Plugin_Continue;
}

public void OnClientTakeDamagePost(int victim,int attacker, int inflictor, float damage, int damagetype, int weapon, const float damageForce[VEC3_LEN], const float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsRedlineEnabled() || !IsPlayerAlive(victim))
    {
        g_bBlastJumpPending[victim] = false;
        return;
    }

    // Scale the self-blast impulse even when the jump dealt 0 damage (Uber, Gunboats rounding...)
    if (g_bBlastJumpPending[victim] && victim == attacker && (damagetype & DMG_BLAST) != 0)
    {
        g_bBlastJumpPending[victim] = false;
        float postVel[VEC3_LEN];
        float scaledVel[VEC3_LEN];
        GetEntPropVector(victim, Prop_Data, "m_vecVelocity", postVel);

        float scale = g_cvBlastJumpScale.FloatValue;
        scaledVel[AXIS_X] = g_flPreDamageVel[victim][AXIS_X] + (postVel[AXIS_X] - g_flPreDamageVel[victim][AXIS_X]) * scale;
        scaledVel[AXIS_Y] = g_flPreDamageVel[victim][AXIS_Y] + (postVel[AXIS_Y] - g_flPreDamageVel[victim][AXIS_Y]) * scale;
        scaledVel[AXIS_Z] = g_flPreDamageVel[victim][AXIS_Z] + (postVel[AXIS_Z] - g_flPreDamageVel[victim][AXIS_Z]) * scale;

        TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, scaledVel);

        int cap = RoundToCeil(g_flBlastDmgCap[victim]);
        int lost = g_iBlastPreHealth[victim] - GetClientHealth(victim);
        if (cap > 0 && lost > cap)
        {
            SetEntityHealth(victim, g_iBlastPreHealth[victim] - cap);
        }
        return;
    }
    g_bBlastJumpPending[victim] = false;

    if (!LibraryExists("redline_ze") || !RLZE_IsRoundActive() || damage <= 0.0)
    {
        return;
    }

    if (!RLZE_IsPlayerZombie(victim) || attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker) || RLZE_IsPlayerZombie(attacker))
    {
        return;
    }

    // Soldier Kamikaze: 500 damage would fling Zombies across the map, keep its push small
    float kbDamage = (damagecustom == TF_CUSTOM_TAUNT_GRENADE) ? damage * g_cvKamikazeKbScale.FloatValue : damage;
    ApplyZombieKnockback(victim, attacker, inflictor, weapon, kbDamage);
    TryApplyWeaponStun(victim, attacker, weapon, inflictor);
}

void ApplyZombieKnockback(int victim, int attacker, int inflictor, int weapon, float damage)
{
    float srcPos[VEC3_LEN];
    float dstPos[VEC3_LEN];
    GetClientAbsOrigin(victim, dstPos);
    dstPos[AXIS_Z] += 40.0;

    bool isSentry = false;
    if (inflictor > MaxClients && IsValidEntity(inflictor))
    {
        char infClass[BUF_MED];
        GetEntityClassname(inflictor, infClass, sizeof(infClass));
        if (StrContains(infClass, "obj_sentrygun", false) == 0)
        {
            isSentry = true;
        }
        GetEntPropVector(inflictor, Prop_Send, "m_vecOrigin", srcPos);
    }
    else
    {
        GetClientEyePosition(attacker, srcPos);
    }

    float dir[VEC3_LEN];
    MakeVectorFromPoints(srcPos, dstPos, dir);
    dir[AXIS_Z] = 0.0;
    NormalizeVector(dir, dir);

    float classMult = GetZombieClassKbMultiplier(TF2_GetPlayerClass(victim));
    float wepMult   = GetWeaponKbMultiplier(weapon, isSentry);
    float pushForce = damage * g_cvKbScale.FloatValue * classMult * wepMult;

    float curVel[VEC3_LEN];
    GetEntPropVector(victim, Prop_Data, "m_vecVelocity", curVel);

    float approachDot = curVel[AXIS_X] * dir[AXIS_X] + curVel[AXIS_Y] * dir[AXIS_Y];
    if (approachDot < 0.0)
    {
        curVel[AXIS_X] -= approachDot * g_cvKbApproachBrake.FloatValue * dir[AXIS_X];
        curVel[AXIS_Y] -= approachDot * g_cvKbApproachBrake.FloatValue * dir[AXIS_Y];
    }

    curVel[AXIS_X] += dir[AXIS_X] * pushForce;
    curVel[AXIS_Y] += dir[AXIS_Y] * pushForce;

    float horizSpeed = SquareRoot(curVel[AXIS_X] * curVel[AXIS_X] + curVel[AXIS_Y] * curVel[AXIS_Y]);
    float maxHoriz = g_cvKbMaxHoriz.FloatValue;
    if (horizSpeed > maxHoriz && horizSpeed > 0.0)
    {
        float ratio = maxHoriz / horizSpeed;
        curVel[AXIS_X] *= ratio;
        curVel[AXIS_Y] *= ratio;
    }

    if ((GetEntityFlags(victim) & FL_ONGROUND) != 0 && !isSentry && pushForce > 60.0)
    {
        curVel[AXIS_Z] = FloatMax(curVel[AXIS_Z], g_cvKbUpwardLift.FloatValue * classMult);
    }

    TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, curVel);
}

float GetZombieClassKbMultiplier(TFClassType cls)
{
    switch (cls)
    {
        case TFClass_Heavy:
        {
            return g_cvKbHeavyMult.FloatValue;
        }
        case TFClass_Soldier, TFClass_DemoMan, TFClass_Pyro:
        {
            return 0.85;
        }
        case TFClass_Scout, TFClass_Spy, TFClass_Medic, TFClass_Sniper:
        {
            return 1.10;
        }
    }
    return 1.0;
}

float GetWeaponKbMultiplier(int weapon, bool isSentry)
{
    if (isSentry)
    {
        return g_cvKbSentryMult.FloatValue;
    }

    if (weapon <= MaxClients || !IsValidEntity(weapon))
    {
        return 1.0;
    }

    if (HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex"))
    {
        int defIdx = GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex");
        if (defIdx == ITEM_FORCE_A_NATURE)
        {
            return 1.40;
        }
    }

    char wepClass[BUF_MED];
    GetEntityClassname(weapon, wepClass, sizeof(wepClass));
    if (StrContains(wepClass, "tf_weapon_knife", false) == 0 || StrContains(wepClass, "tf_weapon_shovel", false) == 0 || StrContains(wepClass, "tf_weapon_club", false) == 0 || StrContains(wepClass, "tf_weapon_bottle", false) == 0)
    {
        return 1.75;
    }

    return 1.0;
}

void TryApplyWeaponStun(int victim, int attacker, int weapon, int inflictor)
{
    bool syringeHit = false;
    char classname[BUF_MED];

    if (weapon > MaxClients && IsValidEntity(weapon))
    {
        GetEntityClassname(weapon, classname, sizeof(classname));
        syringeHit = StrContains(classname, "tf_weapon_syringegun", false) == 0;
    }

    if (!syringeHit && inflictor > MaxClients && IsValidEntity(inflictor))
    {
        GetEntityClassname(inflictor, classname, sizeof(classname));
        syringeHit = StrEqual(classname, "tf_projectile_syringe", false);
    }

    if (!syringeHit)
    {
        return;
    }

    float velocity[VEC3_LEN];
    GetEntPropVector(victim, Prop_Data, "m_vecVelocity", velocity);
    velocity[AXIS_X] *= 0.15;
    velocity[AXIS_Y] *= 0.15;
    TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, velocity);

    float now = GetGameTime();
    if (now >= g_flNextSyringeStun[victim])
    {
        TF2_StunPlayer(victim, 0.35, 0.75, TF_STUNFLAG_SLOWDOWN, attacker);
        g_flNextSyringeStun[victim] = now + 0.25;
    }
}


public Action TF2_CalcIsAttackCritical(int client, int weapon, char[] weaponname, bool &result)
{
    if (!g_cvSniperClimb.BoolValue || !IsRedlineEnabled() || !LibraryExists("redline_ze")
        || !IsClientInGame(client) || !IsPlayerAlive(client) || !RLZE_IsPlayerZombie(client)
        || TF2_GetPlayerClass(client) != TFClass_Sniper
        || weapon != GetPlayerWeaponSlot(client, TFWeaponSlot_Melee))
    {
        return Plugin_Continue;
    }

    float eyePos[VEC3_LEN];
    float eyeAngles[VEC3_LEN];
    float vecForward[VEC3_LEN];
    float end[VEC3_LEN];
    GetClientEyePosition(client, eyePos);
    GetClientEyeAngles(client, eyeAngles);
    GetAngleVectors(eyeAngles, vecForward, NULL_VECTOR, NULL_VECTOR);

    for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
    {
        end[axis] = eyePos[axis] + (vecForward[axis] * 75.0);
    }

    Handle trace = TR_TraceRayFilterEx(
        eyePos,
        end,
        MASK_PLAYERSOLID_BRUSHONLY,
        RayType_EndPoint,
        TraceFilter_SniperClimb,
        client
    );

    bool hit = TR_DidHit(trace);
    delete trace;
    if (hit)
    {
        RequestFrame(Frame_ApplySniperClimb, GetClientUserId(client));
    }

    return Plugin_Continue;
}

public bool TraceFilter_SniperClimb(int entity, int contentsMask, any data)
{
    return !(entity >= 1 && entity <= MaxClients);
}

public void Frame_ApplySniperClimb(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client)
        || TF2_GetPlayerClass(client) != TFClass_Sniper
        || !LibraryExists("redline_ze") || !RLZE_IsPlayerZombie(client))
    {
        return;
    }

    float velocity[VEC3_LEN];
    GetEntPropVector(client, Prop_Data, "m_vecVelocity", velocity);
    velocity[AXIS_Z] = 480.0;
    TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
}

float FloatMax(float a, float b)
{
    return (a > b) ? a : b;
}
