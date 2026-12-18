#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <regex>
#include <tf2>
#include <tf2_stocks>
// rlze_core is optional: every native call below checks LibraryExists("redline_ze") first
#undef REQUIRE_PLUGIN
#include <redline_ze>
#define REQUIRE_PLUGIN

#define SF_BREAK_TRIGGER_ONLY      1
#define SF_BUTTON_TOUCH_ACTIVATES  256
#define SF_BUTTON_DAMAGE_ACTIVATES 512
#define SF_BUTTON_USE_ACTIVATES    1024

#define FLASHLIGHT_CLICK_SND       "items/flashlight1.wav"
#define DUMMY_BOSS_HP_THRESHOLD    500000

public Plugin myinfo =
{
    name        = "[Redline ZE] Map Bridge, Stage Timers & Entity Glows",
    author      = RLZE_AUTHOR,
    description = "Map-Profile loader, hit-to-press map switches, F-key !fl flashlight, stage auto-win, HUD timers & 3D glows.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

enum struct HudCountdown
{
    bool active;
    int  remaining;
    char label[BUF_LARGE];
}

ConVar g_cvGlowEntities;
ConVar g_cvAnnounceButtons;
ConVar g_cvButtonHitRange;
ConVar g_cvZombieButtons;
ConVar g_cvHudTimers;
ConVar g_cvAllowPointServerCmd;
StringMap g_hCvarOriginals;
StringMap g_hMapTunables;
bool g_bConfigsExecuted; // this map's server.cfg / map configs have run
ConVar g_cvFlashlight;
ConVar g_cvFlashlightRange;
ConVar g_cvStageAutoWin;
ConVar g_cvBlockVoiceSubtitles;
ConVar g_cvHideChatTriggers;
ConVar g_cvHideTeamJoins;
ConVar g_cvShootableDebris;
ConVar g_cvGlowEdictReserve;

Regex  g_hTimeRegex;
Regex  g_hStageWinRegex;
Handle g_hHudTimerSync;
Handle g_hStageWinTimer;

// Per-Map Profile State
ArrayList g_hProfileIgnoreButtons;
ArrayList g_hProfileBossCounters;
ArrayList g_hProfileBossBreakables;
ArrayList g_hProfileHomingTargets;        // profile "homing_targets": entities Survivor rockets curve toward
ArrayList g_hHomingTargetRefs;            // live entities with those names (refreshed every second)
ArrayList g_hHomingRockets;               // Survivor rockets in flight while homing targets exist
ConVar    g_cvRocketHoming;
ConVar    g_cvRocketHomingTurn;
ConVar    g_cvRocketHomingRange;
ConVar    g_cvRocketHomingCone;
ArrayList g_hProfileExtraButtonClasses;   // profile "extra_button_classes": more button-like classnames
ArrayList g_hButtonRefs;                  // EntRefs of every pressable button: rebuilt at round setup, extended on later spawns (no entity-list walk per shot)
float     g_flProfileHurtScale = 1.0;     // profile "hurt_scale": trigger_hurt damage multiplier
bool      g_bEdictCapLogged;              // R4: logged this round that an entity above the cap was skipped
bool      g_bGlowSpriteSkipLogged;        // logged this round that glow orbs were skipped for edict headroom
ArrayList g_hProfileCvarNames;
ArrayList g_hProfileCvarValues;
ArrayList g_hRestorableCvarNames;
ArrayList g_hRestorableCvarOldVals;
ArrayList g_hLockedCvarVals;
bool      g_bCvarLockBusy;
bool      g_bProfileLoaded;               // this map has a profile in configs/redline_ze/maps (it went through the porter)
int       g_iProfileHumanOnlyButtons = -1;
int       g_iProfileStageAutoWin     = -1;
int       g_iActiveBossCounterHp     = 0;

HudCountdown g_Timers[MAX_HUD_TIMERS];
float        g_flLastButtonAnnounce[MAX_EDICT_LIMIT];
bool         g_bButtonPressedOnce[MAX_EDICT_LIMIT];
int          g_iButtonSpriteRef[MAX_EDICT_LIMIT];
int          g_iFlashlightOwner[MAX_EDICT_LIMIT];

float        g_flNextUseTime[MAXPLAYERS + 1];
float        g_flNextButtonHint[MAXPLAYERS + 1];
float        g_flRoundStartTime;
#define STAGE_AUTOWIN_MIN_ROUND_SECS 30.0
#define PROFILE_CSV_LEN 1024
bool         g_bFlashlightOn[MAXPLAYERS + 1];
int          g_iFlashlightRef[MAXPLAYERS + 1];
float        g_flNextFlToggle[MAXPLAYERS + 1];
bool         g_bShownFlTip[MAXPLAYERS + 1];

char         g_szLastMapSay[BUF_TEXT];
float        g_flLastMapSayTime;
bool         g_bThirdPerson[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_hCvarOriginals = new StringMap();
    g_hMapTunables = new StringMap();
    g_cvGlowEntities        = CreateConVar("sm_rlze_entity_glows", "1", "Spawn glowing Green orbs on usable buttons and highlight shootable breakables Yellow.", _, true, 0.0, true, 1.0);
    g_cvAnnounceButtons     = CreateConVar("sm_rlze_announce_buttons", "0", "Announce in chat when a Survivor triggers a map switch (off by default: buttons that can be pressed again spam chat).", _, true, 0.0, true, 1.0);
    g_cvButtonHitRange      = CreateConVar("sm_rlze_button_hit_range", "108.0", "How close (Hammer units, to the nearest edge of the button) a melee swing or shot must be to press a map button.", _, true, 48.0, true, 200.0);
    g_cvZombieButtons       = CreateConVar("sm_rlze_zombie_buttons", "1", "1 = Zombies can press map buttons by hitting them too (CS:S ZE behaviour), 0 = Survivors only. A map profile's human_only_buttons overrides this.", _, true, 0.0, true, 1.0);
    g_cvHudTimers           = CreateConVar("sm_rlze_hud_timers", "1", "Parse map 'say' countdowns into live HUD timers.", _, true, 0.0, true, 1.0);
    g_cvAllowPointServerCmd = CreateConVar("sm_rlze_allow_point_servercmd", "1", "Set sv_allow_point_servercommand to 'always' so ported maps can drive HUD timers / messages. 0 = never (server's own value), 1 = only maps with a profile in configs/redline_ze/maps (ported and reviewed), 2 = every active ZE/ZM map.", _, true, 0.0, true, 2.0);
    g_cvAllowPointServerCmd.AddChangeHook(OnPointServerCmdCvarChanged);
    g_cvFlashlight          = CreateConVar("sm_rlze_flashlight", "1", "Enable F-key (+inspect) and !fl personal dynamic flashlight.", _, true, 0.0, true, 1.0);
    g_cvFlashlightRange     = CreateConVar("sm_rlze_flashlight_range", "950.0", "Maximum reach of the personal flashlight beam in Hammer units.", _, true, 250.0, true, 2000.0);
    g_cvStageAutoWin        = CreateConVar("sm_rlze_stage_autowin", "1", "Award fallback BLU win 6.5s after 'STAGE BEATEN' if the round has not ended yet.", _, true, 0.0, true, 1.0);
    g_cvBlockVoiceSubtitles = CreateConVar("sm_rlze_block_voice_subtitles", "1", "Hide TF2 VoiceSubtitle text while preserving voice audio.", _, true, 0.0, true, 1.0);
    g_cvHideChatTriggers    = CreateConVar("sm_rlze_hide_chat_triggers", "1", "Hide /command (silent trigger) chat text. !commands stay visible.", _, true, 0.0, true, 1.0);
    g_cvHideTeamJoins       = CreateConVar("sm_rlze_hide_team_joins", "1", "Hide the '<player> joined team BLU/RED' chat messages (infection swaps spam them).", _, true, 0.0, true, 1.0);
    g_cvRocketHoming        = CreateConVar("sm_rlze_rocket_homing", "1", "Survivor Soldier rockets curve toward the entities a map profile lists in homing_targets (bosses, moving enemies). Maps without that key are unaffected.", _, true, 0.0, true, 1.0);
    g_cvRocketHomingTurn    = CreateConVar("sm_rlze_rocket_homing_turn", "0.10", "How hard a rocket turns toward its target each tick (0.05 = gentle, 0.3 = sharp).", _, true, 0.01, true, 1.0);
    g_cvRocketHomingRange   = CreateConVar("sm_rlze_rocket_homing_range", "1500.0", "Rockets only home on a target closer than this.", _, true, 100.0, true, 5000.0);
    g_cvRocketHomingCone    = CreateConVar("sm_rlze_rocket_homing_cone", "40.0", "Rockets only home on a target within this many degrees of where they fly (a shot must be aimed roughly at the boss).", _, true, 5.0, true, 90.0);
    CreateTimer(1.0, Timer_RefreshHomingTargets, _, TIMER_REPEAT);
    g_cvShootableDebris     = CreateConVar("sm_rlze_shootable_debris", "1", "Make CS:S 'debris' physboxes (boss hitboxes) hittable by TF2 bullets while players still walk through them.", _, true, 0.0, true, 1.0);
    g_cvGlowEdictReserve    = CreateConVar("sm_rlze_glow_edict_reserve", "256", "Glow orbs (env_sprite) are skipped once fewer than this many free edicts are left, so cosmetics never cause 'no free edicts' on a crowded map. Buttons and breakables keep their colour tint.", _, true, 0.0, true, 1024.0);

    AutoExecConfig(true, "redline_ze_mapbridge");

    HookEvent("player_team", Event_PlayerTeamPre, EventHookMode_Pre);

    g_hTimeRegex     = new Regex("\\b(\\d+)\\s*(?:seconds?|secs?|sec|s)\\b", PCRE_CASELESS);
    // "won't" is not a win ("Map won't be beaten easily"): \b alone would match before the apostrophe
    g_hStageWinRegex = new Regex("\\b(?:stage|level|act|map)\\s*\\d*\\s*(?:beaten|completed?|cleared|won(?!'t|\\xE2\\x80\\x99t))\\b", PCRE_CASELESS);
    g_hHudTimerSync  = CreateHudSynchronizer();

    g_hProfileIgnoreButtons  = new ArrayList(ByteCountToCells(BUF_MED));
    g_hProfileBossCounters   = new ArrayList(ByteCountToCells(BUF_MED));
    g_hProfileBossBreakables = new ArrayList(ByteCountToCells(BUF_MED));
    g_hProfileHomingTargets  = new ArrayList(ByteCountToCells(BUF_MED));
    g_hHomingTargetRefs      = new ArrayList();
    g_hHomingRockets         = new ArrayList();
    g_hProfileExtraButtonClasses = new ArrayList(ByteCountToCells(BUF_MED));
    g_hButtonRefs            = new ArrayList();
    g_hProfileCvarNames      = new ArrayList(ByteCountToCells(BUF_MED));
    g_hProfileCvarValues     = new ArrayList(ByteCountToCells(BUF_MED));
    g_hRestorableCvarNames   = new ArrayList(ByteCountToCells(BUF_MED));
    g_hRestorableCvarOldVals = new ArrayList(ByteCountToCells(BUF_MED));
    g_hLockedCvarVals        = new ArrayList(ByteCountToCells(BUF_MED));

    for (int i = 0; i < MAX_EDICT_LIMIT; i++)
    {
        g_iButtonSpriteRef[i] = INVALID_ENT_REFERENCE;
        g_iFlashlightOwner[i] = 0;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        g_iFlashlightRef[i] = INVALID_ENT_REFERENCE;
    }

    RegServerCmd("roundtime_new", ServerCmd_RoundTimeNew);
    RegConsoleCmd("sm_fl", Command_ToggleFlashlight, "Toggle personal ZE flashlight.");
    RegConsoleCmd("sm_flashlight", Command_ToggleFlashlight, "Toggle personal ZE flashlight.");
    RegConsoleCmd("sm_tp", Command_ThirdPerson, "Switch to third-person view.");
    RegConsoleCmd("sm_thirdperson", Command_ThirdPerson, "Switch to third-person view.");
    RegConsoleCmd("sm_fp", Command_FirstPerson, "Switch back to first-person view.");
    RegConsoleCmd("sm_firstperson", Command_FirstPerson, "Switch back to first-person view.");
    HookEvent("player_spawn", Event_RefreshThirdPerson);
    HookEvent("post_inventory_application", Event_RefreshThirdPerson);
    RegAdminCmd("sm_rlze_reloadprofile", Command_ReloadProfile, ADMFLAG_CONFIG, "Reload the current map's Redline ZE Map Profile.");

    AddCommandListener(Command_InterceptSay, "say");
    AddCommandListener(Command_VoiceMenuButtonHint, "voicemenu");
    AddCommandListener(Command_InspectListener, "+inspect_server");

    UserMsg voiceSubtitle = GetUserMessageId("VoiceSubtitle");
    if (voiceSubtitle != INVALID_MESSAGE_ID)
    {
        HookUserMessage(voiceSubtitle, Hook_VoiceSubtitle, true);
    }

    UserMsg sayText2 = GetUserMessageId("SayText2");
    if (sayText2 != INVALID_MESSAGE_ID)
    {
        HookUserMessage(sayText2, Hook_SayText2, true);
    }

    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_win", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("teamplay_round_stalemate", Event_RoundEnd, EventHookMode_PostNoCopy);
    HookEvent("player_spawn", Event_PlayerSpawn);
    HookEvent("player_death", Event_PlayerDeath);

    LoadCurrentMapProfile();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            OnClientPutInServer(i);
        }
    }

    CreateTimer(1.0, Timer_TickHudCountdowns, _, TIMER_REPEAT);
    CreateTimer(0.2, Timer_SetupMapEntities, _, TIMER_FLAG_NO_MAPCHANGE);
}


public Action Hook_VoiceSubtitle(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
    if (IsRedlineEnabled() && g_cvBlockVoiceSubtitles.BoolValue)
    {
        return Plugin_Handled;
    }
    return Plugin_Continue;
}

public Action Hook_SayText2(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
    if (!IsRedlineEnabled() || !g_cvHideChatTriggers.BoolValue)
    {
        return Plugin_Continue;
    }

    int client = BfReadByte(msg);
    int chat = BfReadByte(msg);
    char messageName[BUF_SMALL];
    char param1[BUF_MED];
    char param2[BUF_TEXT];
    BfReadString(msg, messageName, sizeof(messageName));
    BfReadString(msg, param1, sizeof(param1));
    BfReadString(msg, param2, sizeof(param2));

    if (client >= 0 && client <= MaxClients && chat >= 0
        && (messageName[0] != '\0' || param1[0] != '\0')
        && param2[0] == '/')
    {
        return Plugin_Handled;
    }

    return Plugin_Continue;
}

public void OnPluginEnd()
{
    CancelStageWinTimer();
    RestoreOverriddenConVars();
    RLZE_RestoreConVars(g_hCvarOriginals);
    RLZE_RestoreConVars(g_hMapTunables);
    CleanupButtonSprites();
    CleanupAllFlashlights();
}

// Fail closed: without rlze_core the map bridge (and its server settings) stays off.
bool IsRedlineEnabled()
{
    return (LibraryExists("redline_ze") && RLZE_IsEnabled());
}

bool IsClientZombieSafe(int client)
{
    if (LibraryExists("redline_ze"))
    {
        return RLZE_IsPlayerZombie(client);
    }
    return (TF2_GetClientTeam(client) == TFTeam_Red);
}

bool IsStageAutoWinEnabled()
{
    if (g_iProfileStageAutoWin == 0)
    {
        return false;
    }
    if (g_iProfileStageAutoWin == 1)
    {
        return true;
    }
    return g_cvStageAutoWin.BoolValue;
}

// ========================================================================
// Data-Driven Map Profile Loader (configs/redline_ze/maps/<map>.cfg)
// ========================================================================

void ResetMapProfileDefaults()
{
    g_hProfileIgnoreButtons.Clear();
    g_hProfileBossCounters.Clear();
    g_hProfileBossBreakables.Clear();
    g_hProfileHomingTargets.Clear();
    g_hProfileExtraButtonClasses.Clear();
    g_hProfileCvarNames.Clear();
    g_hProfileCvarValues.Clear();

    g_iProfileHumanOnlyButtons = -1;
    g_iProfileStageAutoWin     = -1;
    g_iActiveBossCounterHp     = 0;
    g_flProfileHurtScale       = 1.0;

    // Built-in sensible admin/stage switch defaults
    g_hProfileIgnoreButtons.PushString("s1_button");
    g_hProfileIgnoreButtons.PushString("s2_button");
    g_hProfileIgnoreButtons.PushString("level1_button");
    g_hProfileIgnoreButtons.PushString("level2_button");
}

void LoadCurrentMapProfile()
{
    ResetMapProfileDefaults();
    g_bProfileLoaded = false;

    char mapName[BUF_MED];
    GetCurrentMap(mapName, sizeof(mapName));
    GetMapDisplayName(mapName, mapName, sizeof(mapName));
    StrToLowerInPlace(mapName);

    char cfgPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, cfgPath, sizeof(cfgPath), "configs/redline_ze/maps/%s.cfg", mapName);

    if (!FileExists(cfgPath))
    {
        return;
    }

    KeyValues kv = new KeyValues("MapProfile");
    if (!kv.ImportFromFile(cfgPath))
    {
        LogError("[Redline ZE] Failed to parse MapProfile KeyValues: %s", cfgPath);
        delete kv;
        return;
    }

    char csvBuf[PROFILE_CSV_LEN];

    kv.GetString("ignore_buttons", csvBuf, sizeof(csvBuf), "");
    if (csvBuf[AXIS_X] != '\0')
    {
        AppendCsvIntoLowerList(csvBuf, g_hProfileIgnoreButtons);
    }

    kv.GetString("boss_counters", csvBuf, sizeof(csvBuf), "");
    if (csvBuf[AXIS_X] != '\0')
    {
        AppendCsvIntoLowerList(csvBuf, g_hProfileBossCounters);
    }

    kv.GetString("boss_breakables", csvBuf, sizeof(csvBuf), "");
    if (csvBuf[AXIS_X] != '\0')
    {
        AppendCsvIntoLowerList(csvBuf, g_hProfileBossBreakables);
    }

    kv.GetString("homing_targets", csvBuf, sizeof(csvBuf), "");
    if (csvBuf[AXIS_X] != '\0')
    {
        AppendCsvIntoLowerList(csvBuf, g_hProfileHomingTargets);
    }

    g_iProfileHumanOnlyButtons = kv.GetNum("human_only_buttons", -1);
    g_iProfileStageAutoWin     = kv.GetNum("stage_autowin", -1);

    kv.GetString("extra_button_classes", csvBuf, sizeof(csvBuf), "");
    if (csvBuf[AXIS_X] != '\0')
    {
        AppendCsvIntoLowerList(csvBuf, g_hProfileExtraButtonClasses);
    }

    g_flProfileHurtScale = kv.GetFloat("hurt_scale", 1.0);
    if (g_flProfileHurtScale <= 0.0)
    {
        LogError("[Redline ZE] MapProfile '%s': hurt_scale must be above 0, got %.2f; using 1.0.", mapName, g_flProfileHurtScale);
        g_flProfileHurtScale = 1.0;
    }

    if (kv.JumpToKey("convars", false))
    {
        if (kv.GotoFirstSubKey(false))
        {
            do
            {
                char cvarName[BUF_MED];
                char cvarVal[BUF_MED];
                kv.GetSectionName(cvarName, sizeof(cvarName));
                kv.GetString(NULL_STRING, cvarVal, sizeof(cvarVal), "");
                if (cvarName[AXIS_X] != '\0')
                {
                    g_hProfileCvarNames.PushString(cvarName);
                    g_hProfileCvarValues.PushString(cvarVal);
                }
            }
            while (kv.GotoNextKey(false));
            kv.GoBack();
        }
        kv.GoBack();
    }

    delete kv;
    g_bProfileLoaded = true;
    LogMessage("[Redline ZE] Loaded MapProfile for '%s' (%d ConVar overrides).", mapName, g_hProfileCvarNames.Length);
}

void ApplyProfileConVars()
{
    RestoreOverriddenConVars();

    if (!IsRedlineEnabled())
    {
        return;
    }

    int count = g_hProfileCvarNames.Length;
    for (int i = 0; i < count; i++)
    {
        char cvarName[BUF_MED];
        char newVal[BUF_MED];
        char oldVal[BUF_MED];
        g_hProfileCvarNames.GetString(i, cvarName, sizeof(cvarName));
        g_hProfileCvarValues.GetString(i, newVal, sizeof(newVal));

        ConVar cv = FindConVar(cvarName);
        if (cv == null)
        {
            LogError("[Redline ZE] MapProfile ConVar '%s' not found.", cvarName);
            continue;
        }

        cv.GetString(oldVal, sizeof(oldVal));
        g_hRestorableCvarNames.PushString(cvarName);
        g_hRestorableCvarOldVals.PushString(oldVal);
        g_hLockedCvarVals.PushString(newVal);
        cv.SetString(newVal);
        cv.AddChangeHook(OnProfileCvarChanged);
    }
}

// The profile is the authority for the cvars it lists: maps that push their own values through
// point_servercommand (e.g. CS:S surf maps forcing sv_accelerate 5) get put back to the profile value.
public void OnProfileCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bCvarLockBusy)
    {
        return;
    }

    char name[BUF_MED];
    convar.GetName(name, sizeof(name));
    int idx = g_hRestorableCvarNames.FindString(name);
    if (idx == -1)
    {
        return;
    }

    char locked[BUF_MED];
    g_hLockedCvarVals.GetString(idx, locked, sizeof(locked));
    // "10" vs "10.000000" (or "0" vs "0.0") is the same value
    if (StrEqual(newValue, locked)
        || (IsNumericText(locked) && IsNumericText(newValue) && FloatAbs(StringToFloat(newValue) - StringToFloat(locked)) < 0.0001))
    {
        return;
    }

    g_bCvarLockBusy = true;
    convar.SetString(locked);
    g_bCvarLockBusy = false;
    LogMessage("[Redline ZE] MapProfile keeps %s at %s (something tried to set %s).", name, locked, newValue);
}

// A plain decimal number such as "0", "-1.5" or "10.000000" (not empty, no letters)
bool IsNumericText(const char[] text)
{
    int i = (text[0] == '-' || text[0] == '+') ? 1 : 0;
    bool digit = false;
    bool dot = false;
    for (; text[i] != '\0'; i++)
    {
        if (text[i] >= '0' && text[i] <= '9')
        {
            digit = true;
        }
        else if (text[i] == '.' && !dot)
        {
            dot = true;
        }
        else
        {
            return false;
        }
    }
    return digit;
}

void RestoreOverriddenConVars()
{
    int count = g_hRestorableCvarNames.Length;
    for (int i = 0; i < count; i++)
    {
        char cvarName[BUF_MED];
        char oldVal[BUF_MED];
        g_hRestorableCvarNames.GetString(i, cvarName, sizeof(cvarName));
        g_hRestorableCvarOldVals.GetString(i, oldVal, sizeof(oldVal));

        ConVar cv = FindConVar(cvarName);
        if (cv != null)
        {
            cv.RemoveChangeHook(OnProfileCvarChanged);
            cv.SetString(oldVal);
        }
    }

    g_hRestorableCvarNames.Clear();
    g_hRestorableCvarOldVals.Clear();
    g_hLockedCvarVals.Clear();
}

void AppendCsvIntoLowerList(const char[] csv, ArrayList list)
{
    int  cursor = 0;
    char token[BUF_MED];

    while (csv[cursor] != '\0')
    {
        int splitIdx = SplitString(csv[cursor], ",", token, sizeof(token));
        if (splitIdx == -1)
        {
            strcopy(token, sizeof(token), csv[cursor]);
            PushUniqueLower(token, list);
            break;
        }
        cursor += splitIdx;
        PushUniqueLower(token, list);
    }
}

void PushUniqueLower(char[] token, ArrayList list)
{
    TrimString(token);
    if (token[AXIS_X] == '\0')
    {
        return;
    }
    StrToLowerInPlace(token);
    if (list.FindString(token) == -1)
    {
        list.PushString(token);
    }
}

void StrToLowerInPlace(char[] str)
{
    int len = strlen(str);
    for (int i = 0; i < len; i++)
    {
        str[i] = CharToLower(str[i]);
    }
}

bool IsEntityNameInProfileList(int ent, ArrayList list)
{
    if (list.Length == 0)
    {
        return false;
    }

    char name[BUF_MED];
    GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
    if (name[AXIS_X] == '\0')
    {
        return false;
    }

    StrToLowerInPlace(name);
    return (list.FindString(name) != -1);
}

bool IsIgnoredAdminButton(int ent)
{
    char name[BUF_MED];
    GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
    if (name[AXIS_X] == '\0')
    {
        return false;
    }

    StrToLowerInPlace(name);
    if (StrContains(name, "admin", false) != -1)
    {
        return true;
    }

    return (g_hProfileIgnoreButtons.FindString(name) != -1);
}

public Action Command_ReloadProfile(int client, int args)
{
    LoadCurrentMapProfile();
    ApplyProfileConVars();
    ApplyPointServerCmd();
    CreateTimer(0.1, Timer_SetupMapEntities, _, TIMER_FLAG_NO_MAPCHANGE);
    ReplyToCommand(client, "[Redline ZE] Reloaded MapProfile and refreshed map entities.");
    return Plugin_Handled;
}

// ========================================================================
// Map & Player Lifecycle
// ========================================================================

public void OnConfigsExecuted()
{
    g_bConfigsExecuted = true;

    // Pre-Redline values come back on non-ZE maps and on unload
    if (!IsRedlineEnabled())
    {
        RLZE_RestoreConVars(g_hCvarOriginals);
        return;
    }

    RLZE_OverrideConVar(g_hCvarOriginals, "tf_allow_player_use", "1");
    RLZE_OverrideConVar(g_hCvarOriginals, "mp_flashlight", "1");
    ApplyPointServerCmd();
    SnapshotMapTunables();
    ApplyProfileConVars();
}

// Movement / physics settings ported maps change through point_servercommand (sv_gravity 200,
// sv_airaccelerate 999999...). Nothing resets them, so they used to leak into the next map.
// Their values are recorded once per map and put back at map end.
static const char g_sMapTunables[][] =
{
    "sv_gravity", "sv_airaccelerate", "sv_accelerate", "sv_friction",
    "sv_wateraccelerate", "sv_maxspeed", "phys_pushscale", "sv_turbophysics"
};

void SnapshotMapTunables()
{
    if (g_hMapTunables.Size > 0)
    {
        return; // already recorded for this map (e.g. rlze_core reloaded mid-map)
    }

    char value[BUF_MED];
    for (int i = 0; i < sizeof(g_sMapTunables); i++)
    {
        ConVar cv = FindConVar(g_sMapTunables[i]);
        if (cv != null)
        {
            cv.GetString(value, sizeof(value));
            g_hMapTunables.SetString(g_sMapTunables[i], value);
        }
    }
}

// Ported CS:S maps drive HUD timers / messages through point_servercommand "say" (most bundled maps
// use it). This lets map entities run server commands, so by default (1) only maps with a profile get
// it: a profile means the map went through the porter, which strips every command outside its
// allowlist. A ZE map dropped on the server by hand, without a profile, keeps the server's own value
// unless the cvar is 2. Turning the cvar off puts the server's own value back right away.
void ApplyPointServerCmd()
{
    int mode = g_cvAllowPointServerCmd.IntValue;
    if (IsRedlineEnabled() && (mode == 2 || (mode == 1 && g_bProfileLoaded)))
    {
        RLZE_OverrideConVar(g_hCvarOriginals, "sv_allow_point_servercommand", "always");
    }
    else
    {
        RLZE_RestoreConVar(g_hCvarOriginals, "sv_allow_point_servercommand");
    }
}

public void OnPointServerCmdCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    ApplyPointServerCmd();
}

// rlze_core unloaded: undo everything this module changed on the server, as if Redline were off.
public void OnLibraryRemoved(const char[] name)
{
    if (!StrEqual(name, "redline_ze"))
    {
        return;
    }

    CancelStageWinTimer();
    RestoreOverriddenConVars();
    RLZE_RestoreConVars(g_hCvarOriginals);
    CleanupButtonSprites();
    CleanupAllFlashlights();
}

// rlze_core (re)loaded: re-apply server settings and map entity setup.
public void OnLibraryAdded(const char[] name)
{
    // At boot rlze_core loads before server.cfg runs: wait for OnConfigsExecuted so the values we
    // remember as "pre-Redline" are the operator's, not engine defaults.
    if (!StrEqual(name, "redline_ze") || !g_bConfigsExecuted || !IsRedlineEnabled())
    {
        return;
    }

    OnConfigsExecuted();
    CreateTimer(0.1, Timer_SetupMapEntities, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapStart()
{
    PrecacheModel("materials/sprites/glow01.vmt", true);
    PrecacheSound(FLASHLIGHT_CLICK_SND, true);

    LoadCurrentMapProfile();
    ClearAllHudTimers();
    g_szLastMapSay[AXIS_X] = '\0';
    g_flLastMapSayTime     = 0.0;

    for (int i = 1; i <= MaxClients; i++)
    {
        g_flNextUseTime[i]  = 0.0;
        g_flNextButtonHint[i] = 0.0;
        g_flNextFlToggle[i] = 0.0;
        g_bShownFlTip[i]    = false;
        g_iFlashlightRef[i] = INVALID_ENT_REFERENCE;
    }
}

public void OnMapEnd()
{
    g_bConfigsExecuted = false;
    CancelStageWinTimer();
    RestoreOverriddenConVars();
    RLZE_RestoreConVars(g_hMapTunables);
    CleanupAllFlashlights();
}

public void OnClientDisconnect(int client)
{
    g_bThirdPerson[client] = false;
    DestroyFlashlightEntity(client);
    g_bFlashlightOn[client]  = false;
    g_bShownFlTip[client]    = false;
    g_flNextFlToggle[client] = 0.0;
    g_flNextUseTime[client]  = 0.0;
    g_flNextButtonHint[client] = 0.0;
}

// Hide "<player> joined team BLU/RED": every infection / round reset swaps teams and floods chat
public Action Event_PlayerTeamPre(Event event, const char[] name, bool dontBroadcast)
{
    if (IsRedlineEnabled() && g_cvHideTeamJoins.BoolValue)
    {
        event.BroadcastDisabled = true;
    }
    return Plugin_Continue;
}

// ------------------------------------------------------------------------
// CS:S "debris" physboxes (boss hitboxes in ze_winter_bash etc.) use COLLISION_GROUP_DEBRIS. CS:S bullets
// trace with MASK_SHOT, which includes debris; TF2 bullets do not, so they pass straight through the boss.
// COLLISION_GROUP_WEAPON keeps the CS:S feel (players walk through) but lets bullets hit it.
// ------------------------------------------------------------------------
#define COLLISION_GROUP_DEBRIS_ID 1
#define COLLISION_GROUP_WEAPON_ID 11

bool g_bMapEntitiesReady;

void MakeDebrisShootable(int ent)
{
    if (!g_cvShootableDebris.BoolValue || !HasEntProp(ent, Prop_Send, "m_CollisionGroup"))
    {
        return;
    }
    if (GetEntProp(ent, Prop_Data, "m_takedamage") <= 0)
    {
        return;
    }
    if (GetEntProp(ent, Prop_Send, "m_CollisionGroup") == COLLISION_GROUP_DEBRIS_ID)
    {
        SetEntProp(ent, Prop_Send, "m_CollisionGroup", COLLISION_GROUP_WEAPON_ID);
    }
}

bool IsPressableButtonClass(const char[] classname)
{
    if (StrEqual(classname, "func_button") || StrEqual(classname, "func_rot_button"))
    {
        return true;
    }

    char cls[BUF_MED];
    for (int i = 0; i < g_hProfileExtraButtonClasses.Length; i++)
    {
        g_hProfileExtraButtonClasses.GetString(i, cls, sizeof(cls));
        if (StrEqual(classname, cls, false))
        {
            return true;
        }
    }
    return false;
}

public void OnButtonSpawnPost(int entity)
{
    g_hButtonRefs.Push(EntIndexToEntRef(entity));
}

bool IsShootableClass(const char[] classname)
{
    return StrEqual(classname, "func_breakable") || StrContains(classname, "func_physbox") == 0
        || StrContains(classname, "prop_physics") == 0;
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity <= MaxClients)
    {
        return;
    }
    if (IsShootableClass(classname))
    {
        SDKHook(entity, SDKHook_SpawnPost, OnShootableSpawnPost);
    }
    else if (IsPressableButtonClass(classname))
    {
        SDKHook(entity, SDKHook_SpawnPost, OnButtonSpawnPost);
    }
    else if (StrEqual(classname, "math_counter"))
    {
        SDKHook(entity, SDKHook_SpawnPost, OnBossCounterSpawnPost);
    }
    else if (StrEqual(classname, "tf_projectile_rocket") && g_hHomingTargetRefs.Length > 0)
    {
        RequestFrame(Frame_TrackHomingRocket, EntIndexToEntRef(entity));
    }
}

// ========================================================================
// Homing rockets (opt-in per map): Survivor Soldier rockets curve toward the bosses / moving enemies a
// map profile lists in "homing_targets", which can move faster than a rocket flies. Only rockets already
// flying roughly at a target, in range and in sight, turn, and only gently: aiming still matters.
// ========================================================================

public Action Timer_RefreshHomingTargets(Handle timer)
{
    g_hHomingTargetRefs.Clear();
    if (!g_cvRocketHoming.BoolValue || g_hProfileHomingTargets.Length == 0 || !IsRedlineEnabled()
        || !LibraryExists("redline_ze") || !RLZE_IsRoundActive())
    {
        g_hHomingRockets.Clear();
        return Plugin_Continue;
    }

    int maxEnts = GetMaxEntities();
    for (int ent = MaxClients + 1; ent < maxEnts; ent++)
    {
        if (IsValidEntity(ent) && HasEntProp(ent, Prop_Data, "m_iName") && HasEntProp(ent, Prop_Send, "m_vecMins")
            && IsEntityNameInProfileList(ent, g_hProfileHomingTargets))
        {
            g_hHomingTargetRefs.Push(EntIndexToEntRef(ent));
        }
    }
    return Plugin_Continue;
}

public void Frame_TrackHomingRocket(int ref)
{
    int rocket = EntRefToEntIndex(ref);
    if (rocket == INVALID_ENT_REFERENCE || !IsValidEntity(rocket) || !LibraryExists("redline_ze"))
    {
        return;
    }

    int owner = GetEntPropEnt(rocket, Prop_Send, "m_hOwnerEntity");
    if (owner >= 1 && owner <= MaxClients && IsClientInGame(owner) && !RLZE_IsPlayerZombie(owner)
        && TF2_GetPlayerClass(owner) == TFClass_Soldier)
    {
        g_hHomingRockets.Push(ref);
    }
}

public void OnGameFrame()
{
    if (g_hHomingRockets == null || g_hHomingRockets.Length == 0)
    {
        return;
    }

    float turn = g_cvRocketHomingTurn.FloatValue;
    float range = g_cvRocketHomingRange.FloatValue;
    float minDot = Cosine(DegToRad(g_cvRocketHomingCone.FloatValue));

    for (int i = g_hHomingRockets.Length - 1; i >= 0; i--)
    {
        int rocket = EntRefToEntIndex(g_hHomingRockets.Get(i));
        if (rocket == INVALID_ENT_REFERENCE || !IsValidEntity(rocket))
        {
            g_hHomingRockets.Erase(i);
            continue;
        }

        float pos[VEC3_LEN];
        float vel[VEC3_LEN];
        GetEntPropVector(rocket, Prop_Data, "m_vecAbsOrigin", pos);
        GetEntPropVector(rocket, Prop_Data, "m_vecAbsVelocity", vel);
        float speed = GetVectorLength(vel);
        if (speed < 1.0)
        {
            continue;
        }
        float dir[VEC3_LEN];
        NormalizeVector(vel, dir);

        float aim[VEC3_LEN];
        if (!FindHomingTarget(rocket, pos, dir, range, minDot, aim))
        {
            continue;
        }

        for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
        {
            dir[axis] += (aim[axis] - dir[axis]) * turn;
        }
        NormalizeVector(dir, dir);
        ScaleVector(dir, speed);

        float ang[VEC3_LEN];
        GetVectorAngles(dir, ang);
        TeleportEntity(rocket, NULL_VECTOR, ang, dir);
    }
}

// The closest-to-the-flight-path target in range, cone and sight; aim = unit vector toward its center
bool FindHomingTarget(int rocket, const float pos[VEC3_LEN], const float dir[VEC3_LEN], float range, float minDot, float aim[VEC3_LEN])
{
    float bestDot = minDot;
    bool found = false;
    for (int t = 0; t < g_hHomingTargetRefs.Length; t++)
    {
        int target = EntRefToEntIndex(g_hHomingTargetRefs.Get(t));
        if (target == INVALID_ENT_REFERENCE || !IsValidEntity(target))
        {
            continue;
        }

        float worldMin[VEC3_LEN];
        float worldMax[VEC3_LEN];
        float center[VEC3_LEN];
        GetEntityWorldBounds(target, worldMin, worldMax, center);

        float to[VEC3_LEN];
        MakeVectorFromPoints(pos, center, to);
        float dist = GetVectorLength(to);
        if (dist < 1.0 || dist > range)
        {
            continue;
        }
        ScaleVector(to, 1.0 / dist);

        float dot = GetVectorDotProduct(dir, to);
        if (dot <= bestDot || !HasHomingLineOfSight(rocket, pos, center, target))
        {
            continue;
        }
        bestDot = dot;
        aim = to;
        found = true;
    }
    return found;
}

int g_iHomingTraceRocket;

bool HasHomingLineOfSight(int rocket, const float from[VEC3_LEN], const float to[VEC3_LEN], int target)
{
    g_iHomingTraceRocket = rocket;
    Handle tr = TR_TraceRayFilterEx(from, to, MASK_SOLID_BRUSHONLY, RayType_EndPoint, TraceFilter_HomingLos);
    bool clear = !TR_DidHit(tr) || TR_GetEntityIndex(tr) == target;
    delete tr;
    return clear;
}

public bool TraceFilter_HomingLos(int entity, int contentsMask)
{
    return entity != g_iHomingTraceRocket && (entity == 0 || entity > MaxClients);
}

public void OnShootableSpawnPost(int entity)
{
    RequestFrame(Frame_SetupSpawnedShootable, EntIndexToEntRef(entity));
}

// Entities spawned after round setup (point_template bosses) get the debris fix and the HP hint hook too
public void Frame_SetupSpawnedShootable(int ref)
{
    int ent = EntRefToEntIndex(ref);
    if (ent == INVALID_ENT_REFERENCE || !IsValidEntity(ent) || !IsRedlineEnabled())
    {
        return;
    }

    MakeDebrisShootable(ent);

    if (g_bMapEntitiesReady && GetEntProp(ent, Prop_Data, "m_iHealth") > 0 && GetEntProp(ent, Prop_Data, "m_takedamage") > 0)
    {
        SDKHook(ent, SDKHook_OnTakeDamagePost, OnBreakableDamagedPost);
    }
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    CancelStageWinTimer();
    g_iActiveBossCounterHp = 0;
    g_bMapEntitiesReady = false;
    g_flRoundStartTime = GetGameTime();

    if (!IsRedlineEnabled())
    {
        return;
    }

    ClearAllHudTimers();
    CreateTimer(0.35, Timer_SetupMapEntities, _, TIMER_FLAG_NO_MAPCHANGE);
    PrintToChatAll("%s \x07EBEBEBHit \x073BFF6Fgreen-glowing buttons\x07EBEBEB with your melee (or shoot them up close) to press them. \x07FFD700E\x07EBEBEB is for items.", RLZE_CHAT_TAG);
}

public void Event_RoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    CancelStageWinTimer();
    ClearAllHudTimers();
    CleanupButtonSprites();
    CleanupAllFlashlights();
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsRedlineEnabled())
    {
        return;
    }

    RequestFrame(Frame_OnPlayerSpawnPost, event.GetInt("userid"));
}

public void Frame_OnPlayerSpawnPost(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client) || !IsPlayerAlive(client))
    {
        return;
    }

    if (g_cvFlashlight.BoolValue)
    {
        if (g_bFlashlightOn[client])
        {
            EnsureFlashlightEntity(client);
        }
        else if (!g_bShownFlTip[client])
        {
            g_bShownFlTip[client] = true;
            PrintToChat(client, "%s \x07EBEBEBDark tunnel ahead? Press \x07FFD700F \x07EBEBEB(or type \x07FFD700!fl\x07EBEBEB) to toggle your Flashlight!", RLZE_CHAT_TAG);
        }
    }
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0)
    {
        DestroyFlashlightEntity(client);
    }
}

// ========================================================================
// !tp / !thirdperson and !fp / !firstperson: works for everyone, on every map and team
// ========================================================================

void ApplyThirdPerson(int client)
{
    SetVariantInt(g_bThirdPerson[client] ? 1 : 0);
    AcceptEntityInput(client, "SetForcedTauntCam");
}

public Action Command_ThirdPerson(int client, int args)
{
    return SetClientThirdPerson(client, true);
}

public Action Command_FirstPerson(int client, int args)
{
    return SetClientThirdPerson(client, false);
}

Action SetClientThirdPerson(int client, bool thirdPerson)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    g_bThirdPerson[client] = thirdPerson;
    if (IsPlayerAlive(client))
    {
        ApplyThirdPerson(client);
    }
    PrintToChat(client, "%s \x07EBEBEB%s view. Type \x07FFD700%s \x07EBEBEBto switch back.", RLZE_CHAT_TAG,
        thirdPerson ? "Third-person" : "First-person", thirdPerson ? "!fp" : "!tp");
    return Plugin_Handled;
}

// Respawning, infection and resupply reset the forced camera: put the player's choice back
public void Event_RefreshThirdPerson(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0 && g_bThirdPerson[client])
    {
        RequestFrame(Frame_RefreshThirdPerson, event.GetInt("userid"));
    }
}

public void Frame_RefreshThirdPerson(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client > 0 && IsClientInGame(client) && IsPlayerAlive(client) && g_bThirdPerson[client])
    {
        ApplyThirdPerson(client);
    }
}

// ========================================================================
// F-Key (+inspect_server), impulse 100 & !fl Personal Dynamic Flashlight
// ========================================================================

public Action Command_ToggleFlashlight(int client, int args)
{
    if (!IsRedlineEnabled() || !g_cvFlashlight.BoolValue || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    ToggleClientFlashlight(client, true);
    return Plugin_Handled;
}

public Action Command_InspectListener(int client, const char[] command, int argc)
{
    if (IsRedlineEnabled() && g_cvFlashlight.BoolValue && client > 0 && IsClientInGame(client) && IsPlayerAlive(client))
    {
        ToggleClientFlashlight(client, false);
    }
    return Plugin_Continue;
}

public Action OnClientCommandKeyValues(int client, KeyValues kv)
{
    if (!IsRedlineEnabled() || !g_cvFlashlight.BoolValue || client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return Plugin_Continue;
    }

    char cmd[BUF_SMALL];
    if (kv.GetSectionName(cmd, sizeof(cmd)) && StrEqual(cmd, "+inspect_server", false))
    {
        ToggleClientFlashlight(client, false);
    }
    return Plugin_Continue;
}

void ToggleClientFlashlight(int client, bool notifyChat)
{
    if (IsFakeClient(client))
    {
        return;
    }

    float now = GetGameTime();
    if (now < g_flNextFlToggle[client])
    {
        return;
    }
    g_flNextFlToggle[client] = now + 0.30;

    g_bFlashlightOn[client] = !g_bFlashlightOn[client];

    if (g_bFlashlightOn[client] && IsPlayerAlive(client))
    {
        EnsureFlashlightEntity(client);
        UpdateClientFlashlightPos(client);
    }
    else
    {
        DestroyFlashlightEntity(client);
    }

    EmitSoundToClient(client, FLASHLIGHT_CLICK_SND, _, SNDCHAN_ITEM, SNDLEVEL_NORMAL, SND_NOFLAGS, 0.65);

    if (notifyChat)
    {
        PrintToChat(client, "%s \x07EBEBEBFlashlight: %s", RLZE_CHAT_TAG, g_bFlashlightOn[client] ? "\x073BFF6FON" : "\x07FF5050OFF");
    }
}

void EnsureFlashlightEntity(int client)
{
    int existing = EntRefToEntIndex(g_iFlashlightRef[client]);
    if (existing != INVALID_ENT_REFERENCE && IsValidEntity(existing))
    {
        return;
    }

    int light = CreateEntityByName("light_dynamic");
    if (light == -1)
    {
        return;
    }

    DispatchKeyValue(light, "_light", "200 200 185 255");
    DispatchKeyValue(light, "brightness", "2");
    DispatchKeyValueFloat(light, "spotlight_radius", 320.0);
    DispatchKeyValueFloat(light, "distance", 480.0);
    DispatchKeyValue(light, "inner_cone", "45");
    DispatchKeyValue(light, "cone", "75");
    DispatchKeyValue(light, "style", "0");
    DispatchSpawn(light);
    ActivateEntity(light);
    AcceptEntityInput(light, "TurnOn");

    if (light > 0 && light < MAX_EDICT_LIMIT)
    {
        g_iFlashlightOwner[light] = client;
    }

    SDKHook(light, SDKHook_SetTransmit, OnFlashlightTransmit);
    g_iFlashlightRef[client] = EntIndexToEntRef(light);
}

public Action OnFlashlightTransmit(int entity, int client)
{
    if (entity > 0 && entity < MAX_EDICT_LIMIT && g_iFlashlightOwner[entity] == client)
    {
        return Plugin_Continue;
    }
    return Plugin_Handled;
}

void UpdateClientFlashlightPos(int client)
{
    int light = EntRefToEntIndex(g_iFlashlightRef[client]);
    if (light == INVALID_ENT_REFERENCE || !IsValidEntity(light))
    {
        g_iFlashlightRef[client] = INVALID_ENT_REFERENCE;
        return;
    }


    float eyePos[VEC3_LEN];
    float eyeAng[VEC3_LEN];
    float fwd[VEC3_LEN];
    GetClientEyePosition(client, eyePos);
    GetClientEyeAngles(client, eyeAng);
    GetAngleVectors(eyeAng, fwd, NULL_VECTOR, NULL_VECTOR);

    Handle trace = TR_TraceRayFilterEx(eyePos, eyeAng, MASK_SHOT, RayType_Infinite, TraceFilter_IgnorePlayers, client);

    float endPos[VEC3_LEN];
    float maxDist = g_cvFlashlightRange.FloatValue;

    if (TR_DidHit(trace))
    {
        TR_GetEndPosition(endPos, trace);
        float dist = GetVectorDistance(eyePos, endPos);
        if (dist > maxDist)
        {
            for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
            {
                endPos[axis] = eyePos[axis] + (fwd[axis] * maxDist);
            }
        }
        else
        {
            float pullBack = (dist > 28.0) ? 20.0 : (dist * 0.5);
            for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
            {
                endPos[axis] -= fwd[axis] * pullBack;
            }
        }
    }
    else
    {
        for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
        {
            endPos[axis] = eyePos[axis] + (fwd[axis] * maxDist);
        }
    }

    delete trace;
    TeleportEntity(light, endPos, eyeAng, NULL_VECTOR);
}

public bool TraceFilter_IgnorePlayers(int entity, int contentsMask, any data)
{
    if (entity >= 1 && entity <= MaxClients)
    {
        return false;
    }
    return true;
}

void DestroyFlashlightEntity(int client)
{
    int light = EntRefToEntIndex(g_iFlashlightRef[client]);
    if (light != INVALID_ENT_REFERENCE && IsValidEntity(light))
    {
        if (light > 0 && light < MAX_EDICT_LIMIT)
        {
            g_iFlashlightOwner[light] = 0;
        }
        AcceptEntityInput(light, "TurnOff");
        RemoveEntity(light);
    }
    g_iFlashlightRef[client] = INVALID_ENT_REFERENCE;
}

void CleanupAllFlashlights()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        DestroyFlashlightEntity(i);
    }
}

// ========================================================================
// Profile hurt_scale: CS:S trigger_hurts are tuned for 100 HP players
// ========================================================================

public void OnClientPutInServer(int client)
{
    SDKHook(client, SDKHook_OnTakeDamage, OnClientTakeDamage_HurtScale);
}

public Action OnClientTakeDamage_HurtScale(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
    if (g_flProfileHurtScale == 1.0 || inflictor <= MaxClients || !IsValidEntity(inflictor) || !IsRedlineEnabled())
    {
        return Plugin_Continue;
    }

    char cls[BUF_SMALL];
    GetEntityClassname(inflictor, cls, sizeof(cls));
    if (!StrEqual(cls, "trigger_hurt", false))
    {
        return Plugin_Continue;
    }

    damage *= g_flProfileHurtScale;
    return Plugin_Changed;
}

// R4: the per-edict arrays stop at MAX_EDICT_LIMIT. Say so once per round instead of failing silently.
void LogEntityAboveEdictCap(int ent, const char[] what)
{
    if (g_bEdictCapLogged)
    {
        return;
    }
    g_bEdictCapLogged = true;

    char cls[BUF_MED];
    char name[BUF_MED];
    GetEntityClassname(ent, cls, sizeof(cls));
    GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
    LogMessage("[Redline ZE] Entity %d (%s '%s') is above the %d edict cap: its %s is skipped (logged once per round).",
        ent, cls, name, MAX_EDICT_LIMIT, what);
}

// ========================================================================
// Map buttons: pressed by a melee swing or a shot fired within melee range (Otakutf style).
// E (MEDIC!) no longer presses map buttons, so it is free for held items in rlze_items.
// ========================================================================

// Every weapon attack goes through CalcIsAttackCritical (melee swings, hitscan, projectiles), and only
// when the weapon really fires: an empty clip or a weapon still on cooldown doesn't press anything.
public Action TF2_CalcIsAttackCritical(int client, int weapon, char[] weaponname, bool &result)
{
    if (IsRedlineEnabled() && client > 0 && client <= MaxClients && IsClientInGame(client) && IsPlayerAlive(client))
    {
        TryPressLookedAtButton(client);
    }
    return Plugin_Continue;
}

// E while looking at a button: teach the new control instead of doing nothing. Never blocks the
// command, so held items (rlze_items) and the MEDIC! call still get the key.
public Action Command_VoiceMenuButtonHint(int client, const char[] command, int argc)
{
    if (!IsRedlineEnabled() || client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client) || argc < 2
        || !CanClientPressButtons(client))
    {
        return Plugin_Continue;
    }

    char catStr[BUF_TINY];
    char subStr[BUF_TINY];
    GetCmdArg(1, catStr, sizeof(catStr));
    GetCmdArg(2, subStr, sizeof(subStr));
    if (StringToInt(catStr) != 0 || StringToInt(subStr) != 0)
    {
        return Plugin_Continue;
    }

    float now = GetGameTime();
    if (now >= g_flNextButtonHint[client] && FindAimedButton(client) != -1)
    {
        g_flNextButtonHint[client] = now + 3.0;
        PrintHintText(client, "Hit this button with your melee (or shoot it up close) to press it");
    }
    return Plugin_Continue;
}

bool CanClientPressButtons(int client)
{
    bool humanOnly = (g_iProfileHumanOnlyButtons == -1) ? !g_cvZombieButtons.BoolValue : (g_iProfileHumanOnlyButtons != 0);
    return !(humanOnly && IsClientZombieSafe(client));
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse)
{
    if (!IsRedlineEnabled() || !IsClientInGame(client) || !IsPlayerAlive(client) || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    Action res = Plugin_Continue;

    if (impulse == 100 && g_cvFlashlight.BoolValue)
    {
        ToggleClientFlashlight(client, false);
        impulse = 0;
        res = Plugin_Changed;
    }

    if (g_bFlashlightOn[client] && g_cvFlashlight.BoolValue)
    {
        UpdateClientFlashlightPos(client);
    }

    return res;
}

bool TryPressLookedAtButton(int client)
{
    if (!CanClientPressButtons(client))
    {
        return false;
    }

    float now = GetGameTime();
    if (now < g_flNextUseTime[client])
    {
        return false;
    }

    int bestBtn = FindAimedButton(client);
    if (bestBtn != -1)
    {
        g_flNextUseTime[client] = now + 0.35;
        AcceptEntityInput(bestBtn, "Use", client, client);
        return true;
    }

    return false;
}

int FindAimedButton(int client)
{
    float eyePos[VEC3_LEN];
    float eyeAng[VEC3_LEN];
    float fwd[VEC3_LEN];
    GetClientEyePosition(client, eyePos);
    GetClientEyeAngles(client, eyeAng);
    GetAngleVectors(eyeAng, fwd, NULL_VECTOR, NULL_VECTOR);

    int   bestEnt = -1;
    float bestDot = 0.65;

    for (int i = g_hButtonRefs.Length - 1; i >= 0; i--)
    {
        int ent = EntRefToEntIndex(g_hButtonRefs.Get(i));
        if (ent == INVALID_ENT_REFERENCE)
        {
            g_hButtonRefs.Erase(i);  // removed since it was cached
            continue;
        }

        if (IsIgnoredAdminButton(ent) || IsButtonCarriedByPlayer(ent))
        {
            continue;
        }

        if (HasEntProp(ent, Prop_Data, "m_bLocked") && GetEntProp(ent, Prop_Data, "m_bLocked") != 0)
        {
            continue;
        }
        if (ent < MAX_EDICT_LIMIT && g_bButtonPressedOnce[ent] && HasEntProp(ent, Prop_Data, "m_flWait"))
        {
            float waitVal = GetEntPropFloat(ent, Prop_Data, "m_flWait");
            if (waitVal < 0.0)
            {
                continue;
            }
        }
        else if (ent >= MAX_EDICT_LIMIT)
        {
            LogEntityAboveEdictCap(ent, "one-shot button check");
        }

        // Profile extra_button_classes may name a class without button spawnflags
        int spawnFlags = HasEntProp(ent, Prop_Data, "m_spawnflags") ? GetEntProp(ent, Prop_Data, "m_spawnflags") : 0;
        if ((spawnFlags & (SF_BUTTON_USE_ACTIVATES | SF_BUTTON_TOUCH_ACTIVATES)) == 0 &&
            (spawnFlags & SF_BUTTON_DAMAGE_ACTIVATES) != 0)
        {
            continue;
        }

        float worldMin[VEC3_LEN];
        float worldMax[VEC3_LEN];
        float center[VEC3_LEN];
        GetEntityWorldBounds(ent, worldMin, worldMax, center);

        float closest[VEC3_LEN];
        closest[AXIS_X] = ClampFloat(eyePos[AXIS_X], worldMin[AXIS_X], worldMax[AXIS_X]);
        closest[AXIS_Y] = ClampFloat(eyePos[AXIS_Y], worldMin[AXIS_Y], worldMax[AXIS_Y]);
        closest[AXIS_Z] = ClampFloat(eyePos[AXIS_Z], worldMin[AXIS_Z], worldMax[AXIS_Z]);

        if (GetVectorDistance(eyePos, closest) > g_cvButtonHitRange.FloatValue)
        {
            continue;
        }

        float toCenter[VEC3_LEN];
        MakeVectorFromPoints(eyePos, center, toCenter);
        NormalizeVector(toCenter, toCenter);

        float dot = GetVectorDotProduct(fwd, toCenter);
        if (dot > bestDot && IsButtonReachable(client, ent, eyePos, closest))
        {
            bestDot = dot;
            bestEnt = ent;
        }
    }

    return bestEnt;
}

// Item buttons ride on the holder (parented to the player or to an item carrier parented to them).
// rlze_items presses those itself; hitting them here would fire the item on every swing or shot.
bool IsButtonCarriedByPlayer(int ent)
{
    int parent = GetEntPropEnt(ent, Prop_Data, "m_hMoveParent");
    for (int depth = 0; depth < 8 && parent != -1; depth++)
    {
        if (parent >= 1 && parent <= MaxClients)
        {
            return true;
        }
        parent = GetEntPropEnt(parent, Prop_Data, "m_hMoveParent");
    }
    return false;
}

// No pressing through walls: trace to the nearest point of the button's bounds. Only brush geometry
// blocks (MASK_SOLID_BRUSHONLY), so a prop a button is wrapped around doesn't hide it.
bool IsButtonReachable(int client, int button, const float eyePos[VEC3_LEN], const float target[VEC3_LEN])
{
    Handle trace = TR_TraceRayFilterEx(eyePos, target, MASK_SOLID_BRUSHONLY, RayType_EndPoint, TraceFilter_IgnorePlayers, client);
    bool reachable = true;
    if (TR_DidHit(trace) && TR_GetEntityIndex(trace) != button)
    {
        float hitPos[VEC3_LEN];
        TR_GetEndPosition(hitPos, trace);
        reachable = (GetVectorDistance(hitPos, target) <= 4.0);
    }
    delete trace;
    return reachable;
}

void GetEntityWorldBounds(int ent, float worldMin[VEC3_LEN], float worldMax[VEC3_LEN], float center[VEC3_LEN])
{
    float origin[VEC3_LEN];
    float mins[VEC3_LEN];
    float maxs[VEC3_LEN];
    // World-space origin: m_vecOrigin is parent-relative for buttons parented to movers (elevators, trams, item carriers)
    GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", origin);
    GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);

    for (int axis = AXIS_X; axis <= AXIS_Z; axis++)
    {
        worldMin[axis] = origin[axis] + mins[axis];
        worldMax[axis] = origin[axis] + maxs[axis];
        center[axis]   = (worldMin[axis] + worldMax[axis]) * 0.5;
    }
}

float ClampFloat(float val, float minVal, float maxVal)
{
    if (val < minVal)
    {
        return minVal;
    }
    if (val > maxVal)
    {
        return maxVal;
    }
    return val;
}

// ========================================================================
// Map Server Commands, Stage-Win Fallback & HUD Stage Countdown Parser
// ========================================================================

public Action ServerCmd_RoundTimeNew(int args)
{
    if (!IsRedlineEnabled() || args < 1)
    {
        return Plugin_Handled;
    }

    char timeArg[BUF_SMALL];
    GetCmdArg(1, timeArg, sizeof(timeArg));
    int secs = StringToInt(timeArg);

    if (secs > 0 && LibraryExists("redline_ze"))
    {
        RLZE_SetRoundTime(secs);
    }
    return Plugin_Handled;
}

public Action Command_InterceptSay(int client, const char[] command, int argc)
{
    if (!IsRedlineEnabled() || client != 0 || argc < 1)
    {
        return Plugin_Continue;
    }

    char rawText[BUF_TEXT];
    GetCmdArgString(rawText, sizeof(rawText));
    StripQuotes(rawText);
    CleanMapBannerText(rawText, sizeof(rawText));

    if (rawText[AXIS_X] == '\0')
    {
        return Plugin_Handled;
    }

    float now = GetGameTime();
    if ((now - g_flLastMapSayTime) < 0.15 && StrEqual(rawText, g_szLastMapSay, false))
    {
        return Plugin_Handled;
    }
    strcopy(g_szLastMapSay, sizeof(g_szLastMapSay), rawText);
    g_flLastMapSayTime = now;

    PrintToChatAll("\x07FF3B3B[Map] \x07FFD700%s", rawText);

    // Only arm the fallback win once the outbreak has happened and the round has run a while: some maps
    // announce "Stage 1 cleared!" at the start of the next stage, which used to end that new round.
    if (IsStageAutoWinEnabled() && g_hStageWinRegex != null && g_hStageWinRegex.Match(rawText) > 0
        && IsStageWinArmable())
    {
        CancelStageWinTimer();
        g_hStageWinTimer = CreateTimer(6.5, Timer_ForceStageBlueWin);
        // Stage beaten: dead Zombies must not respawn and spill into the win (core also makes sure
        // the round really ends, so this can't leave a Zombie-less round running).
        if (LibraryExists("redline_ze"))
        {
            RLZE_BlockRespawnsStageCleared();
        }
    }

    if (g_cvHudTimers.BoolValue && g_hTimeRegex != null && g_hTimeRegex.Match(rawText) > 0)
    {
        char secStr[BUF_TINY];
        g_hTimeRegex.GetSubString(1, secStr, sizeof(secStr));
        int seconds = StringToInt(secStr);

        if (seconds >= 3 && seconds <= 300)
        {
            char label[BUF_LARGE];
            ExtractTimerLabel(rawText, secStr, label, sizeof(label));
            AddOrUpdateHudTimer(label, seconds);
        }
    }

    return Plugin_Handled;
}

bool IsStageWinArmable()
{
    if (!LibraryExists("redline_ze") || !RLZE_IsRoundActive())
    {
        return false;
    }
    if (GetGameTime() - g_flRoundStartTime < STAGE_AUTOWIN_MIN_ROUND_SECS)
    {
        LogMessage("[Redline ZE] Ignored stage-clear message %.0fs into the round (too early for an auto-win).", GetGameTime() - g_flRoundStartTime);
        return false;
    }
    return true;
}

void CancelStageWinTimer()
{
    if (g_hStageWinTimer != null)
    {
        delete g_hStageWinTimer;
        g_hStageWinTimer = null;
    }
}

public Action Timer_ForceStageBlueWin(Handle timer)
{
    g_hStageWinTimer = null;

    if (!IsRedlineEnabled())
    {
        return Plugin_Stop;
    }

    int winEnt = CreateEntityByName("game_round_win");
    if (winEnt != -1)
    {
        DispatchKeyValue(winEnt, "force_map_reset", "1");
        DispatchKeyValue(winEnt, "switch_teams", "0");
        DispatchKeyValue(winEnt, "TeamNum", "3");
        DispatchSpawn(winEnt);

        SetVariantString("OnRoundWin !self:Kill::0.2:1");
        AcceptEntityInput(winEnt, "AddOutput");

        SetVariantInt(view_as<int>(TFTeam_Blue));
        AcceptEntityInput(winEnt, "SetTeam");
        AcceptEntityInput(winEnt, "RoundWin");

        PrintToChatAll("%s \x0766CCFFStage cleared! \x07EBEBEBAdvancing to next stage...", RLZE_CHAT_TAG);
    }

    return Plugin_Stop;
}

void CleanMapBannerText(char[] buffer, int maxlen)
{
    TrimString(buffer);
    int len = strlen(buffer);

    int start = 0;
    while (start < len && (buffer[start] == '*' || buffer[start] == ' ' || buffer[start] == '>'))
    {
        start++;
    }

    int end = len - 1;
    while (end >= start && (buffer[end] == '*' || buffer[end] == ' ' || buffer[end] == '<'))
    {
        buffer[end] = '\0';
        end--;
    }

    if (start > 0)
    {
        strcopy(buffer, maxlen, buffer[start]);
    }
}

void ExtractTimerLabel(const char[] fullText, const char[] secStr, char[] outLabel, int maxLen)
{
    // Normalize bare countdowns (e.g. "30 seconds" -> "15 seconds" -> "5 seconds") into one updating slot
    if (StrContains(fullText, secStr, false) == 0)
    {
        strcopy(outLabel, maxLen, "Hold / Gate");
        return;
    }

    char needle[BUF_SMALL];

    Format(needle, sizeof(needle), " in %s", secStr);
    int pos = StrContains(fullText, needle, false);

    if (pos <= 2)
    {
        Format(needle, sizeof(needle), " for another %s", secStr);
        pos = StrContains(fullText, needle, false);
    }
    if (pos <= 2)
    {
        Format(needle, sizeof(needle), " for %s", secStr);
        pos = StrContains(fullText, needle, false);
    }

    if (pos > 2)
    {
        strcopy(outLabel, maxLen, fullText);
        if (pos < maxLen)
        {
            outLabel[pos] = '\0';
        }
        TrimString(outLabel);
        return;
    }

    strcopy(outLabel, maxLen, fullText);
}

void AddOrUpdateHudTimer(const char[] label, int seconds)
{
    for (int i = 0; i < MAX_HUD_TIMERS; i++)
    {
        if (g_Timers[i].active && StrEqual(g_Timers[i].label, label, false))
        {
            g_Timers[i].remaining = seconds;
            return;
        }
    }

    for (int i = 0; i < MAX_HUD_TIMERS; i++)
    {
        if (!g_Timers[i].active)
        {
            g_Timers[i].active    = true;
            g_Timers[i].remaining = seconds;
            strcopy(g_Timers[i].label, BUF_LARGE, label);
            return;
        }
    }

    int minIdx = 0;
    for (int i = 1; i < MAX_HUD_TIMERS; i++)
    {
        if (g_Timers[i].remaining < g_Timers[minIdx].remaining)
        {
            minIdx = i;
        }
    }
    g_Timers[minIdx].active    = true;
    g_Timers[minIdx].remaining = seconds;
    strcopy(g_Timers[minIdx].label, BUF_LARGE, label);
}

public Action Timer_TickHudCountdowns(Handle timer)
{
    if (!IsRedlineEnabled())
    {
        return Plugin_Continue;
    }

    char hudBuf[BUF_TEXT];
    bool anyActive = false;

    for (int i = 0; i < MAX_HUD_TIMERS; i++)
    {
        if (!g_Timers[i].active)
        {
            continue;
        }

        anyActive = true;
        char line[BUF_LARGE + BUF_SMALL];
        if (g_Timers[i].remaining > 0)
        {
            Format(line, sizeof(line), "⏱ %s: %ds\n", g_Timers[i].label, g_Timers[i].remaining);
            g_Timers[i].remaining--;
        }
        else
        {
            Format(line, sizeof(line), "✔ %s: CLEAR!\n", g_Timers[i].label);
            g_Timers[i].active = false;
        }
        StrCat(hudBuf, sizeof(hudBuf), line);
    }

    if (anyActive)
    {
        SetHudTextParams(-1.0, 0.12, 1.5, 255, 225, 75, 255, 0, 0.0, 0.0, 0.0);
        for (int client = 1; client <= MaxClients; client++)
        {
            if (IsClientInGame(client) && !IsFakeClient(client))
            {
                ShowSyncHudText(client, g_hHudTimerSync, "%s", hudBuf);
            }
        }
    }

    return Plugin_Continue;
}

void ClearAllHudTimers()
{
    for (int i = 0; i < MAX_HUD_TIMERS; i++)
    {
        g_Timers[i].active        = false;
        g_Timers[i].remaining     = 0;
        g_Timers[i].label[AXIS_X] = '\0';
    }
}

// ========================================================================
// Glowing Green Button Orbs, Breakables & Boss math_counter Hooks
// ========================================================================

public Action Timer_SetupMapEntities(Handle timer)
{
    if (!IsRedlineEnabled())
    {
        return Plugin_Stop;
    }

    CleanupButtonSprites();
    g_bEdictCapLogged = false;
    g_bGlowSpriteSkipLogged = false;

    for (int i = 0; i < MAX_EDICT_LIMIT; i++)
    {
        g_flLastButtonAnnounce[i] = 0.0;
        g_bButtonPressedOnce[i]   = false;
    }

    g_hButtonRefs.Clear();
    SetupMapButtons("func_button");
    SetupMapButtons("func_rot_button");

    char extraClass[BUF_MED];
    for (int i = 0; i < g_hProfileExtraButtonClasses.Length; i++)
    {
        g_hProfileExtraButtonClasses.GetString(i, extraClass, sizeof(extraClass));
        SetupMapButtons(extraClass);
    }

    SetupMapBreakables("func_breakable");
    SetupMapBreakables("func_physbox");
    SetupMapBreakables("func_physbox_multiplayer");
    SetupMapBreakables("prop_physics");
    SetupMapBreakables("prop_physics_multiplayer");

    SetupBossMathCounters();
    g_bMapEntitiesReady = true;

    return Plugin_Stop;
}

void SetupMapButtons(const char[] classname)
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, classname)) != -1)
    {
        // Cached even when ignored: FindAimedButton re-checks the ignore list on every lookup
        g_hButtonRefs.Push(EntIndexToEntRef(ent));

        if (IsIgnoredAdminButton(ent))
        {
            continue;
        }

        HookSingleEntityOutput(ent, "OnPressed", OnMapButtonPressed);

        if (!g_cvGlowEntities.BoolValue)
        {
            continue;
        }

        if (IsBrushVisiblyRendered(ent))
        {
            SetEntityRenderMode(ent, RENDER_TRANSCOLOR);
            SetEntityRenderColor(ent, 60, 255, 90, 255);
        }

        if (ent > 0 && ent < MAX_EDICT_LIMIT)
        {
            g_iButtonSpriteRef[ent] = SpawnButtonGlowSprite(ent, "60 255 90");
        }
        else if (ent >= MAX_EDICT_LIMIT)
        {
            LogEntityAboveEdictCap(ent, "button glow");
        }
    }
}

int SpawnButtonGlowSprite(int buttonEnt, const char[] rgbColor, float scale = 0.45)
{
    // Edict headroom guard: the orbs are cosmetic, players' weapons and projectiles are not
    int used = GetEntityCount();
    if (used >= GetMaxEntities() - g_cvGlowEdictReserve.IntValue)
    {
        if (!g_bGlowSpriteSkipLogged)
        {
            g_bGlowSpriteSkipLogged = true;
            LogMessage("[Redline ZE] %d of %d edicts in use: skipping the remaining button/breakable glow orbs this round (sm_rlze_glow_edict_reserve %d). Tints stay.",
                used, GetMaxEntities(), g_cvGlowEdictReserve.IntValue);
        }
        return INVALID_ENT_REFERENCE;
    }

    int sprite = CreateEntityByName("env_sprite");
    if (sprite == -1)
    {
        return INVALID_ENT_REFERENCE;
    }

    float worldMin[VEC3_LEN];
    float worldMax[VEC3_LEN];
    float center[VEC3_LEN];
    GetEntityWorldBounds(buttonEnt, worldMin, worldMax, center);

    DispatchKeyValue(sprite, "model", "materials/sprites/glow01.vmt");
    DispatchKeyValue(sprite, "rendermode", "9");
    DispatchKeyValue(sprite, "renderamt", "215");
    DispatchKeyValue(sprite, "rendercolor", rgbColor);
    DispatchKeyValueFloat(sprite, "scale", scale);
    DispatchKeyValue(sprite, "GlowProxySize", "16.0");
    DispatchSpawn(sprite);
    ActivateEntity(sprite);

    TeleportEntity(sprite, center, NULL_VECTOR, NULL_VECTOR);
    SetVariantString("!activator");
    AcceptEntityInput(sprite, "SetParent", buttonEnt);
    AcceptEntityInput(sprite, "ShowSprite");

    return EntIndexToEntRef(sprite);
}

void CleanupButtonSprites()
{
    for (int i = 0; i < MAX_EDICT_LIMIT; i++)
    {
        int sprite = EntRefToEntIndex(g_iButtonSpriteRef[i]);
        if (sprite != INVALID_ENT_REFERENCE && IsValidEntity(sprite))
        {
            RemoveEntity(sprite);
        }
        g_iButtonSpriteRef[i] = INVALID_ENT_REFERENCE;
    }
}

void SetupMapBreakables(const char[] classname)
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, classname)) != -1)
    {
        MakeDebrisShootable(ent);

        int hp         = GetEntProp(ent, Prop_Data, "m_iHealth");
        int takeDmg    = GetEntProp(ent, Prop_Data, "m_takedamage");
        int spawnFlags = GetEntProp(ent, Prop_Data, "m_spawnflags");

        if (hp <= 0 || takeDmg <= 0 || (spawnFlags & SF_BREAK_TRIGGER_ONLY) != 0)
        {
            continue;
        }

        SDKHook(ent, SDKHook_OnTakeDamagePost, OnBreakableDamagedPost);

        if (g_cvGlowEntities.BoolValue && IsBrushVisiblyRendered(ent))
        {
            SetEntityRenderMode(ent, RENDER_TRANSCOLOR);
            SetEntityRenderColor(ent, 255, 235, 50, 255);

            // Yellow glow orb so planks / gates / barricades are easy to spot (skip boss HP dummies)
            if (ent > 0 && ent < MAX_EDICT_LIMIT && hp < DUMMY_BOSS_HP_THRESHOLD
                && !IsEntityNameInProfileList(ent, g_hProfileBossBreakables))
            {
                g_iButtonSpriteRef[ent] = SpawnButtonGlowSprite(ent, "255 215 40", 0.7);
            }
            else if (ent >= MAX_EDICT_LIMIT && hp < DUMMY_BOSS_HP_THRESHOLD)
            {
                LogEntityAboveEdictCap(ent, "breakable glow");
            }
        }
    }
}

void SetupBossMathCounters()
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "math_counter")) != -1)
    {
        HookBossCounterIfNamed(ent);
    }
}

void HookBossCounterIfNamed(int ent)
{
    char name[BUF_MED];
    GetEntPropString(ent, Prop_Data, "m_iName", name, sizeof(name));
    if (name[AXIS_X] == '\0')
    {
        return;
    }

    StrToLowerInPlace(name);
    bool matchesProfile = (g_hProfileBossCounters.FindString(name) != -1);
    bool matchesGeneric = (StrContains(name, "boss", false) != -1 && StrContains(name, "hp", false) != -1);

    if (matchesProfile || matchesGeneric)
    {
        HookSingleEntityOutput(ent, "OutValue", OnBossCounterOutValue);
    }
}

public void OnBossCounterSpawnPost(int entity)
{
    RequestFrame(Frame_HookSpawnedBossCounter, EntIndexToEntRef(entity));
}

public void Frame_HookSpawnedBossCounter(int ref)
{
    int ent = EntRefToEntIndex(ref);
    if (ent != INVALID_ENT_REFERENCE && IsValidEntity(ent) && g_bMapEntitiesReady && IsRedlineEnabled())
    {
        HookBossCounterIfNamed(ent);
    }
}

public void OnBossCounterOutValue(const char[] output, int caller, int activator, float delay)
{
    if (caller <= 0 || !IsValidEntity(caller))
    {
        return;
    }

    int offs = FindDataMapInfo(caller, "m_OutValue");
    if (offs >= 0)
    {
        int val = RoundToNearest(GetEntDataFloat(caller, offs));
        if (val >= 0)
        {
            g_iActiveBossCounterHp = val;
        }
    }
}

bool IsBrushVisiblyRendered(int ent)
{
    if (HasEntProp(ent, Prop_Send, "m_fEffects"))
    {
        if ((GetEntProp(ent, Prop_Send, "m_fEffects") & EF_NODRAW_FLAG) != 0)
        {
            return false;
        }
    }

    RenderMode mode = GetEntityRenderMode(ent);
    if (mode == RENDER_NONE)
    {
        return false;
    }

    int clrOffset = GetEntSendPropOffs(ent, "m_clrRender");
    if (clrOffset > 0 && mode != RENDER_NORMAL)
    {
        int alpha = GetEntData(ent, clrOffset + AXIS_Z + 1, 1);
        if (alpha < 50)
        {
            return false;
        }
    }

    return true;
}

public void OnMapButtonPressed(const char[] output, int caller, int activator, float delay)
{
    if (caller <= 0 || !IsValidEntity(caller))
    {
        return;
    }

    if (caller < MAX_EDICT_LIMIT)
    {
        g_bButtonPressedOnce[caller] = true;
    }
    else
    {
        LogEntityAboveEdictCap(caller, "button state");
    }

    if (g_cvGlowEntities.BoolValue && !IsIgnoredAdminButton(caller))
    {
        if (IsBrushVisiblyRendered(caller))
        {
            SetEntityRenderMode(caller, RENDER_TRANSCOLOR);
            SetEntityRenderColor(caller, 255, 80, 50, 255);
        }

        if (caller < MAX_EDICT_LIMIT)
        {
            int sprite = EntRefToEntIndex(g_iButtonSpriteRef[caller]);
            if (sprite != INVALID_ENT_REFERENCE && IsValidEntity(sprite))
            {
                SetVariantString("255 80 50");
                AcceptEntityInput(sprite, "Color");
            }
        }
    }

    if (!g_cvAnnounceButtons.BoolValue || activator < 1 || activator > MaxClients || !IsClientInGame(activator))
    {
        return;
    }

    float now = GetGameTime();
    if (caller < MAX_EDICT_LIMIT && (now - g_flLastButtonAnnounce[caller]) < 5.0)
    {
        return;
    }
    if (caller < MAX_EDICT_LIMIT)
    {
        g_flLastButtonAnnounce[caller] = now;
    }

    char targetName[BUF_MED];
    GetEntPropString(caller, Prop_Data, "m_iName", targetName, sizeof(targetName));
    if (targetName[AXIS_X] != '\0')
    {
        PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBtriggered switch \x07FFD700%s\x07EBEBEB!", RLZE_CHAT_TAG, activator, targetName);
    }
    else
    {
        PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBtriggered a \x07FFD700map switch\x07EBEBEB!", RLZE_CHAT_TAG, activator);
    }
}

public void OnBreakableDamagedPost(int victim, int attacker, int inflictor, float damage, int damagetype)
{
    if (attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker) || IsFakeClient(attacker))
    {
        return;
    }

    int hp = GetEntProp(victim, Prop_Data, "m_iHealth");
    if (hp <= 0)
    {
        return;
    }

    if (hp >= DUMMY_BOSS_HP_THRESHOLD || IsEntityNameInProfileList(victim, g_hProfileBossBreakables))
    {
        if (g_iActiveBossCounterHp > 0)
        {
            PrintHintText(attacker, "Boss HP: %d", g_iActiveBossCounterHp);
        }
        return;
    }

    PrintHintText(attacker, "Objective / Barricade HP: %d", hp);
}
