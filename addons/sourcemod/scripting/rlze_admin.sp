#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <tf2>
#include <tf2_stocks>
// Admin tools must keep working (kills, restart, teleports, announcements) with rlze_core disabled
#undef REQUIRE_PLUGIN
#include <redline_ze>
#include <adminmenu>
#define REQUIRE_PLUGIN

public Plugin myinfo =
{
    name        = "[Redline ZE] Admin Tools",
    author      = RLZE_AUTHOR,
    description = "ZE admin commands: kill teams, restart / end rounds, round timer, respawn, infect / cure, teleports, announcements and the !rlzeadmin menu.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

// ========================================================================
// How it works
//
// Teams: RED = Zombies, BLU = Survivors. Team commands accept both names (!killzombies = !killred,
// !killhumans = !killblu). Two extra target selectors work in every admin command (also stock ones like
// sm_slay / sm_freeze): @zombies (RED) and @survivors (BLU). (@humans is SourceMod's own "not a bot".)
//
// Everything that changes Zombie / Survivor state (infect, cure, respawn, force win, round timer, slay)
// goes through rlze_core natives, so lives, Alpha status, the win checks and the round-end watchdog stay
// right. Kills, restart, teleports and announcements fall back to plain SourceMod when core is missing.
//
// Every action is logged with LogAction and shown with ShowActivity2 (sm_show_activity decides who
// sees the admin's name). Targets respect admin immunity through ProcessTargetString.
//
// Flags (change them in admin_overrides.cfg by command name):
//   ADMFLAG_SLAY      (f) kills, zslay, respawn, infect, human, bring, goto
//   ADMFLAG_CHANGEMAP (g) restart round, force win, round timer
//   ADMFLAG_CHAT      (j) announce
//   ADMFLAG_GENERIC   (b) the !rlzeadmin menu (each entry still checks its own command's flag)
// ========================================================================

#define KILL_ALL        0
#define KILL_ZOMBIES    1
#define KILL_SURVIVORS  2

#define RESTART_DEFAULT_SECS 3
#define RESTART_MAX_SECS     60
#define MENU_TIME_STEP       60

// Player-picker actions from the menu
#define PICK_RESPAWN    0
#define PICK_INFECT     1
#define PICK_HUMAN      2
#define PICK_BRING      3
#define PICK_GOTO       4
#define PICK_SLAY       5
#define PICK_TYPES      6

static const char g_sPickCmd[PICK_TYPES][] = { "sm_respawn", "sm_infect", "sm_human", "sm_bring", "sm_goto", "sm_zslay" };
static const char g_sPickTitle[PICK_TYPES][] = { "Respawn a player", "Make a player a Zombie", "Make a player a Survivor",
    "Bring a player to you", "Go to a player", "Slay a player (no Zombie life used)" };

char g_sTag[BUF_MED];

TopMenu g_hAdminMenu;
TopMenuObject g_oCategory = INVALID_TOPMENUOBJECT;
bool g_bFromAdminMenu[MAXPLAYERS + 1];

public void OnPluginStart()
{
    LoadTranslations("common.phrases");
    Format(g_sTag, sizeof(g_sTag), "%s ", RLZE_CHAT_TAG);

    // Kills
    RegAdminCmd("sm_killall",       Cmd_KillAll,       ADMFLAG_SLAY, "Kill every living player.");
    RegAdminCmd("sm_killzombies",   Cmd_KillZombies,   ADMFLAG_SLAY, "Kill every living Zombie (RED). Costs no Zombie life.");
    RegAdminCmd("sm_killred",       Cmd_KillZombies,   ADMFLAG_SLAY, "Kill every living Zombie (RED). Costs no Zombie life.");
    RegAdminCmd("sm_killhumans",    Cmd_KillSurvivors, ADMFLAG_SLAY, "Kill every living Survivor (BLU).");
    RegAdminCmd("sm_killsurvivors", Cmd_KillSurvivors, ADMFLAG_SLAY, "Kill every living Survivor (BLU).");
    RegAdminCmd("sm_killblu",       Cmd_KillSurvivors, ADMFLAG_SLAY, "Kill every living Survivor (BLU).");
    RegAdminCmd("sm_killblue",      Cmd_KillSurvivors, ADMFLAG_SLAY, "Kill every living Survivor (BLU).");
    RegAdminCmd("sm_zslay",         Cmd_ZSlay,         ADMFLAG_SLAY, "sm_zslay <#userid|name|@selector> - Slay without using a Zombie life or counting as a map kill.");

    // Round control
    RegAdminCmd("sm_restartround",  Cmd_RestartRound,  ADMFLAG_CHANGEMAP, "sm_restartround [seconds] - Restart the round (no winner).");
    RegAdminCmd("sm_rr",            Cmd_RestartRound,  ADMFLAG_CHANGEMAP, "sm_rr [seconds] - Restart the round (no winner).");
    RegAdminCmd("sm_forcewin",      Cmd_ForceWin,      ADMFLAG_CHANGEMAP, "sm_forcewin <zombies|survivors> - End the round with a win for that team.");
    RegAdminCmd("sm_roundtime",     Cmd_RoundTime,     ADMFLAG_CHANGEMAP, "sm_roundtime <seconds|Nm> - Set the time left this round.");
    RegAdminCmd("sm_addtime",       Cmd_AddTime,       ADMFLAG_CHANGEMAP, "sm_addtime <seconds|Nm> - Add (or with a minus, remove) round time this round.");

    // Players
    RegAdminCmd("sm_respawn",       Cmd_Respawn,       ADMFLAG_SLAY, "sm_respawn <target> - Respawn dead players (Survivor in setup, Zombie after the outbreak).");
    RegAdminCmd("sm_zspawn",        Cmd_Respawn,       ADMFLAG_SLAY, "sm_zspawn <target> - Respawn dead players (Survivor in setup, Zombie after the outbreak).");
    RegAdminCmd("sm_infect",        Cmd_Infect,        ADMFLAG_SLAY, "sm_infect <target> [alpha 0/1] - Turn players into Zombies (after the outbreak).");
    RegAdminCmd("sm_human",         Cmd_Human,         ADMFLAG_SLAY, "sm_human <target> - Turn Zombies back into Survivors.");
    RegAdminCmd("sm_makehuman",     Cmd_Human,         ADMFLAG_SLAY, "sm_makehuman <target> - Turn Zombies back into Survivors.");
    RegAdminCmd("sm_bring",         Cmd_Bring,         ADMFLAG_SLAY, "sm_bring <target> - Teleport players to you.");
    RegAdminCmd("sm_goto",          Cmd_Goto,          ADMFLAG_SLAY, "sm_goto <target> - Teleport yourself to a player.");

    // Chat
    RegAdminCmd("sm_announce",      Cmd_Announce,      ADMFLAG_CHAT, "sm_announce <text> - Announcement in chat and in the middle of the screen.");
    RegAdminCmd("sm_ann",           Cmd_Announce,      ADMFLAG_CHAT, "sm_ann <text> - Announcement in chat and in the middle of the screen.");

    // Menu
    RegAdminCmd("sm_rlzeadmin",     Cmd_Menu,          ADMFLAG_GENERIC, "Open the Redline ZE admin menu.");
    RegAdminCmd("sm_zeadmin",       Cmd_Menu,          ADMFLAG_GENERIC, "Open the Redline ZE admin menu.");

    AddMultiTargetFilter("@zombies", Filter_Zombies, "all Zombies", false);
    AddMultiTargetFilter("@survivors", Filter_Survivors, "all Survivors", false);
}

public void OnPluginEnd()
{
    RemoveMultiTargetFilter("@zombies", Filter_Zombies);
    RemoveMultiTargetFilter("@survivors", Filter_Survivors);
}

public void OnAllPluginsLoaded()
{
    TopMenu topMenu;
    if (LibraryExists("adminmenu") && ((topMenu = GetAdminTopMenu()) != null))
    {
        OnAdminMenuCreated(topMenu);
        OnAdminMenuReady(topMenu);
    }
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "adminmenu"))
    {
        g_hAdminMenu = null;
        g_oCategory = INVALID_TOPMENUOBJECT;
    }
}

bool CoreLoaded()
{
    return LibraryExists("redline_ze");
}

// Core loaded and Redline running on this map: needed for anything that changes Zombie / Survivor state
bool CoreActive(int client)
{
    if (!CoreLoaded())
    {
        ReplyToCommand(client, "%sThis needs rlze_core, which is not loaded.", g_sTag);
        return false;
    }
    if (!RLZE_IsEnabled())
    {
        ReplyToCommand(client, "%sRedline ZE is not running on this map.", g_sTag);
        return false;
    }
    return true;
}

// ========================================================================
// Target selectors: @zombies / @survivors
// ========================================================================

public bool Filter_Zombies(const char[] pattern, ArrayList clients)
{
    return FilterTeam(TFTeam_Red, clients);
}

public bool Filter_Survivors(const char[] pattern, ArrayList clients)
{
    return FilterTeam(TFTeam_Blue, clients);
}

bool FilterTeam(TFTeam team, ArrayList clients)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && TF2_GetClientTeam(i) == team)
        {
            clients.Push(i);
        }
    }
    return true;
}

// ========================================================================
// Shared helpers
// ========================================================================

// Returns the target count, or 0 after replying with the reason no one matched
int FindTargets(int client, const char[] pattern, int filter, int[] targets, char[] targetName, int nameLen, bool &ml)
{
    int count = ProcessTargetString(pattern, client, targets, MAXPLAYERS, filter, targetName, nameLen, ml);
    if (count <= 0)
    {
        ReplyToTargetError(client, count);
        return 0;
    }
    return count;
}

void ShowTargetActivity(int client, const char[] action, const char[] targetName, bool ml)
{
    if (ml)
    {
        ShowActivity2(client, g_sTag, "%s %t.", action, targetName);
    }
    else
    {
        ShowActivity2(client, g_sTag, "%s %s.", action, targetName);
    }
}

void SlayClient(int target)
{
    if (CoreLoaded())
    {
        RLZE_AdminSlay(target);
    }
    else
    {
        ForcePlayerSuicide(target);
    }
}

// "90" -> 90, "5m" -> 300, "-2m" -> -120, "30s" -> 30. Returns false on junk.
bool ParseSeconds(const char[] text, int &seconds)
{
    int len = strlen(text);
    if (len == 0)
    {
        return false;
    }

    int mult = 1;
    char num[BUF_TINY];
    strcopy(num, sizeof(num), text);
    char last = CharToLower(text[len - 1]);
    if (last == 'm' || last == 's')
    {
        mult = (last == 'm') ? 60 : 1;
        num[len - 1] = '\0';
    }

    int value;
    if (num[0] == '\0' || StringToIntEx(num, value) != strlen(num))
    {
        return false;
    }
    // Way past any round length; also keeps "99999999m" from overflowing when multiplied
    if (value > 100000 || value < -100000)
    {
        return false;
    }
    seconds = value * mult;
    return true;
}

void FormatClock(int seconds, char[] buffer, int maxlen)
{
    Format(buffer, maxlen, "%d:%02d", seconds / 60, seconds % 60);
}

TFTeam ParseTeam(const char[] text)
{
    if (StrEqual(text, "zombies", false) || StrEqual(text, "zombie", false) || StrEqual(text, "z", false)
        || StrEqual(text, "red", false))
    {
        return TFTeam_Red;
    }
    if (StrEqual(text, "survivors", false) || StrEqual(text, "survivor", false) || StrEqual(text, "humans", false)
        || StrEqual(text, "human", false) || StrEqual(text, "s", false) || StrEqual(text, "h", false)
        || StrEqual(text, "blu", false) || StrEqual(text, "blue", false))
    {
        return TFTeam_Blue;
    }
    return TFTeam_Unassigned;
}

// ========================================================================
// Kills
// ========================================================================

public Action Cmd_KillAll(int client, int args)
{
    DoKillGroup(client, KILL_ALL);
    return Plugin_Handled;
}

public Action Cmd_KillZombies(int client, int args)
{
    DoKillGroup(client, KILL_ZOMBIES);
    return Plugin_Handled;
}

public Action Cmd_KillSurvivors(int client, int args)
{
    DoKillGroup(client, KILL_SURVIVORS);
    return Plugin_Handled;
}

void DoKillGroup(int client, int group)
{
    static const char patterns[][] = { "@alive", "@red", "@blue" };
    static const char labels[][]   = { "every player", "all Zombies (RED)", "all Survivors (BLU)" };

    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = ProcessTargetString(patterns[group], client, targets, MAXPLAYERS, COMMAND_FILTER_ALIVE,
        targetName, sizeof(targetName), ml);
    if (count <= 0)
    {
        ReplyToCommand(client, "%sNobody to kill: no living %s you can target.", g_sTag,
            (group == KILL_ZOMBIES) ? "Zombie" : (group == KILL_SURVIVORS) ? "Survivor" : "player");
        return;
    }

    for (int i = 0; i < count; i++)
    {
        SlayClient(targets[i]);
    }

    ShowActivity2(client, g_sTag, "Killed %s.", labels[group]);
    LogAction(client, -1, "\"%L\" killed %s (%d player%s).", client, labels[group], count, (count == 1) ? "" : "s");
}

public Action Cmd_ZSlay(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_zslay <#userid|name|@zombies|@survivors>", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    DoZSlay(client, pattern);
    return Plugin_Handled;
}

void DoZSlay(int client, const char[] pattern)
{
    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = FindTargets(client, pattern, COMMAND_FILTER_ALIVE, targets, targetName, sizeof(targetName), ml);
    for (int i = 0; i < count; i++)
    {
        SlayClient(targets[i]);
        LogAction(client, targets[i], "\"%L\" slew \"%L\".", client, targets[i]);
    }
    if (count > 0)
    {
        ShowTargetActivity(client, "Slew", targetName, ml);
    }
}

// ========================================================================
// Round control
// ========================================================================

public Action Cmd_RestartRound(int client, int args)
{
    int secs = RESTART_DEFAULT_SECS;
    if (args >= 1)
    {
        char arg[BUF_TINY];
        GetCmdArg(1, arg, sizeof(arg));
        if (!ParseSeconds(arg, secs))
        {
            ReplyToCommand(client, "%sUsage: sm_restartround [seconds]", g_sTag);
            return Plugin_Handled;
        }
    }
    DoRestartRound(client, secs);
    return Plugin_Handled;
}

// mp_restartround restarts only the round (team scores and the round count stay, so mp_maxrounds still
// rotates the map). mp_restartgame is the fallback if a game build lacks it. rlze_core treats the new
// round like any other: fresh setup countdown, new Alphas.
void DoRestartRound(int client, int secs)
{
    if (secs < 1)
    {
        secs = 1;
    }
    else if (secs > RESTART_MAX_SECS)
    {
        secs = RESTART_MAX_SECS;
    }

    char cvarName[BUF_SMALL] = "mp_restartround";
    if (FindConVar(cvarName) == null)
    {
        strcopy(cvarName, sizeof(cvarName), "mp_restartgame");
    }
    ServerCommand("%s %d", cvarName, secs);

    PrintCenterTextAll("Round restarting in %d second%s", secs, (secs == 1) ? "" : "s");
    ShowActivity2(client, g_sTag, "Restarting the round in %d second%s.", secs, (secs == 1) ? "" : "s");
    LogAction(client, -1, "\"%L\" restarted the round (%s %d).", client, cvarName, secs);
}

public Action Cmd_ForceWin(int client, int args)
{
    char arg[BUF_SMALL];
    GetCmdArg(1, arg, sizeof(arg));
    TFTeam team = ParseTeam(arg);
    if (team == TFTeam_Unassigned)
    {
        ReplyToCommand(client, "%sUsage: sm_forcewin <zombies|survivors>  (also red / blu)", g_sTag);
        return Plugin_Handled;
    }
    DoForceWin(client, team);
    return Plugin_Handled;
}

void DoForceWin(int client, TFTeam team)
{
    if (!CoreActive(client))
    {
        return;
    }

    char teamName[BUF_SMALL];
    strcopy(teamName, sizeof(teamName), (team == TFTeam_Red) ? "Zombies" : "Survivors");

    char reason[BUF_LARGE];
    Format(reason, sizeof(reason), "admin %N forced the win", client);
    if (!RLZE_ForceRoundWin(view_as<int>(team), reason))
    {
        ReplyToCommand(client, "%sNo round is running right now.", g_sTag);
        return;
    }

    ShowActivity2(client, g_sTag, "Ended the round: %s win.", teamName);
    LogAction(client, -1, "\"%L\" ended the round with a %s win.", client, teamName);
}

public Action Cmd_RoundTime(int client, int args)
{
    char arg[BUF_TINY];
    GetCmdArg(1, arg, sizeof(arg));
    int secs;
    if (args < 1 || !ParseSeconds(arg, secs) || secs <= 0)
    {
        ReplyToCommand(client, "%sUsage: sm_roundtime <seconds|Nm>  e.g. sm_roundtime 5m", g_sTag);
        return Plugin_Handled;
    }
    DoSetTimeLeft(client, secs, false);
    return Plugin_Handled;
}

public Action Cmd_AddTime(int client, int args)
{
    char arg[BUF_TINY];
    GetCmdArg(1, arg, sizeof(arg));
    int secs;
    if (args < 1 || !ParseSeconds(arg, secs) || secs == 0)
    {
        ReplyToCommand(client, "%sUsage: sm_addtime <seconds|Nm>  e.g. sm_addtime 2m, sm_addtime -60", g_sTag);
        return Plugin_Handled;
    }
    DoSetTimeLeft(client, secs, true);
    return Plugin_Handled;
}

void DoSetTimeLeft(int client, int secs, bool relative)
{
    if (!CoreActive(client))
    {
        return;
    }

    int left = RLZE_GetRoundTimeLeft();
    if (left < 0)
    {
        ReplyToCommand(client, "%sNo round timer is running right now.", g_sTag);
        return;
    }

    int wanted = relative ? left + secs : secs;
    if (!RLZE_SetRoundTimeLeft(wanted))
    {
        ReplyToCommand(client, "%sNo round is running right now.", g_sTag);
        return;
    }

    int now = RLZE_GetRoundTimeLeft();
    char clock[BUF_TINY];
    FormatClock((now >= 0) ? now : wanted, clock, sizeof(clock));
    if (relative)
    {
        ShowActivity2(client, g_sTag, "%s %d seconds %s the round timer (now %s).", (secs > 0) ? "Added" : "Removed",
            (secs > 0) ? secs : -secs, (secs > 0) ? "to" : "from", clock);
    }
    else
    {
        ShowActivity2(client, g_sTag, "Set the round timer to %s.", clock);
    }
    LogAction(client, -1, "\"%L\" set the round time left to %s (was %d s).", client, clock, left);
}

// ========================================================================
// Players
// ========================================================================

public Action Cmd_Respawn(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_respawn <#userid|name|@dead>", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    DoRespawn(client, pattern);
    return Plugin_Handled;
}

void DoRespawn(int client, const char[] pattern)
{
    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = FindTargets(client, pattern, COMMAND_FILTER_DEAD, targets, targetName, sizeof(targetName), ml);
    if (count == 0)
    {
        return;
    }

    bool core = CoreLoaded() && RLZE_IsEnabled();
    int done = 0;
    for (int i = 0; i < count; i++)
    {
        int target = targets[i];
        bool ok;
        if (core)
        {
            ok = RLZE_RespawnPlayer(target);
        }
        else
        {
            TFTeam team = TF2_GetClientTeam(target);
            ok = (team == TFTeam_Red || team == TFTeam_Blue);
            if (ok)
            {
                TF2_RespawnPlayer(target);
            }
        }

        if (ok)
        {
            done++;
            LogAction(client, target, "\"%L\" respawned \"%L\".", client, target);
        }
    }

    if (done == 0)
    {
        ReplyToCommand(client, "%sNobody was respawned (spectators who chose to watch are left alone).", g_sTag);
        return;
    }
    ShowTargetActivity(client, "Respawned", targetName, ml);
}

public Action Cmd_Infect(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_infect <#userid|name|@survivors> [alpha 0/1]", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    bool alpha = false;
    if (args >= 2)
    {
        char alphaArg[BUF_TINY];
        GetCmdArg(2, alphaArg, sizeof(alphaArg));
        alpha = (StringToInt(alphaArg) != 0);
    }
    DoInfect(client, pattern, alpha);
    return Plugin_Handled;
}

void DoInfect(int client, const char[] pattern, bool alpha)
{
    if (!CoreActive(client))
    {
        return;
    }
    if (!RLZE_HasOutbreakStarted())
    {
        ReplyToCommand(client, "%sWait for the outbreak (first infection) before infecting players.", g_sTag);
        return;
    }

    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = FindTargets(client, pattern, 0, targets, targetName, sizeof(targetName), ml);
    if (count == 0)
    {
        return;
    }

    int done = 0;
    for (int i = 0; i < count; i++)
    {
        int target = targets[i];
        TFTeam team = TF2_GetClientTeam(target);
        if (team != TFTeam_Blue || RLZE_IsPlayerZombie(target))
        {
            continue; // already a Zombie, or a spectator
        }

        RLZE_InfectClient(target, 0, alpha);
        done++;
        LogAction(client, target, "\"%L\" infected \"%L\"%s.", client, target, alpha ? " as an Alpha" : "");
    }

    if (done == 0)
    {
        ReplyToCommand(client, "%sNo Survivor among those targets.", g_sTag);
        return;
    }
    ShowTargetActivity(client, alpha ? "Made an Alpha Zombie of" : "Infected", targetName, ml);
}

public Action Cmd_Human(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_human <#userid|name|@zombies>", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    DoHuman(client, pattern);
    return Plugin_Handled;
}

void DoHuman(int client, const char[] pattern)
{
    if (!CoreActive(client))
    {
        return;
    }

    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = FindTargets(client, pattern, 0, targets, targetName, sizeof(targetName), ml);
    if (count == 0)
    {
        return;
    }

    int done = 0;
    for (int i = 0; i < count; i++)
    {
        int target = targets[i];
        // A living Survivor is already human; a dead one (or an out-of-lives Zombie) can be brought back
        if (TF2_GetClientTeam(target) == TFTeam_Blue && IsPlayerAlive(target) && !RLZE_IsPlayerZombie(target))
        {
            continue;
        }
        if (RLZE_MakeHuman(target))
        {
            done++;
            PrintToChat(target, "%sAn admin made you a \x0766CCFFSurvivor\x07EBEBEB again.", g_sTag);
            LogAction(client, target, "\"%L\" made \"%L\" a Survivor.", client, target);
        }
    }

    if (done == 0)
    {
        ReplyToCommand(client, "%sNo Zombie among those targets (spectators are left alone).", g_sTag);
        return;
    }
    ShowTargetActivity(client, "Made a Survivor of", targetName, ml);
}

public Action Cmd_Bring(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_bring <#userid|name|@selector>", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    DoBring(client, pattern);
    return Plugin_Handled;
}

void DoBring(int client, const char[] pattern)
{
    if (client == 0 || !IsPlayerAlive(client))
    {
        ReplyToCommand(client, "%sYou must be alive in game to bring players.", g_sTag);
        return;
    }

    int targets[MAXPLAYERS];
    char targetName[MAX_TARGET_LENGTH];
    bool ml;
    int count = FindTargets(client, pattern, COMMAND_FILTER_ALIVE, targets, targetName, sizeof(targetName), ml);
    if (count == 0)
    {
        return;
    }

    float pos[VEC3_LEN];
    GetClientAbsOrigin(client, pos);
    int done = 0;
    for (int i = 0; i < count; i++)
    {
        if (targets[i] == client)
        {
            continue;
        }
        TeleportEntity(targets[i], pos, NULL_VECTOR, view_as<float>({0.0, 0.0, 0.0}));
        done++;
        LogAction(client, targets[i], "\"%L\" brought \"%L\".", client, targets[i]);
    }

    if (done > 0)
    {
        ShowTargetActivity(client, "Brought", targetName, ml);
    }
}

public Action Cmd_Goto(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "%sUsage: sm_goto <#userid|name>", g_sTag);
        return Plugin_Handled;
    }

    char pattern[BUF_MED];
    GetCmdArg(1, pattern, sizeof(pattern));
    // Going to someone does nothing to them: no immunity check
    int target = FindTarget(client, pattern, false, false);
    if (target != -1)
    {
        DoGoto(client, target);
    }
    return Plugin_Handled;
}

void DoGoto(int client, int target)
{
    if (client == 0 || !IsPlayerAlive(client))
    {
        ReplyToCommand(client, "%sYou must be alive in game to teleport.", g_sTag);
        return;
    }
    if (target == client || !IsPlayerAlive(target))
    {
        ReplyToCommand(client, "%sThat player is not alive.", g_sTag);
        return;
    }

    float pos[VEC3_LEN];
    GetClientAbsOrigin(target, pos);
    TeleportEntity(client, pos, NULL_VECTOR, view_as<float>({0.0, 0.0, 0.0}));
    ShowActivity2(client, g_sTag, "Teleported to %N.", target);
    LogAction(client, target, "\"%L\" teleported to \"%L\".", client, target);
}

// ========================================================================
// Announcements
// ========================================================================

public Action Cmd_Announce(int client, int args)
{
    char text[BUF_TEXT];
    GetCmdArgString(text, sizeof(text));
    StripQuotes(text);
    TrimString(text);
    if (text[0] == '\0')
    {
        ReplyToCommand(client, "%sUsage: sm_announce <text>", g_sTag);
        return Plugin_Handled;
    }

    // The text is shown as written: drop colour control bytes so it can't fake other chat lines
    for (int i = 0; text[i] != '\0'; i++)
    {
        if (text[i] > 0 && text[i] < 32)
        {
            text[i] = ' ';
        }
    }

    PrintToChatAll("%s\x07FFD700[Announcement] \x07FFFFFF%s", g_sTag, text);
    PrintCenterTextAll("%s", text);
    LogAction(client, -1, "\"%L\" announced: %s", client, text);
    return Plugin_Handled;
}

// ========================================================================
// Menu: !rlzeadmin, also a "Redline ZE" category in the SourceMod !admin menu
// ========================================================================

public Action Cmd_Menu(int client, int args)
{
    if (client == 0)
    {
        ReplyToCommand(client, "%sThe admin menu works in game only.", g_sTag);
        return Plugin_Handled;
    }
    g_bFromAdminMenu[client] = false;
    ShowMainMenu(client);
    return Plugin_Handled;
}

void AddAccessItem(Menu menu, int client, const char[] info, const char[] display, const char[] command, int flag)
{
    menu.AddItem(info, display, CheckCommandAccess(client, command, flag) ? ITEMDRAW_DEFAULT : ITEMDRAW_DISABLED);
}

void ShowMainMenu(int client)
{
    Menu menu = new Menu(MenuHandler_Main);
    char title[BUF_LARGE];
    int left = (CoreLoaded() && RLZE_IsEnabled()) ? RLZE_GetRoundTimeLeft() : -1;
    if (left >= 0)
    {
        char clock[BUF_TINY];
        FormatClock(left, clock, sizeof(clock));
        Format(title, sizeof(title), "Redline ZE admin  (round time left %s)", clock);
    }
    else
    {
        strcopy(title, sizeof(title), "Redline ZE admin");
    }
    menu.SetTitle(title);

    AddAccessItem(menu, client, "killall",   "Kill all players",                 "sm_killall", ADMFLAG_SLAY);
    AddAccessItem(menu, client, "killz",     "Kill all Zombies (RED)",           "sm_killzombies", ADMFLAG_SLAY);
    AddAccessItem(menu, client, "kills",     "Kill all Survivors (BLU)",         "sm_killhumans", ADMFLAG_SLAY);
    AddAccessItem(menu, client, "restart",   "Restart round",                    "sm_restartround", ADMFLAG_CHANGEMAP);
    AddAccessItem(menu, client, "winz",      "End round: Zombies win",           "sm_forcewin", ADMFLAG_CHANGEMAP);
    AddAccessItem(menu, client, "wins",      "End round: Survivors win",         "sm_forcewin", ADMFLAG_CHANGEMAP);
    AddAccessItem(menu, client, "addtime",   "Round timer +1 minute",            "sm_addtime", ADMFLAG_CHANGEMAP);
    AddAccessItem(menu, client, "subtime",   "Round timer -1 minute",            "sm_addtime", ADMFLAG_CHANGEMAP);

    char info[BUF_TINY];
    for (int p = 0; p < PICK_TYPES; p++)
    {
        Format(info, sizeof(info), "pick%d", p);
        AddAccessItem(menu, client, info, g_sPickTitle[p], g_sPickCmd[p], ADMFLAG_SLAY);
    }

    menu.ExitBackButton = g_bFromAdminMenu[client];
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_Main(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Cancel)
    {
        ReturnToAdminMenu(client, item);
    }
    else if (action == MenuAction_Select)
    {
        char info[BUF_TINY];
        menu.GetItem(item, info, sizeof(info));

        if (strncmp(info, "pick", 4) == 0)
        {
            ShowPlayerPicker(client, StringToInt(info[4]));
        }
        else if (StrEqual(info, "addtime") || StrEqual(info, "subtime"))
        {
            ReplySource old = SetCmdReplySource(SM_REPLY_TO_CHAT);
            DoSetTimeLeft(client, StrEqual(info, "addtime") ? MENU_TIME_STEP : -MENU_TIME_STEP, true);
            SetCmdReplySource(old);
            ShowMainMenu(client);
        }
        else
        {
            ShowConfirmMenu(client, info);
        }
    }
    return 0;
}

void ReturnToAdminMenu(int client, int reason)
{
    if (reason == MenuCancel_ExitBack && g_bFromAdminMenu[client] && g_hAdminMenu != null)
    {
        g_hAdminMenu.Display(client, TopMenuPosition_LastCategory);
    }
}

// Round-wide actions ask once more: a mis-tap on a menu number should not end everyone's round
void ShowConfirmMenu(int client, const char[] info)
{
    Menu menu = new Menu(MenuHandler_Confirm);
    char title[BUF_LARGE];
    if (StrEqual(info, "killall"))       strcopy(title, sizeof(title), "Kill ALL players?");
    else if (StrEqual(info, "killz"))    strcopy(title, sizeof(title), "Kill all Zombies?");
    else if (StrEqual(info, "kills"))    strcopy(title, sizeof(title), "Kill all Survivors?");
    else if (StrEqual(info, "restart"))  strcopy(title, sizeof(title), "Restart the round?");
    else if (StrEqual(info, "winz"))     strcopy(title, sizeof(title), "End the round with a Zombie win?");
    else                                 strcopy(title, sizeof(title), "End the round with a Survivor win?");
    menu.SetTitle(title);
    menu.AddItem(info, "Yes");
    menu.AddItem("", "No");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_Confirm(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Cancel)
    {
        if (item == MenuCancel_ExitBack)
        {
            ShowMainMenu(client);
        }
    }
    else if (action == MenuAction_Select)
    {
        char info[BUF_TINY];
        menu.GetItem(item, info, sizeof(info));
        if (info[0] != '\0')
        {
            ReplySource old = SetCmdReplySource(SM_REPLY_TO_CHAT);
            if (StrEqual(info, "killall") && CheckCommandAccess(client, "sm_killall", ADMFLAG_SLAY))
            {
                DoKillGroup(client, KILL_ALL);
            }
            else if (StrEqual(info, "killz") && CheckCommandAccess(client, "sm_killzombies", ADMFLAG_SLAY))
            {
                DoKillGroup(client, KILL_ZOMBIES);
            }
            else if (StrEqual(info, "kills") && CheckCommandAccess(client, "sm_killhumans", ADMFLAG_SLAY))
            {
                DoKillGroup(client, KILL_SURVIVORS);
            }
            else if (StrEqual(info, "restart") && CheckCommandAccess(client, "sm_restartround", ADMFLAG_CHANGEMAP))
            {
                DoRestartRound(client, RESTART_DEFAULT_SECS);
            }
            else if ((StrEqual(info, "winz") || StrEqual(info, "wins")) && CheckCommandAccess(client, "sm_forcewin", ADMFLAG_CHANGEMAP))
            {
                DoForceWin(client, StrEqual(info, "winz") ? TFTeam_Red : TFTeam_Blue);
            }
            SetCmdReplySource(old);
        }
        ShowMainMenu(client);
    }
    return 0;
}

bool PickerShows(int pick, int admin, int target)
{
    if (!IsClientInGame(target))
    {
        return false;
    }

    TFTeam team = TF2_GetClientTeam(target);
    bool onTeam = (team == TFTeam_Red || team == TFTeam_Blue);
    bool alive = onTeam && IsPlayerAlive(target);
    bool core = CoreLoaded() && RLZE_IsEnabled();

    switch (pick)
    {
        case PICK_RESPAWN:
        {
            return !alive && (onTeam || team == TFTeam_Spectator) && CanUserTarget(admin, target);
        }
        case PICK_INFECT:
        {
            return core && team == TFTeam_Blue && !RLZE_IsPlayerZombie(target) && CanUserTarget(admin, target);
        }
        case PICK_HUMAN:
        {
            return core && (team == TFTeam_Red || (team == TFTeam_Spectator && RLZE_IsPlayerZombie(target)))
                && CanUserTarget(admin, target);
        }
        case PICK_BRING, PICK_SLAY:
        {
            return alive && target != admin && CanUserTarget(admin, target);
        }
        case PICK_GOTO:
        {
            return alive && target != admin;
        }
    }
    return false;
}

void ShowPlayerPicker(int client, int pick)
{
    if (pick < 0 || pick >= PICK_TYPES)
    {
        return;
    }

    Menu menu = new Menu(MenuHandler_Picker);
    menu.SetTitle(g_sPickTitle[pick]);

    char info[BUF_SMALL];
    char display[BUF_MED];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!PickerShows(pick, client, i))
        {
            continue;
        }
        Format(info, sizeof(info), "%d %d", pick, GetClientUserId(i));
        TFTeam team = TF2_GetClientTeam(i);
        Format(display, sizeof(display), "%N  (%s)", i, (team == TFTeam_Red) ? "Zombie" : (team == TFTeam_Blue) ? "Survivor" : "spec");
        menu.AddItem(info, display);
    }

    if (menu.ItemCount == 0)
    {
        Format(info, sizeof(info), "%d 0", pick);
        menu.AddItem(info, "(nobody fits right now)", ITEMDRAW_DISABLED);
    }

    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

public int MenuHandler_Picker(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Cancel)
    {
        if (item == MenuCancel_ExitBack)
        {
            ShowMainMenu(client);
        }
    }
    else if (action == MenuAction_Select)
    {
        char info[BUF_SMALL];
        menu.GetItem(item, info, sizeof(info));
        char parts[2][BUF_TINY];
        ExplodeString(info, " ", parts, sizeof(parts), sizeof(parts[]));
        int pick = StringToInt(parts[0]);
        int target = GetClientOfUserId(StringToInt(parts[1]));

        if (pick < 0 || pick >= PICK_TYPES || !CheckCommandAccess(client, g_sPickCmd[pick], ADMFLAG_SLAY))
        {
            return 0;
        }

        ReplySource old = SetCmdReplySource(SM_REPLY_TO_CHAT);
        if (target <= 0 || !PickerShows(pick, client, target))
        {
            ReplyToCommand(client, "%sThat player is gone or no longer fits.", g_sTag);
        }
        else if (pick == PICK_GOTO)
        {
            DoGoto(client, target);
        }
        else
        {
            // Route through the same target code as the chat commands (immunity, logging, activity)
            char pattern[BUF_TINY];
            Format(pattern, sizeof(pattern), "#%d", GetClientUserId(target));
            switch (pick)
            {
                case PICK_RESPAWN: DoRespawn(client, pattern);
                case PICK_INFECT:  DoInfect(client, pattern, false);
                case PICK_HUMAN:   DoHuman(client, pattern);
                case PICK_BRING:   DoBring(client, pattern);
                case PICK_SLAY:    DoZSlay(client, pattern);
            }
        }
        SetCmdReplySource(old);
        ShowPlayerPicker(client, pick);
    }
    return 0;
}

// ---- SourceMod !admin menu integration ----

public void OnAdminMenuCreated(Handle aTopMenu)
{
    TopMenu topMenu = TopMenu.FromHandle(aTopMenu);
    if (topMenu == g_hAdminMenu && g_oCategory != INVALID_TOPMENUOBJECT)
    {
        return;
    }
    g_oCategory = topMenu.AddCategory("rlze_admin", AdminMenu_Category, "sm_rlzeadmin", ADMFLAG_GENERIC);
}

public void OnAdminMenuReady(Handle aTopMenu)
{
    TopMenu topMenu = TopMenu.FromHandle(aTopMenu);
    if (g_oCategory == INVALID_TOPMENUOBJECT)
    {
        OnAdminMenuCreated(topMenu);
    }
    if (topMenu == g_hAdminMenu)
    {
        return;
    }
    g_hAdminMenu = topMenu;
    g_hAdminMenu.AddItem("rlze_admin_open", AdminMenu_Open, g_oCategory, "sm_rlzeadmin", ADMFLAG_GENERIC);
}

public void AdminMenu_Category(TopMenu topMenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
    if (action == TopMenuAction_DisplayTitle || action == TopMenuAction_DisplayOption)
    {
        strcopy(buffer, maxlength, "Redline ZE");
    }
}

public void AdminMenu_Open(TopMenu topMenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
    if (action == TopMenuAction_DisplayOption)
    {
        strcopy(buffer, maxlength, "Round, team and player tools");
    }
    else if (action == TopMenuAction_SelectOption)
    {
        g_bFromAdminMenu[param] = true;
        ShowMainMenu(param);
    }
}
