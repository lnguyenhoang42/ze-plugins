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
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

ConVar g_cvKbScale;
ConVar g_cvKbHeavyMult;
ConVar g_cvKbSentryMult;
ConVar g_cvKbMaxHoriz;
ConVar g_cvKbUpwardLift;
ConVar g_cvBlastJumpScale;
ConVar g_cvSizePushFix;
ConVar g_cvKbBurstMin;
ConVar g_cvBowSelfDamage;
ConVar g_cvWhipSelfOnly;
ConVar g_cvWhipEnemyBoost;
ConVar g_cvBlastSelfDmgFloor;
ConVar g_cvBlastSelfDmgWall;
ConVar g_cvInfiniteAmmo;
ConVar g_cvScoutAtomizerOnly;
StringMap g_hCvarOriginals;
ConVar g_cvLadders;
ConVar g_cvLadderSpeed;
ConVar g_cvLadderStrafe;
ConVar g_cvSniperClimb;
ConVar g_cvSniperClimbCooldown;
ConVar g_cvSniperClimbMax;
ConVar g_cvSniperClimbSpeed;
ConVar g_cvAirblastCooldown;
ConVar g_cvFallDamageScale;
ConVar g_cvScoutSpeedScale;
ConVar g_cvFonBoostScale;
ConVar g_cvSoldierAirControl;
ConVar g_cvDemoAirControl;
ConVar g_cvDemoTrimpAirStop;
ConVar g_cvTideTurnerTurnRate;
ConVar g_cvBowExplosion;
ConVar g_cvBowExplosionDmg;
ConVar g_cvBowExplosionRadius;
ConVar g_cvBowExplosionKb;
ConVar g_cvBowJumpForce;
ConVar g_cvKbBlastMult;
ConVar g_cvKbStunTime;
ConVar g_cvKbStunSlow;
ConVar g_cvRemoveDeathDrops;

#define ITEM_FORCE_OF_NATURE       45
#define ITEM_FESTIVE_FORCE_NATURE  1078
#define ITEM_DISCIPLINARY_ACTION   447
#define ITEM_TIDE_TURNER           1099
#define BOW_EXPLOSION_SND          "weapons/explode1.wav"
// A shield charge is at least 750 HU/s; require a clear upward launch to distinguish a trimp from a jump.
#define DEMO_TRIMP_ARM_SPEED       700.0
#define DEMO_TRIMP_MIN_UP_SPEED    350.0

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
float g_flAirControlAttr[MAXPLAYERS + 1];   // "mod_air_control_blast_jump" value we put on the player (1.0 = none)
bool  g_bDemoTrimpArmed[MAXPLAYERS + 1];
bool  g_bDemoTrimpStopped[MAXPLAYERS + 1];
float g_flTideTurnerLastYaw[MAXPLAYERS + 1];
bool  g_bTideTurnerYawReady[MAXPLAYERS + 1];
int   g_iDemoShieldDef[MAXPLAYERS + 1] = {-1, ...};   // shield item index, refreshed per loadout (-1 = none)

float g_flPreDamageVel[MAXPLAYERS + 1][VEC3_LEN];
bool  g_bBlastJumpPending[MAXPLAYERS + 1];
bool  g_bSizePushPending[MAXPLAYERS + 1];
float g_flSizePreVel[MAXPLAYERS + 1][VEC3_LEN];
float g_flSizePreBoxVolume[MAXPLAYERS + 1];  // collision box volume TF2 uses for the push (scaled, ducked or not)
bool  g_bSizePreDucked[MAXPLAYERS + 1];
bool  g_bSizePreOnGround[MAXPLAYERS + 1];
bool  g_bZombieHitPending[MAXPLAYERS + 1];   // Survivor hit on a Zombie: our knockback is the only push it gets
float g_flLastWhipSwing[MAXPLAYERS + 1];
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
float g_flNextKbStun[MAXPLAYERS + 1];
float g_flNextSniperClimb[MAXPLAYERS + 1];
int   g_iSniperClimbsInAir[MAXPLAYERS + 1];

// Knockback burst: rapid small hits (minigun bullets, shotgun pellets) each push too little to lift a
// Zombie off the floor or slow it, so they only cancelled its run and pinned it in place. Their pushes
// are summed over a short, decaying window and the pop / slow use that sum instead of the single hit.
#define KB_BURST_WINDOW 0.30

// TF2 damage push (tf_player.cpp DamageForce): damage x (STOCK_HULL_VOLUME / own box volume) x force, capped.
#define STOCK_HULL_VOLUME        188928.0   // 48 x 48 x 82, standing stock player
#define STOCK_DUCK_HULL_VOLUME   142848.0   // 48 x 48 x 62, ducked stock player
#define STOCK_SELF_DUCK_VOLUME   126720.0   // 48 x 48 x 55, what TF2 uses for a ducked player's own blast
#define DAMAGE_FORCE_CAP         1000.0
float g_flKbBurst[MAXPLAYERS + 1];
float g_flKbBurstTime[MAXPLAYERS + 1];
float g_vLadderNormal[MAXPLAYERS + 1][VEC3_LEN];
bool  g_bHasLadderNormal[MAXPLAYERS + 1];
bool  g_bInBowBlast;   // bow explosion damage in progress: its push is applied by DoBowExplosion itself
float g_flNextAirblast[MAXPLAYERS + 1];
float g_flPreNextSecondary[MAXPLAYERS + 1];   // weapon's next-secondary time before this tick's command
int   g_iPreAirblastWeapon[MAXPLAYERS + 1];
float g_flNextAirblastHint[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_hCvarOriginals = new StringMap();
    g_cvKbScale           = CreateConVar("sm_rlze_kb_scale", "14.0", "Base Zombie knockback multiplier per damage point.", _, true, 0.1, true, 20.0);
    g_cvKbHeavyMult       = CreateConVar("sm_rlze_kb_heavy_mult", "0.50", "Knockback multiplier on Zombie Heavy (0.50 = 50% resist).", _, true, 0.1, true, 2.0);
    g_cvKbSentryMult      = CreateConVar("sm_rlze_kb_sentry_mult", "0.35", "Knockback multiplier for Sentry Guns to prevent sky-launches.", _, true, 0.05, true, 2.0);
    g_cvKbMaxHoriz        = CreateConVar("sm_rlze_kb_max_speed", "950.0", "Maximum horizontal knockback speed on Zombies.", _, true, 150.0, true, 1200.0);
    g_cvKbUpwardLift      = CreateConVar("sm_rlze_kb_upward_lift", "200.0", "Small upward pop (speed) when knocking back grounded Zombies. It lifts them off the floor so ground friction can't eat the push; below ~150 they stay glued to the floor.", _, true, 0.0, true, 350.0);
    g_cvBlastJumpScale    = CreateConVar("sm_rlze_blastjump_scale", "1.0", "Extra multiplier on Survivor rocket/sticky jump speed, on top of the player-size fix (1.0 = stock TF2; 0.75 = about 56% of stock jump height, to keep stage skips in check).", _, true, 0.1, true, 1.0);
    g_cvSizePushFix       = CreateConVar("sm_rlze_size_push_fix", "1", "TF2 pushes a smaller player harder (push = damage x standard hull volume / own hull volume), so at sm_rlze_player_scale 0.72 every blast or hit pushed ~2.7x stock. 1 = scale pushes back to stock size (self blasts on both teams incl. the Caber, hits from other players).", _, true, 0.0, true, 1.0);
    g_cvKbBurstMin        = CreateConVar("sm_rlze_kb_burst_min", "30.0", "Knockback (summed over 0.3 s) a grounded Zombie needs before it gets the upward pop and the short slow. Lower = scattered hits (minigun spray) still lift and slow it.", _, true, 0.0, true, 500.0);
    g_cvBowSelfDamage     = CreateConVar("sm_rlze_bow_self_damage", "15.0", "Damage a Survivor Sniper takes from their own exploding arrow when it catches them (halved at the edge of the blast). 0 = none.", _, true, 0.0, true, 200.0);
    g_cvWhipSelfOnly      = CreateConVar("sm_rlze_whip_self_only", "1", "Disciplinary Action: only the player swinging it gets the speed boost (teammates they hit don't), and hitting an enemy boosts them too.", _, true, 0.0, true, 1.0);
    g_cvWhipEnemyBoost    = CreateConVar("sm_rlze_whip_enemy_boost_time", "3.6", "Seconds of speed boost the whip gives its user for hitting an enemy (stock self boost on a teammate hit is 3.6 s). 0 = none.", _, true, 0.0, true, 10.0);
    g_cvBlastSelfDmgFloor = CreateConVar("sm_rlze_blastjump_selfdmg_floor", "60", "Max self-damage of a Survivor rocket/sticky jump off the floor (explosion below the player). 0 = stock.", _, true, 0.0, true, 500.0);
    g_cvBlastSelfDmgWall  = CreateConVar("sm_rlze_blastjump_selfdmg_wall", "30", "Max self-damage of a Survivor rocket/sticky jump off a wall or ceiling. 0 = stock.", _, true, 0.0, true, 500.0);
    g_cvInfiniteAmmo      = CreateConVar("sm_rlze_infinite_ammo", "1", "Refill Survivor primary and secondary reserve ammo.", _, true, 0.0, true, 1.0);
    g_cvScoutAtomizerOnly = CreateConVar("sm_rlze_scout_atomizer_jump", "1", "Restrict Scout air-jump unless The Atomizer is equipped.", _, true, 0.0, true, 1.0);
    g_cvLadders           = CreateConVar("sm_rlze_ladders", "1", "Enable CS:S func_ladder climbing movement.", _, true, 0.0, true, 1.0);
    g_cvLadderSpeed       = CreateConVar("sm_rlze_ladder_speed", "310.0", "Vertical movement speed on CS:S func_ladders.", _, true, 100.0, true, 600.0);
    g_cvLadderStrafe      = CreateConVar("sm_rlze_ladder_strafe", "190.0", "Horizontal movement speed while strafing on ladders.", _, true, 0.0, true, 400.0);
    g_cvSniperClimb       = CreateConVar("sm_rlze_sniper_climb", "1", "Allow Zombie Snipers (not Humans) to wall-climb with melee swings.", _, true, 0.0, true, 1.0);
    g_cvSniperClimbCooldown = CreateConVar("sm_rlze_sniper_climb_cooldown", "1.5", "Seconds between two Zombie Sniper wall-climb boosts.", _, true, 0.0, true, 10.0);
    g_cvSniperClimbMax    = CreateConVar("sm_rlze_sniper_climb_max", "3", "Wall-climb boosts a Zombie Sniper gets before touching the ground again (0 = no limit).", _, true, 0.0, true, 20.0);
    g_cvSniperClimbSpeed  = CreateConVar("sm_rlze_sniper_climb_speed", "480.0", "Upward speed of one Zombie Sniper wall-climb boost.", _, true, 100.0, true, 1000.0);
    g_cvAirblastCooldown  = CreateConVar("sm_rlze_airblast_cooldown", "3.5", "Minimum time between Human Pyro airblasts.", _, true, 0.5, true, 15.0);
    g_cvFallDamageScale   = CreateConVar("sm_rlze_falldamage_scale", "0.25", "Fall damage multiplier for Human Survivors (Zombies take none).", _, true, 0.0, true, 1.0);

    g_cvScoutSpeedScale    = CreateConVar("sm_rlze_scout_speed_scale", "0.85", "Speed multiplier for Human Scouts (1.0 = stock TF2 Scout speed).", _, true, 0.5, true, 1.5);
    g_cvSoldierAirControl  = CreateConVar("sm_rlze_soldier_air_control", "1.0", "Air control of Survivor Soldiers while rocket jumping (1.0 = stock, 0.5 = half), against pogo / air-strafe tricks.", _, true, 0.1, true, 1.0);
    g_cvDemoAirControl     = CreateConVar("sm_rlze_demo_air_control", "1.0", "Air control of Survivor Demomen while sticky jumping (1.0 = stock).", _, true, 0.1, true, 1.0);
    g_cvDemoTrimpAirStop   = CreateConVar("sm_rlze_demo_trimp_air_stop", "0", "Stop Survivor Demoman horizontal momentum midair after a shield trimp (0 = off, 1 = on).", _, true, 0.0, true, 1.0);
    g_cvTideTurnerTurnRate = CreateConVar("sm_rlze_tide_turner_turn_rate", "0", "Maximum Survivor Tide Turner turning speed while charging, in degrees per second (0 = off, e.g. 120).", _, true, 0.0, true, 720.0);
    g_cvFonBoostScale      = CreateConVar("sm_rlze_fon_boost_scale", "1.0", "Scales the upward self-push from Force-of-Nature shots while airborne (1.0 = stock).", _, true, 0.0, true, 1.0);
    g_cvBowExplosion       = CreateConVar("sm_rlze_bow_explosion", "1", "Human Huntsman / Fortified Compound arrows explode on impact.", _, true, 0.0, true, 1.0);
    g_cvBowExplosionDmg    = CreateConVar("sm_rlze_bow_explosion_damage", "90.0", "Explosion damage dealt to Zombies in radius by bow arrows.", _, true, 0.0, true, 500.0);
    g_cvBowExplosionRadius = CreateConVar("sm_rlze_bow_explosion_radius", "170.0", "Explosion radius of bow arrows in Hammer units.", _, true, 40.0, true, 500.0);

    g_cvKamikazeKbScale    = CreateConVar("sm_rlze_kamikaze_kb_scale", "0.25", "Knockback scale on Zombies hit by the Soldier Kamikaze taunt (1.0 = full 500-damage push).", _, true, 0.0, true, 1.0);
    g_cvKbApproachBrake    = CreateConVar("sm_rlze_kb_approach_brake", "1.0", "Share of a Zombie's run toward the shooter cancelled on each hit (1.0 = full stop, 0.75 = old value).", _, true, 0.0, true, 1.0);
    g_cvKbBlastMult        = CreateConVar("sm_rlze_kb_blast_mult", "1.40", "Extra knockback multiplier for Survivor explosions (rockets, grenades, stickies, bow blasts) on Zombies.", _, true, 0.1, true, 5.0);
    g_cvKbStunTime         = CreateConVar("sm_rlze_kb_stun_time", "1.0", "Seconds a Zombie stays slowed after Survivor knockback (refreshed while it keeps getting hit), so a horde you sweep with fire stays slowed (0 = off).", _, true, 0.0, true, 3.0);
    g_cvKbStunSlow         = CreateConVar("sm_rlze_kb_stun_slow", "0.40", "How much that short slow cuts a Zombie's movement speed (0.40 = 40% slower).", _, true, 0.0, true, 0.9);
    g_cvBowExplosionKb     = CreateConVar("sm_rlze_bow_explosion_kb", "90.0", "Knockback of a bow arrow explosion on Zombies, as if it were this much damage (scaled by distance; sm_rlze_kb_scale and sm_rlze_kb_blast_mult apply).", _, true, 0.0, true, 500.0);
    g_cvBowJumpForce       = CreateConVar("sm_rlze_bow_jump_force", "450.0", "Push a Survivor Sniper gets from their own bow arrow exploding next to them (bow jump, like a rocket jump). 0 = off.", _, true, 0.0, true, 1200.0);
    g_cvRemoveDeathDrops   = CreateConVar("sm_rlze_remove_death_drops", "1", "Remove the ammo boxes and weapons players drop when they die (both teams), so Zombies can't pick them up.", _, true, 0.0, true, 1.0);
    g_cvLadderBrushName    = CreateConVar("sm_rlze_ladder_brush_name", "ladder", "func_brush entities whose name contains this text act as climbable ladders (TF2 ZE maps like ze_metro use 'ze_ladder'). Empty = off.");

    AutoExecConfig(true, "redline_ze_combat");
    g_cvScoutAtomizerOnly.AddChangeHook(OnScoutAtomizerCvarChanged);

    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("player_death", Event_PlayerDeath);
    HookEvent("post_inventory_application", Event_PostInventoryShield);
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

    // Don't leave the Scout speed / air control attributes on players after unload
    for (int i = 1; i <= MaxClients; i++)
    {
        // 0.0 means "not checked since spawn": the attribute may still be on, so remove it too
        if (IsClientInGame(i) && FloatAbs(g_flScoutSpeedAttr[i] - 1.0) >= 0.001)
        {
            SetPlayerSpeedAttribute(i, 1.0);
            g_flScoutSpeedAttr[i] = 1.0;
        }
        if (IsClientInGame(i) && FloatAbs(g_flAirControlAttr[i] - 1.0) >= 0.001)
        {
            SetPlayerAttribute(i, "mod_air_control_blast_jump", 1.0);
            g_flAirControlAttr[i] = 1.0;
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
    g_flNextKbStun[client] = 0.0;
    g_flNextSniperClimb[client] = 0.0;
    g_iSniperClimbsInAir[client] = 0;
    g_flKbBurst[client] = 0.0;
    g_flKbBurstTime[client] = 0.0;
    g_flNextAirblast[client] = 0.0;
    g_flNextAirblastHint[client] = 0.0;
    g_iPreAirblastWeapon[client] = -1;
    SetEntityGravity(client, 1.0);

    g_bFonPending[client]      = false;
    g_bBlastJumpPending[client] = false;
    g_flScoutSpeedAttr[client] = 1.0;
    g_flAirControlAttr[client] = 1.0;
    g_bDemoTrimpArmed[client] = false;
    g_bDemoTrimpStopped[client] = false;
    g_bTideTurnerYawReady[client] = false;
    g_iDemoShieldDef[client] = -1;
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

// World geometry (entity 0) counts too: it used to be skipped, so being stuck in a wall wasn't seen,
// a floor made of world didn't count as ground, and a path through a wall looked clear.
public bool TraceFilter_StuckCheck(int entity, int contentsMask, any data)
{
    return entity == 0 || (entity > MaxClients && entity != data);
}

bool IsHullBlocked(int client, const float pos[VEC3_LEN])
{
    return GetHullBlocker(client, pos) != -1;
}

// The entity the player's hull overlaps at `pos` (0 = world), or -1 if none
int GetHullBlocker(int client, const float pos[VEC3_LEN])
{
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    GetEntPropVector(client, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(client, Prop_Send, "m_vecMaxs", maxs);

    Handle tr = TR_TraceHullFilterEx(pos, pos, mins, maxs, MASK_PLAYERSOLID, TraceFilter_StuckCheck, client);
    int blocker = TR_DidHit(tr) ? TR_GetEntityIndex(tr) : -1;
    delete tr;
    return blocker;
}

int g_iStuckIgnore = -1;

public bool TraceFilter_StuckLine(int entity, int contentsMask, any data)
{
    return entity != g_iStuckIgnore && (entity == 0 || (entity > MaxClients && entity != data));
}

// Going back to the last safe spot must not cross anything but what the player is stuck in: if a door
// closed (or a wall stands) between them and that spot, they stay on their own side.
bool CanReturnToSafeSpot(int client, const float pos[VEC3_LEN], const float safe[VEC3_LEN], int stuckIn)
{
    if (stuckIn == 0)
    {
        return true; // glitched into world geometry: a line from inside it tells nothing, trust the recent spot
    }

    float from[VEC3_LEN];
    float to[VEC3_LEN];
    from = pos;
    to = safe;
    from[AXIS_Z] += 24.0;
    to[AXIS_Z] += 24.0;

    g_iStuckIgnore = (stuckIn > 0) ? stuckIn : -1;
    Handle tr = TR_TraceRayFilterEx(from, to, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilter_StuckLine, client);
    bool clear = !TR_DidHit(tr);
    delete tr;
    g_iStuckIgnore = -1;
    return clear;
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

// Props a player can be freed next to or on top of. Doors, gates, trains and map brushes are left out:
// their other side or top is often an area the player's team must not reach yet.
bool IsMovableProp(int ent)
{
    if (ent <= MaxClients || !IsValidEntity(ent))
    {
        return false;
    }
    char cls[BUF_MED];
    GetEntityClassname(ent, cls, sizeof(cls));
    if (StrContains(cls, "door", false) != -1)
    {
        return false;
    }
    if (StrContains(cls, "prop_physics", false) == 0 || StrEqual(cls, "func_physbox", false))
    {
        return true;
    }
    // A prop_dynamic can be a moving gate: only one that isn't parented to anything counts
    return StrContains(cls, "prop_dynamic", false) == 0
        && (!HasEntProp(ent, Prop_Data, "m_hMoveParent") || GetEntPropEnt(ent, Prop_Data, "m_hMoveParent") == -1);
}

// Free spots around the player that a line from where they stand reaches without crossing anything
// but the prop itself (so not through a wall or door).
bool FindSpotBesideProp(int client, const float pos[VEC3_LEN], int prop, float dest[VEC3_LEN])
{
    float zOffsets[3] = { 0.0, 20.0, 40.0 };
    for (float radius = STUCK_SEARCH_STEP; radius <= STUCK_SEARCH_MAX_RADIUS; radius += STUCK_SEARCH_STEP)
    {
        for (int z = 0; z < sizeof(zOffsets); z++)
        {
            for (int a = 0; a < STUCK_SEARCH_ANGLES; a++)
            {
                float ang = (6.2831853 / float(STUCK_SEARCH_ANGLES)) * float(a);
                float cand[VEC3_LEN];
                cand[AXIS_X] = pos[AXIS_X] + (Cosine(ang) * radius);
                cand[AXIS_Y] = pos[AXIS_Y] + (Sine(ang) * radius);
                cand[AXIS_Z] = pos[AXIS_Z] + zOffsets[z];

                if (!IsHullBlocked(client, cand) && HasGroundBelow(client, cand)
                    && CanReturnToSafeSpot(client, pos, cand, prop))
                {
                    dest = cand;
                    return true;
                }
            }
        }
    }
    return false;
}

public bool TraceFilter_OnlyEntity(int entity, int contentsMask, any data)
{
    return entity == data;
}

bool FindSpotOnTopOfProp(int client, const float pos[VEC3_LEN], int prop, float dest[VEC3_LEN])
{
    float from[VEC3_LEN];
    from = pos;
    from[AXIS_Z] += 256.0;

    Handle tr = TR_TraceRayFilterEx(from, pos, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilter_OnlyEntity, prop);
    bool hit = TR_DidHit(tr) && !TR_StartSolid(tr);
    float top[VEC3_LEN];
    if (hit)
    {
        TR_GetEndPosition(top, tr);
    }
    delete tr;
    if (!hit)
    {
        return false;
    }

    top[AXIS_Z] += 2.0;
    // Room to stand there, and nothing but the prop between the player and that spot (no ceiling)
    if (IsHullBlocked(client, top) || !CanReturnToSafeSpot(client, pos, top, prop))
    {
        return false;
    }
    dest = top;
    return true;
}

// The nearest living teammate (same side: Zombie or Survivor) who is on the ground and not stuck
// themselves. Teammates don't collide, so the player can be put right where they stand.
bool FindFreeTeammateSpot(int client, const float pos[VEC3_LEN], float dest[VEC3_LEN])
{
    bool zombie = LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client);
    float best = -1.0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsClientInGame(i) || !IsPlayerAlive(i) || GetClientTeam(i) != GetClientTeam(client)
            || (LibraryExists("redline_ze") && RLZE_IsPlayerZombie(i) != zombie)
            || (GetEntityFlags(i) & FL_ONGROUND) == 0 || g_bOnLadder[i])
        {
            continue;
        }

        float other[VEC3_LEN];
        GetClientAbsOrigin(i, other);
        if (IsHullBlocked(i, other) || IsHullBlocked(client, other))
        {
            continue;
        }

        float d = GetVectorDistance(pos, other);
        if (best < 0.0 || d < best)
        {
            best = d;
            dest = other;
        }
    }
    return best >= 0.0;
}

bool FindZombieSpawnSpot(float dest[VEC3_LEN])
{
    int spawns[MAXPLAYERS * 4];
    int count = 0;
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "info_player_teamspawn")) != -1 && count < sizeof(spawns))
    {
        if (GetEntProp(ent, Prop_Send, "m_iTeamNum") != view_as<int>(TFTeam_Red)
            || (HasEntProp(ent, Prop_Data, "m_bDisabled") && GetEntProp(ent, Prop_Data, "m_bDisabled") != 0))
        {
            continue;
        }
        spawns[count++] = ent;
    }
    if (count == 0)
    {
        return false;
    }
    GetEntPropVector(spawns[GetRandomInt(0, count - 1)], Prop_Data, "m_vecOrigin", dest);
    dest[AXIS_Z] += 4.0;
    return true;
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
    int stuckIn = GetHullBlocker(client, pos);
    if (stuckIn == -1)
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
        && !IsHullBlocked(client, g_vLastSafePos[client])
        && CanReturnToSafeSpot(client, pos, g_vLastSafePos[client], stuckIn);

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

    // Fallbacks, safest first: beside or on top of a real prop (never a door, gate or map brush, which
    // could put a Zombie behind a hold), then the nearest teammate who is standing free, then (Zombies)
    // the Zombie spawn.
    if (!found && IsMovableProp(stuckIn))
    {
        found = FindSpotBesideProp(client, pos, stuckIn, dest) || FindSpotOnTopOfProp(client, pos, stuckIn, dest);
    }
    if (!found)
    {
        found = FindFreeTeammateSpot(client, pos, dest);
    }
    if (!found && LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client))
    {
        found = FindZombieSpawnSpot(dest);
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
    UpdateAirControlAttribute(client);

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
    SetPlayerAttribute(client, "move speed bonus", value);
}

void SetPlayerAttribute(int client, const char[] attribute, float value)
{
    char code[BUF_LARGE];
    if (FloatAbs(value - 1.0) < 0.001)
    {
        FormatEx(code, sizeof(code), "self.RemoveCustomAttribute(\"%s\")", attribute);
    }
    else
    {
        FormatEx(code, sizeof(code), "self.AddCustomAttribute(\"%s\", %.3f, -1)", attribute, value);
    }
    SetVariantString(code);
    AcceptEntityInput(client, "RunScriptCode");
}

// Survivor Soldiers (and Demomen, off by default) get less air control while blast jumping, through
// TF2's own blast-jump air control attribute (the Mantreads / Air Strike one, below 1.0 here). It is a
// networked attribute, so the client predicts it: no rubber-banding mid-air.
void UpdateAirControlAttribute(int client)
{
    float want = 1.0;
    if (IsPlayerAlive(client) && IsRedlineEnabled() && IsSurvivorSafe(client))
    {
        TFClassType cls = TF2_GetPlayerClass(client);
        if (cls == TFClass_Soldier)
        {
            want = g_cvSoldierAirControl.FloatValue;
        }
        else if (cls == TFClass_DemoMan)
        {
            want = g_cvDemoAirControl.FloatValue;
        }
    }

    if (FloatAbs(want - g_flAirControlAttr[client]) < 0.001)
    {
        return;
    }
    g_flAirControlAttr[client] = want;
    SetPlayerAttribute(client, "mod_air_control_blast_jump", want);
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
    if (entity <= MaxClients)
    {
        return;
    }

    if (StrEqual(classname, "tf_projectile_arrow"))
    {
        SDKHook(entity, SDKHook_StartTouch, OnArrowStartTouch);
    }
    else if (StrEqual(classname, "tf_ammo_pack") || StrEqual(classname, "tf_dropped_weapon"))
    {
        // Dead players' ammo boxes / weapons: a Zombie picking one up could get ammo or a gun back
        RequestFrame(Frame_RemoveDeathDrop, EntIndexToEntRef(entity));
    }
}

public void Frame_RemoveDeathDrop(int ref)
{
    int entity = EntRefToEntIndex(ref);
    if (entity != INVALID_ENT_REFERENCE && entity > MaxClients && IsValidEntity(entity)
        && g_cvRemoveDeathDrops.BoolValue && IsRedlineEnabled())
    {
        RemoveEntity(entity);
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
    float kbDmg  = g_cvBowExplosionKb.FloatValue;

    for (int z = 1; z <= MaxClients; z++)
    {
        if (!IsClientInGame(z) || !IsPlayerAlive(z) || !RLZE_IsPlayerZombie(z))
        {
            continue;
        }

        float zPos[VEC3_LEN];
        GetClientAbsOrigin(z, zPos);
        zPos[AXIS_Z] += 40.0;
        float dist = GetVectorDistance(pos, zPos);
        if (dist > radius || !HasBlastLineOfSight(pos, zPos))
        {
            continue;
        }

        // The push is applied here, not through the damage hook: it must not depend on how TF2 scales
        // plugin-dealt damage, and a Zombie at the edge of the blast gets half the push of one at its center.
        if (dmg > 0.0)
        {
            g_bInBowBlast = true;
            SDKHooks_TakeDamage(z, owner, owner, dmg, DMG_BLAST, launcher, NULL_VECTOR, pos);
            g_bInBowBlast = false;
        }

        if (kbDmg > 0.0 && IsClientInGame(z) && IsPlayerAlive(z) && RLZE_IsRoundActive())
        {
            float falloff = 1.0 - 0.5 * (dist / radius);
            ApplyZombieKnockback(z, owner, owner, launcher, kbDmg * falloff, DMG_BLAST, (GetEntityFlags(z) & FL_ONGROUND) != 0);
            TryApplyKnockbackStun(z, owner, kbDmg * falloff * g_cvKbScale.FloatValue);
        }
    }

    BowJump(owner, pos, radius);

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

// Bow jump: the Survivor Sniper's own arrow exploding next to them pushes them away from the blast,
// like a rocket / sticky jump. No self-damage.
void BowJump(int owner, const float pos[VEC3_LEN], float radius)
{
    float force = g_cvBowJumpForce.FloatValue;
    if (force <= 0.0 || !IsClientInGame(owner) || !IsPlayerAlive(owner))
    {
        return;
    }

    float center[VEC3_LEN];
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    GetClientAbsOrigin(owner, center);
    GetClientMins(owner, mins);
    GetClientMaxs(owner, maxs);
    center[AXIS_Z] += (mins[AXIS_Z] + maxs[AXIS_Z]) * 0.5;

    float dist = GetVectorDistance(pos, center);
    if (dist > radius || !HasBlastLineOfSight(pos, center))
    {
        return;
    }

    float dir[VEC3_LEN];
    SubtractVectors(center, pos, dir);
    if (GetVectorLength(dir) < 1.0)
    {
        dir[AXIS_X] = 0.0;
        dir[AXIS_Y] = 0.0;
        dir[AXIS_Z] = 1.0;
    }
    NormalizeVector(dir, dir);

    float push = force * (1.0 - 0.5 * (dist / radius));
    float vel[VEC3_LEN];
    GetEntPropVector(owner, Prop_Data, "m_vecVelocity", vel);
    for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
    {
        vel[axis] += dir[axis] * push;
    }
    // A floor shot must leave the ground (TeleportEntity alone doesn't unstick a grounded player)
    if (dir[AXIS_Z] > 0.0 && vel[AXIS_Z] < 260.0)
    {
        vel[AXIS_Z] = 260.0;
    }
    TeleportEntity(owner, NULL_VECTOR, NULL_VECTOR, vel);

    // The blast hurts its shooter a little, like a rocket jump. Plain damage with no push, so it is not
    // a second jump and doesn't go through the blast-jump scaling.
    float selfDmg = g_cvBowSelfDamage.FloatValue * (1.0 - 0.5 * (dist / radius));
    if (selfDmg >= 1.0)
    {
        SDKHooks_TakeDamage(owner, owner, owner, selfDmg, DMG_GENERIC | DMG_PREVENT_PHYSICS_FORCE);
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
        g_iSniperClimbsInAir[client] = 0;
        g_flNextSniperClimb[client] = 0.0;
        g_bHasSafePos[client] = false;
        g_flScoutSpeedAttr[client] = 0.0;   // force a re-check (apply or remove) on the next think
        g_flAirControlAttr[client] = 0.0;
        g_bDemoTrimpArmed[client] = false;
        g_bDemoTrimpStopped[client] = false;
        g_bTideTurnerYawReady[client] = false;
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
    g_bHasLadderNormal[client] = false;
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

void RefreshDemoShield(int client)
{
    g_iDemoShieldDef[client] = -1;
    int shield = -1;
    while ((shield = FindEntityByClassname(shield, "tf_wearable_demoshield")) != -1)
    {
        if (HasEntProp(shield, Prop_Send, "m_hOwnerEntity")
            && GetEntPropEnt(shield, Prop_Send, "m_hOwnerEntity") == client
            && HasEntProp(shield, Prop_Send, "m_iItemDefinitionIndex"))
        {
            g_iDemoShieldDef[client] = GetEntProp(shield, Prop_Send, "m_iItemDefinitionIndex");
            return;
        }
    }
}

public void Event_PostInventoryShield(Event event, const char[] name, bool dontBroadcast)
{
    int userid = event.GetInt("userid");
    RequestFrame(Frame_RefreshDemoShield, userid);
}

public void Frame_RefreshDemoShield(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client > 0 && IsClientInGame(client))
    {
        RefreshDemoShield(client);
    }
}

bool HasDemoShield(int client, int wantedDefIndex = -1)
{
    int def = g_iDemoShieldDef[client];
    return def != -1 && (wantedDefIndex == -1 || def == wantedDefIndex);
}

float NormalizeYaw(float yaw)
{
    while (yaw > 180.0)
    {
        yaw -= 360.0;
    }
    while (yaw < -180.0)
    {
        yaw += 360.0;
    }
    return yaw;
}

bool LimitTideTurnerYaw(int client, float angles[VEC3_LEN])
{
    float yaw = NormalizeYaw(angles[AXIS_Y]);
    if (!g_bTideTurnerYawReady[client])
    {
        g_flTideTurnerLastYaw[client] = yaw;
        g_bTideTurnerYawReady[client] = true;
        return false;
    }

    bool canTurn = IsPlayerAlive(client) && IsRedlineEnabled() && IsSurvivorSafe(client)
        && g_cvTideTurnerTurnRate.FloatValue > 0.0
        && TF2_GetPlayerClass(client) == TFClass_DemoMan
        && TF2_IsPlayerInCondition(client, TFCond_Charging)
        && HasDemoShield(client, ITEM_TIDE_TURNER);

    bool changed = false;
    if (canTurn)
    {
        float delta = NormalizeYaw(yaw - g_flTideTurnerLastYaw[client]);
        float maxDelta = g_cvTideTurnerTurnRate.FloatValue * GetTickInterval();
        if (FloatAbs(delta) > maxDelta)
        {
            float sign = (delta > 0.0) ? 1.0 : -1.0;
            yaw = NormalizeYaw(g_flTideTurnerLastYaw[client] + sign * maxDelta);
            angles[AXIS_Y] = yaw;
            changed = true;
        }
    }

    g_flTideTurnerLastYaw[client] = yaw;
    return changed;
}

bool ApplyDemoTrimpAirStop(int client)
{
    bool onGround = (GetEntityFlags(client) & FL_ONGROUND) != 0;
    if (onGround)
    {
        g_bDemoTrimpArmed[client] = false;
        g_bDemoTrimpStopped[client] = false;
    }

    if (!g_cvDemoTrimpAirStop.BoolValue || !IsRedlineEnabled() || !IsSurvivorSafe(client)
        || TF2_GetPlayerClass(client) != TFClass_DemoMan || !HasDemoShield(client))
    {
        g_bDemoTrimpArmed[client] = false;
        g_bDemoTrimpStopped[client] = false;
        return false;
    }

    float velocity[VEC3_LEN];
    GetEntPropVector(client, Prop_Data, "m_vecVelocity", velocity);
    float horizontalSpeed = SquareRoot(velocity[AXIS_X] * velocity[AXIS_X] + velocity[AXIS_Y] * velocity[AXIS_Y]);
    bool charging = TF2_IsPlayerInCondition(client, TFCond_Charging);

    if (onGround && charging && horizontalSpeed >= DEMO_TRIMP_ARM_SPEED)
    {
        g_bDemoTrimpArmed[client] = true;
    }

    // Preserve the trimp's vertical launch, but remove the horizontal carry that lets it skip map sections.
    if (!onGround && !g_bDemoTrimpStopped[client]
        && (g_bDemoTrimpArmed[client] || (charging && horizontalSpeed >= DEMO_TRIMP_ARM_SPEED))
        && velocity[AXIS_Z] >= DEMO_TRIMP_MIN_UP_SPEED
        && horizontalSpeed >= DEMO_TRIMP_ARM_SPEED)
    {
        velocity[AXIS_X] = 0.0;
        velocity[AXIS_Y] = 0.0;
        TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
        g_bDemoTrimpStopped[client] = true;
        g_bDemoTrimpArmed[client] = false;
        return true;
    }
    return false;
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float velocity[VEC3_LEN], float angles[VEC3_LEN])
{
    #pragma unused impulse, velocity
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    Action runResult = HandleAirblastCooldown(client, buttons);
    if (LimitTideTurnerYaw(client, angles))
    {
        runResult = Plugin_Changed;
    }

    if (!IsPlayerAlive(client))
    {
        if (g_bOnLadder[client])
        {
            ResetPlayerLadderState(client);
        }
        g_iPrevButtons[client] = buttons;
        return runResult;
    }

    if (ApplyDemoTrimpAirStop(client))
    {
        runResult = Plugin_Changed;
    }

    if (IsRedlineEnabled() && g_cvFonBoostScale.FloatValue < 1.0
        && !(LibraryExists("redline_ze") && RLZE_IsPlayerZombie(client)))
    {
        HandleForceOfNature(client, buttons);
    }

    if ((GetEntityFlags(client) & FL_ONGROUND) != 0)
    {
        g_iSniperClimbsInAir[client] = 0;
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
        g_bHasLadderNormal[client] = false;
        if (g_bOnLadder[client])
        {
            g_bOnLadder[client] = false;
            SetEntityGravity(client, 1.0);
        }
        return false;
    }

    // Only grab a player who moves into the ladder (or drops onto it). Walking or hopping past one used
    // to snap the player's velocity (straight up, or the jump-off throw), which felt like a small push.
    bool wasOnLadder = g_bOnLadder[client];
    if (!wasOnLadder && !ShouldAttachToLadder(client, buttons, ladderNormal))
    {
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

    if ((buttons & IN_JUMP) != 0 && wasOnLadder)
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

    // Climb along the ladder's face instead of straight up. On a slanted (diagonal) ladder a straight-up
    // climb walks the player off the face (or into it), so they kept detaching / catching and crawled.
    float climbDir[VEC3_LEN];
    float plane[VEC3_LEN];
    climbDir[AXIS_Z] = 1.0;
    bool slanted = GetLadderPlaneNormal(client, vecForward, plane);
    if (slanted)
    {
        // World up projected onto the ladder plane
        climbDir[AXIS_X] = -plane[AXIS_X] * plane[AXIS_Z];
        climbDir[AXIS_Y] = -plane[AXIS_Y] * plane[AXIS_Z];
        climbDir[AXIS_Z] = 1.0 - plane[AXIS_Z] * plane[AXIS_Z];
        NormalizeVector(climbDir, climbDir);
    }

    velocity[AXIS_X] = climbDir[AXIS_X] * climbSpeed;
    velocity[AXIS_Y] = climbDir[AXIS_Y] * climbSpeed;
    velocity[AXIS_Z] = climbDir[AXIS_Z] * climbSpeed;

    if (slanted)
    {
        // Lean into the face a little so the player stays on it while moving along a slant
        velocity[AXIS_X] -= plane[AXIS_X] * 20.0;
        velocity[AXIS_Y] -= plane[AXIS_Y] * 20.0;
    }

    bool strafeLeft = (buttons & IN_MOVELEFT) != 0;
    bool strafeRight = (buttons & IN_MOVERIGHT) != 0;
    if (strafeLeft != strafeRight)
    {
        float strafeSpeed = g_cvLadderStrafe.FloatValue;
        float direction = strafeRight ? 1.0 : -1.0;
        velocity[AXIS_X] += vecRight[AXIS_X] * strafeSpeed * direction;
        velocity[AXIS_Y] += vecRight[AXIS_Y] * strafeSpeed * direction;
    }

    TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
    return true;
}

// First contact with a ladder: attach when the player's movement keys point into it, or when they are
// in the air with no keys held (dropping onto a ladder catches them, as in CS:S). Holding jump on first
// contact never attaches, so bunny hops past a ladder keep their speed.
bool ShouldAttachToLadder(int client, int buttons, const float ladderNormal[VEC3_LEN])
{
    if ((buttons & IN_JUMP) != 0)
    {
        return false;
    }

    float eyeAngles[VEC3_LEN];
    float flatAngles[VEC3_LEN];
    float fwd[VEC3_LEN];
    float right[VEC3_LEN];
    GetClientEyeAngles(client, eyeAngles);
    flatAngles[AXIS_Y] = eyeAngles[AXIS_Y];
    GetAngleVectors(flatAngles, fwd, right, NULL_VECTOR);

    float fwdAmt   = (((buttons & IN_FORWARD) != 0) ? 1.0 : 0.0) - (((buttons & IN_BACK) != 0) ? 1.0 : 0.0);
    float rightAmt = (((buttons & IN_MOVERIGHT) != 0) ? 1.0 : 0.0) - (((buttons & IN_MOVELEFT) != 0) ? 1.0 : 0.0);
    float wish[VEC3_LEN];
    wish[AXIS_X] = fwd[AXIS_X] * fwdAmt + right[AXIS_X] * rightAmt;
    wish[AXIS_Y] = fwd[AXIS_Y] * fwdAmt + right[AXIS_Y] * rightAmt;

    float wishLen = SquareRoot(wish[AXIS_X] * wish[AXIS_X] + wish[AXIS_Y] * wish[AXIS_Y]);
    if (wishLen < 0.01)
    {
        return (GetEntityFlags(client) & FL_ONGROUND) == 0;
    }

    wish[AXIS_X] /= wishLen;
    wish[AXIS_Y] /= wishLen;

    float n[VEC3_LEN];
    n = ladderNormal;
    float nLen = SquareRoot(n[AXIS_X] * n[AXIS_X] + n[AXIS_Y] * n[AXIS_Y]);
    if (nLen < 0.01)
    {
        // The hull started inside the ladder (no face normal): find the face along the move direction
        float origin[VEC3_LEN];
        GetClientAbsOrigin(client, origin);
        float heights[2] = { 12.0, 36.0 };
        bool found = false;
        for (int h = 0; h < sizeof(heights) && !found; h++)
        {
            float start[VEC3_LEN];
            float end[VEC3_LEN];
            for (int axis = AXIS_X; axis <= AXIS_Y; axis++)
            {
                start[axis] = origin[axis] - wish[axis] * 32.0;
                end[axis]   = origin[axis] + wish[axis] * 48.0;
            }
            start[AXIS_Z] = origin[AXIS_Z] + heights[h];
            end[AXIS_Z]   = start[AXIS_Z];
            found = TraceLadderRay(start, end, origin, n);
        }
        if (!found)
        {
            return false;
        }
        nLen = SquareRoot(n[AXIS_X] * n[AXIS_X] + n[AXIS_Y] * n[AXIS_Y]);
        if (nLen < 0.01)
        {
            return false;
        }
    }

    // The normal points out of the ladder, toward the player: moving into it is against the normal
    float into = -(wish[AXIS_X] * n[AXIS_X] + wish[AXIS_Y] * n[AXIS_Y]) / nLen;
    return into > 0.25;
}

// The ladder face's normal, only when the face is slanted (a plain vertical ladder needs none).
// Rays start behind the player: the player's own hull usually overlaps the ladder volume, and a trace
// that starts inside a brush gives no usable plane. The last good normal is kept while climbing.
bool GetLadderPlaneNormal(int client, const float vecForward[VEC3_LEN], float plane[VEC3_LEN])
{
    float origin[VEC3_LEN];
    GetClientAbsOrigin(client, origin);

    float heights[3] = { 12.0, 36.0, 60.0 };
    for (int h = 0; h < sizeof(heights); h++)
    {
        float start[VEC3_LEN];
        float end[VEC3_LEN];
        for (int axis = AXIS_X; axis <= AXIS_Y; axis++)
        {
            start[axis] = origin[axis] - vecForward[axis] * 32.0;
            end[axis]   = origin[axis] + vecForward[axis] * 48.0;
        }
        start[AXIS_Z] = origin[AXIS_Z] + heights[h];
        end[AXIS_Z]   = start[AXIS_Z];

        float n[VEC3_LEN];
        if (TraceLadderRay(start, end, origin, n))
        {
            g_vLadderNormal[client] = n;
            g_bHasLadderNormal[client] = true;
            break;
        }
    }

    if (!g_bHasLadderNormal[client])
    {
        return false;
    }

    plane = g_vLadderNormal[client];
    // Vertical face (nothing to correct), or the ladder's top / bottom cap rather than its face
    return (FloatAbs(plane[AXIS_Z]) >= 0.05 && FloatAbs(plane[AXIS_Z]) <= 0.75);
}

bool TraceLadderRay(const float start[VEC3_LEN], const float end[VEC3_LEN], const float origin[VEC3_LEN], float n[VEC3_LEN])
{
    Handle trace = TR_TraceRayFilterEx(start, end, CONTENTS_LADDER, RayType_EndPoint, TraceFilter_WorldOnly);
    bool hit = TR_DidHit(trace) && !TR_StartSolid(trace);
    if (hit)
    {
        TR_GetPlaneNormal(trace, n);
    }
    delete trace;

    for (int i = 0; !hit && i < g_iLadderBrushCount; i++)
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

        Handle tr = TR_ClipRayToEntityEx(start, end, MASK_PLAYERSOLID, RayType_EndPoint, brush);
        hit = TR_DidHit(tr) && !TR_StartSolid(tr);
        if (hit)
        {
            TR_GetPlaneNormal(tr, n);
        }
        delete tr;
    }

    return hit && GetVectorLength(n) > 0.5;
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

// A Survivor damaging a Zombie during a live round: TF2's own push is blocked and our knockback is used.
bool IsSurvivorHitOnZombie(int victim, int attacker)
{
    return attacker >= 1 && attacker <= MaxClients && attacker != victim && IsClientInGame(attacker)
        && LibraryExists("redline_ze") && RLZE_IsRoundActive()
        && RLZE_IsPlayerZombie(victim) && !RLZE_IsPlayerZombie(attacker);
}

public Action OnClientTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype, int &weapon, float damageForce[VEC3_LEN], float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsRedlineEnabled() || !IsPlayerAlive(victim))
    {
        return Plugin_Continue;
    }

    // Remember the velocity before TF2 pushes this player. A Zombie hit by a Survivor gets only our own
    // knockback: Post puts its velocity back first, because some TF2 pushes (the Force-a-Nature's) skip
    // DMG_PREVENT_PHYSICS_FORCE. Anyone else who is shrunken gets TF2's push scaled back to a stock-size
    // player in Post (see sm_rlze_size_push_fix).
    g_bSizePushPending[victim] = false;
    g_bZombieHitPending[victim] = false;
    if (IsSurvivorHitOnZombie(victim, attacker))
    {
        GetEntPropVector(victim, Prop_Data, "m_vecVelocity", g_flSizePreVel[victim]);
        g_bSizePreOnGround[victim] = (GetEntityFlags(victim) & FL_ONGROUND) != 0;
        g_bZombieHitPending[victim] = true;
    }
    else if (g_cvSizePushFix.BoolValue && attacker >= 1 && attacker <= MaxClients
        && (damagetype & DMG_PREVENT_PHYSICS_FORCE) == 0 && GetPlayerModelScale(victim) < 0.999)
    {
        CaptureSizePushState(victim);
        g_bSizePushPending[victim] = true;
    }

    // Blast-jump nerf applies on every ZE map at all times (also while waiting for players),
    // otherwise stock rocket / sticky jumps skip whole map sections.
    // The Ullapool Caber explosion stays stock TF2 (its full boost and self-damage).
    if (victim == attacker && IsSurvivorSafe(victim) && (damagetype & DMG_BLAST) != 0
        && damagecustom != TF_CUSTOM_STICKBOMB_EXPLOSION)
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

    if (IsSurvivorHitOnZombie(victim, attacker))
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

public void OnClientTakeDamagePost(int victim, int attacker, int inflictor, float damage, int damagetype, int weapon, const float damageForce[VEC3_LEN], const float damagePosition[VEC3_LEN], int damagecustom)
{
    if (!IsRedlineEnabled() || !IsPlayerAlive(victim))
    {
        g_bBlastJumpPending[victim] = false;
        g_bSizePushPending[victim] = false;
        g_bZombieHitPending[victim] = false;
        return;
    }

    // Survivor hit on a Zombie: undo any push TF2 gave it anyway (the Force-a-Nature's knockback skips
    // DMG_PREVENT_PHYSICS_FORCE), so only our knockback below moves it and the two never stack.
    bool zombieHit = g_bZombieHitPending[victim];
    g_bZombieHitPending[victim] = false;
    if (zombieHit)
    {
        TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, g_flSizePreVel[victim]);
    }

    if (g_bSizePushPending[victim])
    {
        g_bSizePushPending[victim] = false;
        FixSizePush(victim, attacker, damage, damagecustom);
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

    if (damage > 0.0)
    {
        TryWhipEnemyBoost(victim, attacker, weapon);
    }

    if (!LibraryExists("redline_ze") || !RLZE_IsRoundActive() || damage <= 0.0)
    {
        return;
    }

    if (!RLZE_IsPlayerZombie(victim) || attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker) || RLZE_IsPlayerZombie(attacker))
    {
        return;
    }

    // Bow explosions push in DoBowExplosion instead
    if (g_bInBowBlast)
    {
        return;
    }

    // Afterburn and bleed only hurt: a tick is not a new hit, so it doesn't brake, push, lift or slow
    if (IsDamageOverTime(damagetype, damagecustom))
    {
        return;
    }

    // Soldier Kamikaze: 500 damage would fling Zombies across the map, keep its push small
    float kbDamage = (damagecustom == TF_CUSTOM_TAUNT_GRENADE) ? damage * g_cvKamikazeKbScale.FloatValue : damage;
    // TF2 may have cleared FL_ONGROUND while pushing (Force-a-Nature), so use the state from before the hit
    bool onGround = zombieHit ? g_bSizePreOnGround[victim] : (GetEntityFlags(victim) & FL_ONGROUND) != 0;
    float burst = ApplyZombieKnockback(victim, attacker, inflictor, weapon, kbDamage, damagetype, onGround);
    TryApplyKnockbackStun(victim, attacker, burst);
    TryApplyWeaponStun(victim, attacker, weapon, inflictor);
}

// An afterburn or bleed tick (4 damage every 0.5 s). A flamethrower's direct flames and a flare's hit use the
// same "burning" custom damage types as afterburn, but only the afterburn tick is DMG_BURN (theirs is DMG_IGNITE).
bool IsDamageOverTime(int damagetype, int damagecustom)
{
    if (damagecustom == TF_CUSTOM_BLEEDING)
    {
        return true;
    }
    return (damagetype & DMG_BURN) != 0
        && (damagecustom == TF_CUSTOM_BURNING || damagecustom == TF_CUSTOM_BURNING_FLARE || damagecustom == TF_CUSTOM_BURNING_ARROW);
}

// ========================================================================
// Player-size push fix
// ========================================================================

float GetPlayerModelScale(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_flModelScale"))
    {
        return 1.0;
    }
    float scale = GetEntPropFloat(client, Prop_Send, "m_flModelScale");
    return (scale > 0.01) ? scale : 1.0;
}

float GetCvarOr(const char[] name, float fallback)
{
    ConVar cv = FindConVar(name);
    return (cv != null) ? cv.FloatValue : fallback;
}

// TF2 pushes a player by damage x (STOCK_HULL_VOLUME / own collision box volume) x force, capped at
// DAMAGE_FORCE_CAP (tf_player.cpp DamageForce). The box follows the model scale, so a player shrunk to s is
// pushed 1/s^3 too hard. Two stock details the shrunken box loses:
// - a ducked player's own blast uses a box 55 tall instead of 62 (TF2 matches the box against the unscaled
//   duck hull, which a scaled box never equals), so stock crouch jumps are 82/55 = 1.49x a standing one;
// - the cap comes before the Heavy's x0.5 and before weapon attributes (self push, force reduction).
// Record the box TF2 is about to use, so Post can work out both pushes from the same inputs.
void CaptureSizePushState(int client)
{
    GetEntPropVector(client, Prop_Data, "m_vecVelocity", g_flSizePreVel[client]);

    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    GetEntPropVector(client, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(client, Prop_Send, "m_vecMaxs", maxs);
    float sx = maxs[AXIS_X] - mins[AXIS_X];
    float sy = maxs[AXIS_Y] - mins[AXIS_Y];
    float sz = maxs[AXIS_Z] - mins[AXIS_Z];

    float scale = GetPlayerModelScale(client);
    g_bSizePreDucked[client] = sz < 72.0 * scale;   // standing box is 82 x scale, ducked 62 x scale
    g_flSizePreBoxVolume[client] = sx * sy * sz;
    if (g_flSizePreBoxVolume[client] < 1.0)
    {
        // No usable box: fall back to the hull TF2 would have scaled
        g_flSizePreBoxVolume[client] = (g_bSizePreDucked[client] ? STOCK_DUCK_HULL_VOLUME : STOCK_HULL_VOLUME) * scale * scale * scale;
    }
    g_bSizePreOnGround[client] = (GetEntityFlags(client) & FL_ONGROUND) != 0;
}

// Factor that turns the push TF2 gave a player with box volume rawVolume into the push a stock-size player
// (box volume stockVolume) gets from the same hit. Both sides are capped separately, so an uncapped push
// is scaled by the plain volume ratio (damage and force cancel out) and a capped one is rebuilt; whatever
// TF2 multiplied in after the cap stays in the measured push.
float StockPushFactor(float damage, float force, float rawVolume, float stockVolume)
{
    if (rawVolume <= 0.0 || stockVolume <= 0.0)
    {
        return 1.0;
    }
    if (damage <= 0.0 || force <= 0.0)
    {
        return rawVolume / stockVolume;
    }
    float rawLen = FloatMin(DAMAGE_FORCE_CAP, damage * force * STOCK_HULL_VOLUME / rawVolume);
    float stockLen = FloatMin(DAMAGE_FORCE_CAP, damage * force * STOCK_HULL_VOLUME / stockVolume);
    return stockLen / rawLen;
}

// TF2's force scale for this hit (tf_player.cpp ApplyPushFromDamage). It only matters near the cap.
float GetDamageForceScale(int victim, int attacker, int damagecustom)
{
    if (attacker != victim)
    {
        return GetCvarOr("tf_damageforcescale_other", 6.0);
    }
    switch (TF2_GetPlayerClass(victim))
    {
        case TFClass_Soldier:
        {
            if (g_bSizePreOnGround[victim])
            {
                return GetCvarOr("tf_damageforcescale_self_soldier_badrj", 5.0);
            }
            // A Soldier in the air (not swimming) first has the rocket's damage cut to 60%, and TF2 works the
            // push out from that. Our hooks only see the damage before the cut, so it goes in here.
            float force = GetCvarOr("tf_damageforcescale_self_soldier_rj", 10.0);
            return ((GetEntityFlags(victim) & FL_INWATER) != 0) ? force : force * GetCvarOr("tf_damagescale_self_soldier", 0.6);
        }
        case TFClass_Pyro:
        {
            if (damagecustom == TF_CUSTOM_FLARE_EXPLOSION)
            {
                return GetCvarOr("tf_damageforcescale_pyro_jump", 8.5);
            }
        }
    }
    return 9.0;   // DAMAGE_FORCE_SCALE_SELF: stickies, the Caber, other self blasts
}

void FixSizePush(int victim, int attacker, float damage, int damagecustom)
{
    float post[VEC3_LEN];
    float delta[VEC3_LEN];
    GetEntPropVector(victim, Prop_Data, "m_vecVelocity", post);
    SubtractVectors(post, g_flSizePreVel[victim], delta);
    if (GetVectorLength(delta) < 1.0)
    {
        return;
    }

    float stockVolume = STOCK_HULL_VOLUME;
    if (g_bSizePreDucked[victim])
    {
        stockVolume = (attacker == victim) ? STOCK_SELF_DUCK_VOLUME : STOCK_DUCK_HULL_VOLUME;
    }

    float factor = StockPushFactor(damage, GetDamageForceScale(victim, attacker, damagecustom),
        g_flSizePreBoxVolume[victim], stockVolume);

    ScaleVector(delta, factor);
    AddVectors(g_flSizePreVel[victim], delta, post);
    TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, post);
}

// ========================================================================
// Disciplinary Action: the speed boost goes to the player swinging it only
// ========================================================================

bool IsWhip(int weapon)
{
    return weapon > MaxClients && IsValidEntity(weapon)
        && HasEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex")
        && GetEntProp(weapon, Prop_Send, "m_iItemDefinitionIndex") == ITEM_DISCIPLINARY_ACTION;
}

public void TF2_OnConditionAdded(int client, TFCond condition)
{
    if (condition != TFCond_SpeedBuffAlly || !g_cvWhipSelfOnly.BoolValue || !IsRedlineEnabled())
    {
        return;
    }

    // The swinger keeps theirs; anyone else who got it from a whip swing in the last moment loses it
    float now = GetGameTime();
    if (now - g_flLastWhipSwing[client] < 0.6)
    {
        return;
    }
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != client && IsClientInGame(i) && now - g_flLastWhipSwing[i] < 0.6 && IsPlayerAlive(i)
            && GetClientDistance(client, i) < 200.0)
        {
            TF2_RemoveCondition(client, TFCond_SpeedBuffAlly);
            return;
        }
    }
}

float GetClientDistance(int a, int b)
{
    float pa[VEC3_LEN];
    float pb[VEC3_LEN];
    GetClientAbsOrigin(a, pa);
    GetClientAbsOrigin(b, pb);
    return GetVectorDistance(pa, pb);
}

void TryWhipEnemyBoost(int victim, int attacker, int weapon)
{
    float dur = g_cvWhipEnemyBoost.FloatValue;
    if (!g_cvWhipSelfOnly.BoolValue || dur <= 0.0 || attacker < 1 || attacker > MaxClients || attacker == victim
        || !IsClientInGame(attacker) || !IsPlayerAlive(attacker) || GetClientTeam(attacker) == GetClientTeam(victim)
        || !IsWhip(weapon))
    {
        return;
    }
    TF2_AddCondition(attacker, TFCond_SpeedBuffAlly, dur);
}

// Returns the Zombie's knockback burst after this hit (recent pushes summed, see KB_BURST_WINDOW).
float ApplyZombieKnockback(int victim, int attacker, int inflictor, int weapon, float damage, int damagetype, bool onGround)
{
    float srcPos[VEC3_LEN];
    float dstPos[VEC3_LEN];
    GetClientAbsOrigin(victim, dstPos);
    dstPos[AXIS_Z] += 40.0;

    // Push away from the Survivor who fired, not from where the rocket / sticky / grenade went off:
    // a blast at a Zombie's feet would otherwise push it in a random direction, and a Zombie running
    // over a sticky trap would be thrown forward, towards the Survivors. Sentries push from the sentry.
    bool isSentry = false;
    bool fromInflictor = false;
    if (inflictor > MaxClients && IsValidEntity(inflictor))
    {
        char infClass[BUF_MED];
        GetEntityClassname(inflictor, infClass, sizeof(infClass));
        if (StrContains(infClass, "obj_sentrygun", false) == 0 || StrEqual(infClass, "tf_projectile_sentryrocket", false))
        {
            isSentry = true;
            fromInflictor = true;
        }
    }

    if (fromInflictor)
    {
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
    if ((damagetype & DMG_BLAST) != 0 && !isSentry)
    {
        wepMult *= g_cvKbBlastMult.FloatValue;
    }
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

    float burst = isSentry ? pushForce : AddKnockbackBurst(victim, pushForce);

    // The pop is the same for every class (no class resist): below ~150 speed the Zombie stays on the
    // floor and ground friction eats most of the push, which is why it could just walk back in.
    if (onGround && !isSentry && burst > g_cvKbBurstMin.FloatValue)
    {
        curVel[AXIS_Z] = FloatMax(curVel[AXIS_Z], g_cvKbUpwardLift.FloatValue);
    }

    TeleportEntity(victim, NULL_VECTOR, NULL_VECTOR, curVel);
    return burst;
}

float AddKnockbackBurst(int victim, float pushForce)
{
    float now = GetGameTime();
    float since = now - g_flKbBurstTime[victim];
    if (since >= KB_BURST_WINDOW || since < 0.0)
    {
        g_flKbBurst[victim] = 0.0;
    }
    else
    {
        g_flKbBurst[victim] *= 1.0 - since / KB_BURST_WINDOW;
    }
    g_flKbBurst[victim] += pushForce;
    g_flKbBurstTime[victim] = now;
    return g_flKbBurst[victim];
}

// Slow after real knockback (Otakutf style): the Zombie can't simply run straight back at the Survivors
// while it is being pushed, and it lasts long enough that sweeping fire across a horde slows all of it.
// A single tiny hit (one pellet far away) doesn't slow; a stream of them (minigun) does.
void TryApplyKnockbackStun(int victim, int attacker, float pushForce)
{
    float dur = g_cvKbStunTime.FloatValue;
    float slow = g_cvKbStunSlow.FloatValue;
    if (dur <= 0.0 || slow <= 0.0 || pushForce <= g_cvKbBurstMin.FloatValue || !IsPlayerAlive(victim))
    {
        return;
    }

    float now = GetGameTime();
    if (now < g_flNextKbStun[victim])
    {
        return;
    }
    g_flNextKbStun[victim] = now + 0.1;
    TF2_StunPlayer(victim, dur, slow, TF_STUNFLAG_SLOWDOWN | TF_STUNFLAG_NOSOUNDOREFFECT, attacker);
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
        if (defIdx == ITEM_FORCE_A_NATURE || defIdx == ITEM_FESTIVE_FORCE_NATURE)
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
    if (client >= 1 && client <= MaxClients && IsWhip(weapon))
    {
        g_flLastWhipSwing[client] = GetGameTime();
    }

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
    if (!hit)
    {
        return Plugin_Continue;
    }

    // Swinging into a wall again and again used to climb forever: one boost per cooldown, and only a few
    // before the Sniper has to land.
    float now = GetGameTime();
    int maxClimbs = g_cvSniperClimbMax.IntValue;
    if (now < g_flNextSniperClimb[client] || (maxClimbs > 0 && g_iSniperClimbsInAir[client] >= maxClimbs))
    {
        return Plugin_Continue;
    }
    g_flNextSniperClimb[client] = now + g_cvSniperClimbCooldown.FloatValue;
    g_iSniperClimbsInAir[client]++;
    RequestFrame(Frame_ApplySniperClimb, GetClientUserId(client));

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
    velocity[AXIS_Z] = g_cvSniperClimbSpeed.FloatValue;
    TeleportEntity(client, NULL_VECTOR, NULL_VECTOR, velocity);
}

float FloatMax(float a, float b)
{
    return (a > b) ? a : b;
}

float FloatMin(float a, float b)
{
    return (a < b) ? a : b;
}
