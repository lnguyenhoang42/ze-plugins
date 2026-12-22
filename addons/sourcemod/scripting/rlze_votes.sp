#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
// Votes uses no rlze_core natives (only the shared defines), so it must not require rlze_core
#undef REQUIRE_PLUGIN
#include <redline_ze>
#include <basecomm>
#include <mapchooser>
#define REQUIRE_PLUGIN

public Plugin myinfo =
{
    name        = "[Redline ZE] Player Votes",
    author      = RLZE_AUTHOR,
    description = "Player-started votes (!voteslay, !votemute, !votegag, !votekick), !nomlist and the nomination limit.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

// ========================================================================
// How it works
//
// Any player can start a yes/no vote against another player. It passes when the Yes share of the votes
// cast reaches sm_rlze_vote_ratio AND the Yes count reaches sm_rlze_vote_min_yes of the human players
// on the server (so 2 friends cannot kick someone on a 20-player server).
//
// sm_votekick (basevotes) and sm_voteslay (funvotes) already exist as ADMIN commands. A command listener
// runs first: admins with access keep the stock admin vote, everyone else gets the player vote here.
//
// Mute / gag go through basecomm when it is loaded (so admins' !unmute / !ungag work) and last for the
// rest of the map, also across a reconnect. A vote kick blocks rejoining for sm_rlze_votekick_ban_minutes.
// ========================================================================

#define VOTE_SLAY   0
#define VOTE_MUTE   1
#define VOTE_GAG    2
#define VOTE_KICK   3
#define VOTE_TYPES  4

static const char g_sCmdName[VOTE_TYPES][]  = { "sm_voteslay", "sm_votemute", "sm_votegag", "sm_votekick" };
static const char g_sVerb[VOTE_TYPES][]     = { "slay", "mute", "gag", "kick" };
static const char g_sVerbPast[VOTE_TYPES][] = { "slain", "muted (voice) for the rest of the map", "gagged (chat) for the rest of the map", "kicked" };

ConVar g_cvEnabled;
ConVar g_cvRatio;
ConVar g_cvMinYes;
ConVar g_cvMinPlayers;
ConVar g_cvCooldown;
ConVar g_cvDuration;
ConVar g_cvKickBanMinutes;
ConVar g_cvMaxNominations;
ConVar g_cvMapVoteStart;
ConVar g_cvTargetCooldown;
ConVar g_cvGlobalCooldown;
StringMap g_hCvarOriginals;

bool  g_bStockCommand[VOTE_TYPES];
bool  g_bCommandAdded[VOTE_TYPES];
float g_flNextVote[MAXPLAYERS + 1];
int   g_iPendingType[MAXPLAYERS + 1];

// Running vote
int  g_iVoteType = -1;
int  g_iVoteTargetUserId;
int  g_iVoteCallerUserId;
char g_sVoteTargetName[MAX_NAME_LENGTH];
char g_sVoteTargetAuth[BUF_MED];
int  g_iLiveYes;
int  g_iLiveNo;
int  g_iLiveAbstain;
float g_flVoteEndsAt;
Handle g_hVoteHudTimer;
Handle g_hVoteHud;
float g_flNextAnyVote;      // game time the next player vote may start (sm_rlze_vote_global_cooldown)
int  g_iVoteHumans;         // human players when the vote started: the min-Yes count is taken from this
bool g_bMapVoteStartHooked;  // our change hook sits on mapchooser's sm_mapvote_start
bool g_bMapVoteStartBusy;    // set while we write sm_mapvote_start ourselves, so the lock lets it through

// SteamID -> punishment, kept for the map (mute/gag) or until a time (kick)
StringMap g_hMapMuted;
StringMap g_hMapGagged;
StringMap g_hKickedUntil;
StringMap g_hNextVoteAt;    // SteamID -> unix time the player may start a vote again (survives retry)
StringMap g_hTargetFreeAt;  // "SteamID:type" -> unix time a new vote of that type may name this player again

bool g_bBaseComm;

public void OnPluginStart()
{
    g_cvEnabled        = CreateConVar("sm_rlze_votes", "1", "Allow players to start !voteslay / !votemute / !votegag / !votekick.", _, true, 0.0, true, 1.0);
    g_cvRatio          = CreateConVar("sm_rlze_vote_ratio", "0.60", "Share of the votes cast that must be Yes for a player vote to pass.", _, true, 0.5, true, 1.0);
    g_cvMinYes         = CreateConVar("sm_rlze_vote_min_yes", "0.35", "Yes votes needed as a share of all human players on the server (stops tiny groups deciding).", _, true, 0.0, true, 1.0);
    g_cvMinPlayers     = CreateConVar("sm_rlze_vote_min_players", "4", "Minimum human players on the server before player votes can be started.", _, true, 2.0, true, 64.0);
    g_cvCooldown       = CreateConVar("sm_rlze_vote_cooldown", "1800", "Seconds a player must wait between starting player votes.", _, true, 0.0, true, 3600.0);
    g_cvDuration       = CreateConVar("sm_rlze_vote_duration", "20", "How long a player vote stays open, in seconds.", _, true, 5.0, true, 60.0);
    g_cvKickBanMinutes = CreateConVar("sm_rlze_votekick_ban_minutes", "10", "Minutes a vote-kicked player cannot rejoin (0 = they can rejoin at once).", _, true, 0.0, true, 1440.0);

    g_cvTargetCooldown = CreateConVar("sm_rlze_vote_target_cooldown", "1800", "Seconds after a vote against a player (passed or not) before anyone can start another vote against that same player.", _, true, 0.0, true, 3600.0);
    g_cvGlobalCooldown = CreateConVar("sm_rlze_vote_global_cooldown", "60", "Seconds after a player vote ends before anyone can start the next one.", _, true, 0.0, true, 3600.0);
    g_cvMapVoteStart   = CreateConVar("sm_rlze_mapvote_start_minutes", "5", "Minutes before the map's time limit runs out that the end-of-map vote starts. Sets mapchooser's sm_mapvote_start. 0 = leave mapchooser alone.", _, true, 0.0, true, 30.0);
    g_cvMaxNominations = CreateConVar("sm_rlze_max_nominations", "4", "Most maps that can be nominated at once (one per player, so also the most players who can nominate). Sets mapchooser's sm_mapvote_include, so the map vote shows this many maps. 0 = leave mapchooser alone.", _, true, 0.0, true, 6.0);

    AutoExecConfig(true, "redline_ze_votes");

    g_hCvarOriginals = new StringMap();
    g_cvMaxNominations.AddChangeHook(OnMaxNominationsChanged);
    g_cvMapVoteStart.AddChangeHook(OnMaxNominationsChanged);
    g_hVoteHud = CreateHudSynchronizer();
    RegConsoleCmd("sm_nomlist", Command_NomList, "Show the maps nominated for the next map vote.");
    RegConsoleCmd("sm_noms", Command_NomList, "Show the maps nominated for the next map vote.");

    g_hMapMuted    = new StringMap();
    g_hMapGagged   = new StringMap();
    g_hKickedUntil = new StringMap();
    g_hNextVoteAt  = new StringMap();
    g_hTargetFreeAt = new StringMap();

    for (int t = 0; t < VOTE_TYPES; t++)
    {
        AddCommandListener(Listener_VoteCommand, g_sCmdName[t]);
    }

    LoadTranslations("common.phrases");
}

public void OnAllPluginsLoaded()
{
    g_bBaseComm = LibraryExists("basecomm");

    // Commands nobody else registered still need to exist for !chat triggers to reach the listener
    for (int t = 0; t < VOTE_TYPES; t++)
    {
        if (g_bCommandAdded[t])
        {
            continue;
        }
        g_bStockCommand[t] = CommandExists(g_sCmdName[t]);
        if (!g_bStockCommand[t])
        {
            RegConsoleCmd(g_sCmdName[t], Cmd_Placeholder, "Start a player vote (Redline ZE).");
            g_bCommandAdded[t] = true;
        }
    }
}

// An admin !unmute / !ungag also lifts the vote's map-long punishment, so it doesn't come back on reconnect
public void BaseComm_OnClientMute(int client, bool muteState)
{
    ForgetVotePunishment(client, muteState, g_hMapMuted);
}

public void BaseComm_OnClientGag(int client, bool gagState)
{
    ForgetVotePunishment(client, gagState, g_hMapGagged);
}

void ForgetVotePunishment(int client, bool punished, StringMap store)
{
    char auth[BUF_MED];
    if (!punished && client > 0 && IsClientInGame(client)
        && GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)))
    {
        store.Remove(auth);
    }
}

public void OnLibraryAdded(const char[] name)
{
    if (StrEqual(name, "basecomm"))
    {
        g_bBaseComm = true;
    }
}

public void OnLibraryRemoved(const char[] name)
{
    if (StrEqual(name, "basecomm"))
    {
        g_bBaseComm = false;
    }
    else if (StrEqual(name, "mapchooser"))
    {
        g_bMapVoteStartHooked = false; // its sm_mapvote_start goes with it; hook the new one on reload
    }
}

// ========================================================================
// Nominations: !nomlist and the nomination cap (stock mapchooser / nominations plugins)
// ========================================================================

// mapchooser refuses a new nomination once sm_mapvote_include maps are nominated, and each player holds
// at most one (a second one replaces their first), so N maps from N players.
void ApplyNominationLimit()
{
    ApplyMapVoteStart();

    int max = g_cvMaxNominations.IntValue;
    if (max <= 0)
    {
        RLZE_RestoreConVar(g_hCvarOriginals, "sm_mapvote_include");
        return;
    }
    if (max < 2)
    {
        max = 2; // mapchooser's own minimum
    }

    char value[BUF_TINY];
    IntToString(max, value, sizeof(value));
    RLZE_OverrideConVar(g_hCvarOriginals, "sm_mapvote_include", value);
}

// mapchooser starts the end-of-map vote this many minutes before mp_timelimit runs out
// mapchooser runs cfg/sourcemod/mapchooser.cfg on every map (putting its own value back) and reads
// sm_mapvote_start once, in its own OnConfigsExecuted. So the value is locked: a change hook puts ours
// back the moment anything else sets it, before mapchooser arms its vote timer.
void ApplyMapVoteStart()
{
    ConVar cv = FindConVar("sm_mapvote_start");
    int minutes = g_cvMapVoteStart.IntValue;
    if (minutes <= 0)
    {
        if (cv != null && g_bMapVoteStartHooked)
        {
            cv.RemoveChangeHook(OnMapVoteStartChanged);
            g_bMapVoteStartHooked = false;
        }
        RLZE_RestoreConVar(g_hCvarOriginals, "sm_mapvote_start");
        return;
    }

    char value[BUF_TINY];
    IntToString(minutes, value, sizeof(value));
    g_bMapVoteStartBusy = true;
    RLZE_OverrideConVar(g_hCvarOriginals, "sm_mapvote_start", value);
    g_bMapVoteStartBusy = false;
    if (cv != null && !g_bMapVoteStartHooked)
    {
        cv.AddChangeHook(OnMapVoteStartChanged);
        g_bMapVoteStartHooked = true;
    }
}

public void OnMapVoteStartChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    int minutes = g_cvMapVoteStart.IntValue;
    if (g_bMapVoteStartBusy || minutes <= 0 || RoundToFloor(StringToFloat(newValue)) == minutes)
    {
        return;
    }
    g_bMapVoteStartBusy = true;
    convar.IntValue = minutes;
    g_bMapVoteStartBusy = false;
}

public void OnConfigsExecuted()
{
    ApplyNominationLimit();
}

public void OnMaxNominationsChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    ApplyNominationLimit();
}

public void OnPluginEnd()
{
    g_bMapVoteStartBusy = true; // let the restore through the sm_mapvote_start lock
    RLZE_RestoreConVars(g_hCvarOriginals);
    LiftVotePunishments();
}

public Action Command_NomList(int client, int args)
{
    if (!LibraryExists("mapchooser"))
    {
        ReplyToCommand(client, "%s Map nominations are not running on this server.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    ArrayList maps = new ArrayList(ByteCountToCells(PLATFORM_MAX_PATH));
    ArrayList owners = new ArrayList();
    GetNominatedMapList(maps, owners);

    ConVar cvInclude = FindConVar("sm_mapvote_include");
    int limit = (cvInclude != null) ? cvInclude.IntValue : 0;

    if (maps.Length == 0)
    {
        ReplyToCommand(client, "%s No maps nominated yet (0/%d). Type \x07FFD700!nominate\x07EBEBEB to pick one.", RLZE_CHAT_TAG, limit);
    }
    else
    {
        ReplyToCommand(client, "%s Nominated maps (%d/%d):", RLZE_CHAT_TAG, maps.Length, limit);
        for (int i = 0; i < maps.Length; i++)
        {
            char map[PLATFORM_MAX_PATH];
            maps.GetString(i, map, sizeof(map));
            int owner = owners.Get(i);
            if (owner > 0 && owner <= MaxClients && IsClientInGame(owner))
            {
                ReplyToCommand(client, "  \x07FFD700%d. %s \x07EBEBEB(by %N)", i + 1, map, owner);
            }
            else
            {
                ReplyToCommand(client, "  \x07FFD700%d. %s", i + 1, map);
            }
        }
    }

    delete maps;
    delete owners;
    return Plugin_Handled;
}

public void OnMapStart()
{
    g_hMapMuted.Clear();
    g_hMapGagged.Clear();
    g_iVoteType = -1;
    g_flNextAnyVote = 0.0;
    g_hVoteHudTimer = null; // TIMER_FLAG_NO_MAPCHANGE timers are already gone
}

// Vote mutes / gags last one map: take them off before the records that identify them are cleared
public void OnMapEnd()
{
    LiftVotePunishments();
}

// Only lifts what a vote put on (players in g_hMapMuted / g_hMapGagged), then forgets them
void LiftVotePunishments()
{
    char auth[BUF_MED];
    bool dummy;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || !GetClientAuthId(i, AuthId_Steam2, auth, sizeof(auth)))
        {
            continue;
        }
        if (g_hMapMuted.GetValue(auth, dummy))
        {
            if (g_bBaseComm)
            {
                BaseComm_SetClientMute(i, false);
            }
            else
            {
                SetClientListeningFlags(i, VOICE_NORMAL);
            }
        }
        if (g_hMapGagged.GetValue(auth, dummy) && g_bBaseComm)
        {
            BaseComm_SetClientGag(i, false); // without basecomm the gag is only our own chat filter
        }
    }
    g_hMapMuted.Clear();
    g_hMapGagged.Clear();
}

public void OnClientPutInServer(int client)
{
    g_flNextVote[client] = 0.0;
    g_iPendingType[client] = -1;
}

// Re-apply map-long mutes / gags and refuse players still serving a vote kick
public void OnClientPostAdminCheck(int client)
{
    if (IsFakeClient(client))
    {
        return;
    }

    char auth[BUF_MED];
    if (!GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)))
    {
        return;
    }

    // A retry must not reset the vote cooldown
    int nextVote;
    if (g_hNextVoteAt.GetValue(auth, nextVote))
    {
        int wait = nextVote - GetTime();
        if (wait > 0)
        {
            g_flNextVote[client] = GetGameTime() + float(wait);
        }
        else
        {
            g_hNextVoteAt.Remove(auth);
        }
    }

    int until;
    if (g_hKickedUntil.GetValue(auth, until))
    {
        int left = until - GetTime();
        if (left > 0)
        {
            KickClient(client, "You were vote-kicked. You can rejoin in %d minute(s)", (left + 59) / 60);
            return;
        }
        g_hKickedUntil.Remove(auth);
    }

    bool dummy;
    if (g_hMapMuted.GetValue(auth, dummy))
    {
        ApplyMute(client);
    }
    if (g_hMapGagged.GetValue(auth, dummy))
    {
        ApplyGag(client);
    }
}

public Action Cmd_Placeholder(int client, int args)
{
    // The listener does the work; this only exists so the command (and its !trigger) is known
    return Plugin_Handled;
}

// ========================================================================
// Starting a vote
// ========================================================================

int TypeFromCommand(const char[] command)
{
    for (int t = 0; t < VOTE_TYPES; t++)
    {
        if (StrEqual(command, g_sCmdName[t], false))
        {
            return t;
        }
    }
    return -1;
}

public Action Listener_VoteCommand(int client, const char[] command, int argc)
{
    int type = TypeFromCommand(command);
    if (type == -1 || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    // Admins keep the stock admin vote (basevotes / funvotes) where one exists
    if (g_bStockCommand[type] && CheckCommandAccess(client, g_sCmdName[type], ADMFLAG_VOTE))
    {
        return Plugin_Continue;
    }

    if (!g_cvEnabled.BoolValue)
    {
        ReplyToCommand(client, "%s Player votes are disabled.", RLZE_CHAT_TAG);
        return Plugin_Handled;
    }

    if (CallerCooldownLeft(client) > 0)
    {
        PrintToChat(client, "%s \x07EBEBEBYou can start another vote in %ds.", RLZE_CHAT_TAG, CallerCooldownLeft(client));
        return Plugin_Handled;
    }
    float anyLeft = g_flNextAnyVote - GetGameTime();
    if (anyLeft > 0.0)
    {
        PrintToChat(client, "%s \x07EBEBEBA new vote can start in %ds.", RLZE_CHAT_TAG, RoundToCeil(anyLeft));
        return Plugin_Handled;
    }

    if (argc < 1)
    {
        ShowTargetMenu(client, type);
        return Plugin_Handled;
    }

    char arg[MAX_NAME_LENGTH];
    GetCmdArgString(arg, sizeof(arg));
    StripQuotes(arg);
    TrimString(arg);

    int target = FindTarget(client, arg, type == VOTE_SLAY ? false : true, true);
    if (target > 0)
    {
        TryStartVote(client, target, type);
    }
    return Plugin_Handled;
}

int CountHumans()
{
    int n = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            n++;
        }
    }
    return n;
}

bool CanVoteAgainst(int client, int target, int type, bool quiet)
{
    if (target == client)
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEBYou cannot start a vote against yourself.", RLZE_CHAT_TAG);
        }
        return false;
    }
    if (!CanUserTarget(client, target))
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEB%N is immune to player votes.", RLZE_CHAT_TAG, target);
        }
        return false;
    }
    if (type == VOTE_SLAY && !IsPlayerAlive(target))
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEB%N is already dead.", RLZE_CHAT_TAG, target);
        }
        return false;
    }
    if (type == VOTE_MUTE && IsMuted(target))
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEB%N is already muted.", RLZE_CHAT_TAG, target);
        }
        return false;
    }
    if (type == VOTE_GAG && IsGagged(target))
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEB%N is already gagged.", RLZE_CHAT_TAG, target);
        }
        return false;
    }
    if (type != VOTE_SLAY && IsFakeClient(target))
    {
        return false;
    }
    int waitTarget = TargetCooldownLeft(target, type);
    if (waitTarget > 0)
    {
        if (!quiet)
        {
            PrintToChat(client, "%s \x07EBEBEBA vote to %s %N can start again in %ds.", RLZE_CHAT_TAG, g_sVerb[type], target, waitTarget);
        }
        return false;
    }
    return true;
}

void ShowTargetMenu(int client, int type)
{
    Menu menu = new Menu(MenuHandler_PickTarget);
    menu.SetTitle("Vote to %s which player?", g_sVerb[type]);

    int added = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !CanVoteAgainst(client, i, type, true))
        {
            continue;
        }
        char info[BUF_TINY];
        char name[MAX_NAME_LENGTH];
        IntToString(GetClientUserId(i), info, sizeof(info));
        GetClientName(i, name, sizeof(name));
        menu.AddItem(info, name);
        added++;
    }

    if (added == 0)
    {
        PrintToChat(client, "%s \x07EBEBEBNo players you can start that vote against.", RLZE_CHAT_TAG);
        delete menu;
        return;
    }

    g_iPendingType[client] = type;
    menu.Display(client, 30);
}

public int MenuHandler_PickTarget(Menu menu, MenuAction action, int client, int item)
{
    if (action == MenuAction_End)
    {
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        char info[BUF_TINY];
        menu.GetItem(item, info, sizeof(info));
        int target = GetClientOfUserId(StringToInt(info));
        int type = g_iPendingType[client];
        if (target <= 0 || type < 0)
        {
            PrintToChat(client, "%s \x07EBEBEBThat player is no longer on the server.", RLZE_CHAT_TAG);
            return 0;
        }
        TryStartVote(client, target, type);
    }
    return 0;
}

void TryStartVote(int client, int target, int type)
{
    if (!CanVoteAgainst(client, target, type, false))
    {
        return;
    }

    int humans = CountHumans();
    if (humans < g_cvMinPlayers.IntValue)
    {
        PrintToChat(client, "%s \x07EBEBEBPlayer votes need at least %d players on the server.", RLZE_CHAT_TAG, g_cvMinPlayers.IntValue);
        return;
    }

    if (IsVoteInProgress())
    {
        PrintToChat(client, "%s \x07EBEBEBAnother vote is already running.", RLZE_CHAT_TAG);
        return;
    }

    int delay = CheckVoteDelay();
    float now = GetGameTime();
    if (now < g_flNextAnyVote)
    {
        int ours = RoundToCeil(g_flNextAnyVote - now);
        if (ours > delay)
        {
            delay = ours;
        }
    }
    if (delay > 0)
    {
        PrintToChat(client, "%s \x07EBEBEBA new vote can start in %ds.", RLZE_CHAT_TAG, delay);
        return;
    }

    if (now < g_flNextVote[client])
    {
        PrintToChat(client, "%s \x07EBEBEBYou can start another vote in %ds.", RLZE_CHAT_TAG, RoundToCeil(g_flNextVote[client] - now));
        return;
    }

    g_flNextVote[client] = now + g_cvCooldown.FloatValue;
    char callerAuth[BUF_MED];
    if (GetClientAuthId(client, AuthId_Steam2, callerAuth, sizeof(callerAuth)))
    {
        g_hNextVoteAt.SetValue(callerAuth, GetTime() + RoundToCeil(g_cvCooldown.FloatValue));
    }
    g_iVoteType          = type;
    g_iVoteTargetUserId  = GetClientUserId(target);
    g_iVoteCallerUserId  = GetClientUserId(client);
    GetClientName(target, g_sVoteTargetName, sizeof(g_sVoteTargetName));
    if (!GetClientAuthId(target, AuthId_Steam2, g_sVoteTargetAuth, sizeof(g_sVoteTargetAuth)))
    {
        g_sVoteTargetAuth[0] = '\0';
    }
    else if (g_cvTargetCooldown.IntValue > 0)
    {
        // Per vote type: a failed slay vote must not shield the player from a kick / mute vote
        char key[BUF_MED];
        FormatEx(key, sizeof(key), "%s:%d", g_sVoteTargetAuth, type);
        g_hTargetFreeAt.SetValue(key, GetTime() + g_cvTargetCooldown.IntValue);
    }
    g_iVoteHumans = humans;

    // "No vote" (abstain) is option 1, so mashing the first key while the vote pops up counts for neither side
    Menu vote = new Menu(MenuHandler_Vote, MENU_ACTIONS_ALL);
    vote.SetTitle("Vote to %s %s?\n(started by %N)", g_sVerb[type], g_sVoteTargetName, client);
    vote.AddItem("abstain", "No vote (abstain)");
    vote.AddItem("yes", "Yes");
    vote.AddItem("no", "No");
    vote.ExitButton = false;
    vote.VoteResultCallback = VoteResult;
    vote.DisplayVoteToAll(g_cvDuration.IntValue);
    StartVoteHud();

    PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBstarted a vote to \x07FFD700%s \x0766CCFF%s\x07EBEBEB.", RLZE_CHAT_TAG, client, g_sVerb[type], g_sVoteTargetName);
    LogAction(client, target, "\"%L\" started a vote to %s \"%L\"", client, g_sVerb[type], target);
}

// ========================================================================
// Vote result
// ========================================================================

public int MenuHandler_Vote(Menu menu, MenuAction action, int param1, int param2)
{
    if (action == MenuAction_End)
    {
        StopVoteHud();
        delete menu;
    }
    else if (action == MenuAction_Select)
    {
        // A vote menu's Select is one player's vote (one each, they can't change it)
        char info[BUF_TINY];
        menu.GetItem(param2, info, sizeof(info));
        if (StrEqual(info, "yes"))
        {
            g_iLiveYes++;
        }
        else if (StrEqual(info, "no"))
        {
            g_iLiveNo++;
        }
        else
        {
            g_iLiveAbstain++;
        }
        RefreshVoteHud();
    }
    else if (action == MenuAction_VoteCancel)
    {
        if (param1 == VoteCancel_NoVotes)
        {
            PrintToChatAll("%s \x07EBEBEBNobody voted. The vote failed.", RLZE_CHAT_TAG);
        }
        else
        {
            PrintToChatAll("%s \x07EBEBEBThe vote was cancelled.", RLZE_CHAT_TAG);
        }
        g_iVoteType = -1;
    }
    return 0;
}

public void VoteResult(Menu menu, int num_votes, int num_clients, const int[][] client_info, int num_items, const int[][] item_info)
{
    // Abstain votes are left out: the share is Yes out of the Yes + No votes
    int yes = 0;
    int no = 0;
    for (int i = 0; i < num_items; i++)
    {
        char info[BUF_TINY];
        menu.GetItem(item_info[i][VOTEINFO_ITEM_INDEX], info, sizeof(info));
        if (StrEqual(info, "yes"))
        {
            yes = item_info[i][VOTEINFO_ITEM_VOTES];
        }
        else if (StrEqual(info, "no"))
        {
            no = item_info[i][VOTEINFO_ITEM_VOTES];
        }
    }
    int counted = yes + no;

    int type = g_iVoteType;
    g_iVoteType = -1;
    if (type < 0)
    {
        return;
    }

    // From the count when the vote started, so players leaving mid-vote can't lower the bar
    int humans = g_iVoteHumans;
    int needYes = RoundToCeil(float(humans) * g_cvMinYes.FloatValue);
    if (needYes < 2)
    {
        needYes = 2;
    }
    float share = (counted > 0) ? float(yes) / float(counted) : 0.0;
    bool passed = share >= g_cvRatio.FloatValue && yes >= needYes;

    if (!passed)
    {
        PrintToChatAll("%s \x07EBEBEBVote to %s \x0766CCFF%s \x07FF5050failed \x07EBEBEB(%d/%d Yes, needed %d%% and at least %d Yes).",
            RLZE_CHAT_TAG, g_sVerb[type], g_sVoteTargetName, yes, counted, RoundToNearest(g_cvRatio.FloatValue * 100.0), needYes);
        return;
    }

    PrintToChatAll("%s \x07EBEBEBVote passed \x07EBEBEB(%d/%d Yes): \x0766CCFF%s \x07EBEBEBwas %s.", RLZE_CHAT_TAG, yes, counted, g_sVoteTargetName, g_sVerbPast[type]);
    ApplyVoteResult(type);
}

void ApplyVoteResult(int type)
{
    int target = GetClientOfUserId(g_iVoteTargetUserId);
    int caller = GetClientOfUserId(g_iVoteCallerUserId);

    // Immunity is checked again: the target may have become an admin while the vote ran
    if (target > 0 && IsClientInGame(target) && IsImmuneNow(caller, target))
    {
        PrintToChatAll("%s \x0766CCFF%s \x07EBEBEBis immune to player votes now. Nothing was done.", RLZE_CHAT_TAG, g_sVoteTargetName);
        return;
    }

    // A muted / gagged / kicked player who left still gets it on return
    if (g_sVoteTargetAuth[0] != '\0')
    {
        switch (type)
        {
            case VOTE_MUTE: g_hMapMuted.SetValue(g_sVoteTargetAuth, true);
            case VOTE_GAG:  g_hMapGagged.SetValue(g_sVoteTargetAuth, true);
            case VOTE_KICK:
            {
                if (g_cvKickBanMinutes.IntValue > 0)
                {
                    g_hKickedUntil.SetValue(g_sVoteTargetAuth, GetTime() + g_cvKickBanMinutes.IntValue * 60);
                }
            }
        }
    }

    if (target <= 0 || !IsClientInGame(target))
    {
        return;
    }

    LogAction(caller > 0 ? caller : 0, target, "Player vote passed: %s \"%L\"", g_sVerb[type], target);

    switch (type)
    {
        case VOTE_SLAY:
        {
            if (IsPlayerAlive(target))
            {
                // Same as an admin slay: costs no Zombie life and never counts as a map kill
                if (LibraryExists("redline_ze"))
                {
                    RLZE_AdminSlay(target);
                }
                else
                {
                    ForcePlayerSuicide(target);
                }
            }
        }
        case VOTE_MUTE: ApplyMute(target);
        case VOTE_GAG:  ApplyGag(target);
        case VOTE_KICK:
        {
            if (g_cvKickBanMinutes.IntValue > 0)
            {
                KickClient(target, "Vote-kicked by players (you can rejoin in %d minutes)", g_cvKickBanMinutes.IntValue);
            }
            else
            {
                KickClient(target, "Vote-kicked by players");
            }
        }
    }
}

// ========================================================================
// Mute / gag (basecomm when loaded, so admins can lift them with !unmute / !ungag)
// ========================================================================

bool IsMuted(int client)
{
    if (g_bBaseComm)
    {
        return BaseComm_IsClientMuted(client);
    }
    return (GetClientListeningFlags(client) & VOICE_MUTED) != 0;
}

bool IsGagged(int client)
{
    if (g_bBaseComm)
    {
        return BaseComm_IsClientGagged(client);
    }
    char auth[BUF_MED];
    bool dummy;
    return GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)) && g_hMapGagged.GetValue(auth, dummy);
}

void ApplyMute(int client)
{
    if (g_bBaseComm)
    {
        BaseComm_SetClientMute(client, true);
    }
    else
    {
        SetClientListeningFlags(client, VOICE_MUTED);
    }
    PrintToChat(client, "%s \x07FF5050You were voice-muted by a player vote for the rest of this map.", RLZE_CHAT_TAG);
}

void ApplyGag(int client)
{
    if (g_bBaseComm)
    {
        BaseComm_SetClientGag(client, true);
    }
    PrintToChat(client, "%s \x07FF5050You were chat-gagged by a player vote for the rest of this map.", RLZE_CHAT_TAG);
}

// Fallback chat block when basecomm is not loaded
public Action OnClientSayCommand(int client, const char[] command, const char[] sArgs)
{
    if (g_bBaseComm || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }
    char auth[BUF_MED];
    bool dummy;
    if (GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)) && g_hMapGagged.GetValue(auth, dummy))
    {
        return Plugin_Stop;
    }
    return Plugin_Continue;
}

// ========================================================================
// Live vote box: Yes / No so far and seconds left, for everyone while a player vote runs
// ========================================================================

int TargetCooldownLeft(int target, int type)
{
    char auth[BUF_MED];
    if (!GetClientAuthId(target, AuthId_Steam2, auth, sizeof(auth)))
    {
        return 0;
    }
    char key[BUF_MED];
    FormatEx(key, sizeof(key), "%s:%d", auth, type);
    int freeAt;
    if (!g_hTargetFreeAt.GetValue(key, freeAt))
    {
        return 0;
    }
    int left = freeAt - GetTime();
    return (left > 0) ? left : 0;
}

void StartVoteHud()
{
    StopVoteHud();
    g_iLiveYes = 0;
    g_iLiveNo = 0;
    g_iLiveAbstain = 0;
    g_flVoteEndsAt = GetGameTime() + g_cvDuration.FloatValue;
    g_hVoteHudTimer = CreateTimer(1.0, Timer_VoteHud, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    RefreshVoteHud();
}

void StopVoteHud()
{
    if (g_hVoteHudTimer != null)
    {
        KillTimer(g_hVoteHudTimer);
        g_hVoteHudTimer = null;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i))
            {
                ClearSyncHud(i, g_hVoteHud);
            }
        }
    }
    g_flNextAnyVote = GetGameTime() + g_cvGlobalCooldown.FloatValue;
}

public Action Timer_VoteHud(Handle timer)
{
    if (g_iVoteType < 0)
    {
        g_hVoteHudTimer = null;
        return Plugin_Stop;
    }
    RefreshVoteHud();
    return Plugin_Continue;
}

void RefreshVoteHud()
{
    if (g_iVoteType < 0)
    {
        return;
    }

    int left = RoundToCeil(g_flVoteEndsAt - GetGameTime());
    if (left < 0)
    {
        left = 0;
    }

    // Top left, clear of the vote menu (left middle) and the item HUD (left, lower)
    SetHudTextParams(0.015, 0.08, 1.5, 255, 220, 60, 255, 0, 0.0, 0.0, 0.0);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            ShowSyncHudText(i, g_hVoteHud, "VOTE: %s %s?\nYes: %d   No: %d   Abstain: %d\n%ds left", g_sVerb[g_iVoteType], g_sVoteTargetName, g_iLiveYes, g_iLiveNo, g_iLiveAbstain, left);
        }
    }
}

int CallerCooldownLeft(int client)
{
    float left = g_flNextVote[client] - GetGameTime();
    return (left > 0.0) ? RoundToCeil(left) : 0;
}

bool IsImmuneNow(int caller, int target)
{
    if (caller > 0 && IsClientInGame(caller))
    {
        return !CanUserTarget(caller, target);
    }
    // The caller left: any admin immunity protects the target
    AdminId admin = GetUserAdmin(target);
    return admin != INVALID_ADMIN_ID && admin.ImmunityLevel > 0;
}
