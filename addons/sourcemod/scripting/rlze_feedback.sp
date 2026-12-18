#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <tf2_stocks>
// Feedback uses no rlze_core natives (only the shared defines), so it must not require rlze_core
#undef REQUIRE_PLUGIN
#include <redline_ze>
#define REQUIRE_PLUGIN
// REST in Pawn (rip.ext) is optional: autoloaded when installed (AUTOLOAD_EXTENSIONS is on by default),
// but the plugin still runs without it (local log only)
#undef REQUIRE_EXTENSIONS
#include <ripext>
#define REQUIRE_EXTENSIONS

public Plugin myinfo =
{
    name        = "[Redline ZE] Player Feedback",
    author      = RLZE_AUTHOR,
    description = "!suggest and !bug: player feedback with map / round details, sent to Discord and a local log.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

// ========================================================================
// How it works
//
// A player types !suggest <idea> or !bug <what went wrong>. The text is cleaned (control characters
// removed, trimmed to sm_rlze_feedback_max_length bytes without splitting a UTF-8 character) and stored
// with the player's name, SteamID, map, round number, time into the round, team, class, loadout and
// (for bugs) position. Every submission is appended to logs/rlze_feedback.log on the server.
//
// When the REST in Pawn extension (rip.ext) is installed AND configs/redline_ze/feedback.cfg holds a
// Discord webhook URL, the submission is also posted to that Discord channel as an embed. The webhook
// URL is a secret: feedback.cfg is gitignored and exists only on the server, and the URL is never
// printed or logged. Mentions are disabled (allowed_mentions) and Discord markdown is escaped, so
// players cannot ping @everyone or fake links.
//
// Spam limits: a per-player cooldown and a per-player cap per map, both keyed by SteamID so a
// reconnect does not reset them. Admins (sm_rlze_feedback_nolimit override, default flag b) skip them.
// Discord posts, admins' included, go out at most one per DISCORD_SEND_INTERVAL seconds through a small
// queue, so a burst of reports stays under Discord's per-webhook rate limit.
// ========================================================================

#define KIND_SUGGEST 0
#define KIND_BUG     1
#define KIND_TEST    2

#define WEBHOOK_LEN  512
#define LOADOUT_LEN  512
#define TEXT_MAX     1000
#define TEXT_BUF     (TEXT_MAX + 1)
#define ESCAPED_BUF  (TEXT_MAX * 4 + 1)

#define DISCORD_SEND_INTERVAL 1.0   // seconds between webhook posts (Discord allows about 5 per 2 s)
#define DISCORD_QUEUE_MAX     20    // posts waiting beyond this are only kept in the local log

static const char g_sKindName[3][]  = { "suggestion", "bug report", "test message" };
static const char g_sKindTag[3][]   = { "SUGGEST", "BUG", "TEST" };
static const char g_sKindTitle[3][] = { "\xF0\x9F\x92\xA1 Suggestion", "\xF0\x9F\x90\x9E Bug report", "\xE2\x9C\x85 Test message" };
static const int  g_iKindColor[3]   = { 0x3BA55C, 0xED4245, 0x5865F2 };

static const char g_sLife[2][] = { "dead", "alive" };
static const char g_sClassName[10][] = { "Unknown", "Scout", "Sniper", "Soldier", "Demoman", "Medic", "Heavy", "Pyro", "Spy", "Engineer" };

ConVar g_cvEnabled;
ConVar g_cvCooldown;
ConVar g_cvMaxPerMap;
ConVar g_cvMinLength;
ConVar g_cvMaxLength;
ConVar g_cvAdvert;

// [KIND_SUGGEST] = main webhook, [KIND_BUG] = bug webhook (falls back to the main one)
char g_sWebhook[2][WEBHOOK_LEN];
bool g_bHttp;
char g_sLogPath[PLATFORM_MAX_PATH];

StringMap g_hNextAllowed;   // player key -> unix time of the next allowed submission (kept across maps)
StringMap g_hMapCount;      // player key -> submissions this map

int   g_iRound;
float g_flRoundStart;

ArrayList g_hSendQueue;      // DataPacks: webhook index, callback value, JSONObject payload
Handle    g_hSendTimer;
float     g_flNextSend;      // engine time the next post may go out

// rip.ext is optional (required = 0 above), but SourceMod still refuses to load a plugin whose natives
// are unbound unless they are marked optional, so without this the whole plugin (local log included)
// failed to load when the extension was missing. Every rip.ext native this file calls is listed here;
// g_bHttp keeps them from being called when the extension is absent.
public void __ext_rip_SetNTVOptional()
{
    MarkNativeAsOptional("HTTPRequest.HTTPRequest");
    MarkNativeAsOptional("HTTPRequest.Post");
    MarkNativeAsOptional("HTTPRequest.Timeout.set");
    MarkNativeAsOptional("HTTPResponse.Status.get");
    MarkNativeAsOptional("JSONArray.JSONArray");
    MarkNativeAsOptional("JSONArray.Push");
    MarkNativeAsOptional("JSONObject.JSONObject");
    MarkNativeAsOptional("JSONObject.Set");
    MarkNativeAsOptional("JSONObject.SetBool");
    MarkNativeAsOptional("JSONObject.SetInt");
    MarkNativeAsOptional("JSONObject.SetString");
}

public void OnPluginStart()
{
    g_cvEnabled   = CreateConVar("sm_rlze_feedback", "1", "Allow players to send !suggest / !bug feedback.", _, true, 0.0, true, 1.0);
    g_cvCooldown  = CreateConVar("sm_rlze_feedback_cooldown", "60", "Seconds a player must wait between feedback messages.", _, true, 0.0, true, 3600.0);
    g_cvMaxPerMap = CreateConVar("sm_rlze_feedback_max_per_map", "5", "Most feedback messages one player can send per map (0 = no limit).", _, true, 0.0, true, 100.0);
    g_cvMinLength = CreateConVar("sm_rlze_feedback_min_length", "10", "Shortest feedback message accepted, in characters.", _, true, 1.0, true, 100.0);
    g_cvMaxLength = CreateConVar("sm_rlze_feedback_max_length", "400", "Longest feedback message kept, in bytes (longer text is cut).", _, true, 50.0, true, 1000.0);
    g_cvAdvert    = CreateConVar("sm_rlze_feedback_advert", "3", "Show a chat tip about !bug / !suggest on the first round and every Nth round after (0 = never).", _, true, 0.0, true, 50.0);

    AutoExecConfig(true, "redline_ze_feedback");

    RegConsoleCmd("sm_suggest",  Cmd_Suggest, "Send a suggestion to the Redline team: !suggest <your idea>");
    RegConsoleCmd("sm_feedback", Cmd_Suggest, "Send feedback to the Redline team: !feedback <text>");
    RegConsoleCmd("sm_bug",      Cmd_Bug,     "Report a bug to the Redline team: !bug <what went wrong>");
    RegAdminCmd("sm_rlze_feedback_test", Cmd_Test, ADMFLAG_ROOT, "Reload configs/redline_ze/feedback.cfg and send a test message to Discord.");

    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);

    g_hNextAllowed = new StringMap();
    g_hMapCount    = new StringMap();
    g_hSendQueue   = new ArrayList();

    BuildPath(Path_SM, g_sLogPath, sizeof(g_sLogPath), "logs/rlze_feedback.log");
    g_flRoundStart = GetGameTime(); // late load: OnMapStart has not run
    LoadWebhooks();
}

public void OnMapStart()
{
    g_iRound = 0;
    g_flRoundStart = GetGameTime();
    g_hMapCount.Clear();
}

public void OnConfigsExecuted()
{
    LoadWebhooks();
}

// ------------------------------------------------------------------------
// Config
// ------------------------------------------------------------------------

void LoadWebhooks()
{
    g_sWebhook[KIND_SUGGEST][0] = '\0';
    g_sWebhook[KIND_BUG][0] = '\0';
    g_bHttp = GetExtensionFileStatus("rip.ext") == 1;

    char path[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, path, sizeof(path), "configs/redline_ze/feedback.cfg");
    if (!FileExists(path))
    {
        return;
    }

    KeyValues kv = new KeyValues("RedlineFeedback");
    if (!kv.ImportFromFile(path))
    {
        LogError("configs/redline_ze/feedback.cfg could not be read (check the quotes and braces). Feedback goes to the local log only.");
        delete kv;
        return;
    }

    char url[WEBHOOK_LEN];
    kv.GetString("webhook", url, sizeof(url));
    if (IsWebhookUrl(url, "webhook"))
    {
        strcopy(g_sWebhook[KIND_SUGGEST], WEBHOOK_LEN, url);
    }

    kv.GetString("webhook_bug", url, sizeof(url));
    if (IsWebhookUrl(url, "webhook_bug"))
    {
        strcopy(g_sWebhook[KIND_BUG], WEBHOOK_LEN, url);
    }
    else
    {
        strcopy(g_sWebhook[KIND_BUG], WEBHOOK_LEN, g_sWebhook[KIND_SUGGEST]);
    }
    delete kv;

    if (g_sWebhook[KIND_SUGGEST][0] != '\0' && !g_bHttp)
    {
        LogError("A Discord webhook is set in feedback.cfg, but the REST in Pawn extension (rip.ext) is not loaded. Feedback goes to the local log only.");
    }
}

// Only Discord's own webhook hosts: feedback (names, SteamIDs, text) must not go anywhere else
static const char g_sWebhookPrefixes[][] =
{
    "https://discord.com/api/webhooks/",
    "https://ptb.discord.com/api/webhooks/",
    "https://canary.discord.com/api/webhooks/",
    "https://discordapp.com/api/webhooks/"
};

// The URL itself is never printed: it is a secret
bool IsWebhookUrl(const char[] url, const char[] key)
{
    if (url[0] == '\0')
    {
        return false;
    }
    bool known = false;
    for (int i = 0; i < sizeof(g_sWebhookPrefixes); i++)
    {
        if (strncmp(url, g_sWebhookPrefixes[i], strlen(g_sWebhookPrefixes[i]), false) == 0)
        {
            known = true;
            break;
        }
    }
    if (!known)
    {
        LogError("\"%s\" in configs/redline_ze/feedback.cfg is not a Discord webhook URL (it should start with https://discord.com/api/webhooks/). Ignored.", key);
        return false;
    }
    return true;
}

bool DiscordReady(int kind)
{
    return g_bHttp && g_sWebhook[kind == KIND_BUG ? KIND_BUG : KIND_SUGGEST][0] != '\0';
}

// ------------------------------------------------------------------------
// Round tracking and chat tip
// ------------------------------------------------------------------------

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_iRound++;
    g_flRoundStart = GetGameTime();

    int every = g_cvAdvert.IntValue;
    if (g_cvEnabled.BoolValue && every > 0 && (g_iRound - 1) % every == 0)
    {
        CreateTimer(25.0, Timer_Advert, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

public Action Timer_Advert(Handle timer)
{
    PrintToChatAll("%s \x07EBEBEBFound a bug or have an idea? Type \x0799CCFF!bug <what happened>\x07EBEBEB or \x0799CCFF!suggest <your idea>\x07EBEBEB in chat. The team reads every one.", RLZE_CHAT_TAG);
    return Plugin_Stop;
}

// ------------------------------------------------------------------------
// Commands
// ------------------------------------------------------------------------

public Action Cmd_Suggest(int client, int args)
{
    Submit(client, KIND_SUGGEST);
    return Plugin_Handled;
}

public Action Cmd_Bug(int client, int args)
{
    Submit(client, KIND_BUG);
    return Plugin_Handled;
}

void Submit(int client, int kind)
{
    if (client <= 0 || !IsClientInGame(client))
    {
        ReplyToCommand(client, "[Redline] Feedback can only be sent by players in game.");
        return;
    }
    if (!g_cvEnabled.BoolValue)
    {
        ReplyToCommand(client, "%s \x07EBEBEBFeedback is turned off on this server.", RLZE_CHAT_TAG);
        return;
    }

    char text[TEXT_BUF];
    GetCmdArgString(text, sizeof(text));
    StripQuotes(text);
    CleanText(text);

    if (text[0] == '\0')
    {
        if (kind == KIND_BUG)
        {
            ReplyToCommand(client, "%s \x07EBEBEBType \x0799CCFF!bug <what went wrong>\x07EBEBEB, e.g. \x0799CCFF!bug the stage 2 elevator never came down\x07EBEBEB. Your map, round and position are added for you.", RLZE_CHAT_TAG);
        }
        else
        {
            ReplyToCommand(client, "%s \x07EBEBEBType \x0799CCFF!suggest <your idea>\x07EBEBEB, e.g. \x0799CCFF!suggest add ze_example to the map rotation\x07EBEBEB.", RLZE_CHAT_TAG);
        }
        return;
    }

    if (strlen(text) < g_cvMinLength.IntValue)
    {
        ReplyToCommand(client, "%s \x07EBEBEBPlease write a bit more (at least %d characters) so the team knows what you mean.", RLZE_CHAT_TAG, g_cvMinLength.IntValue);
        return;
    }

    char key[BUF_MED];
    GetPlayerKey(client, key, sizeof(key));
    bool limited = !CheckCommandAccess(client, "sm_rlze_feedback_nolimit", ADMFLAG_GENERIC, true);

    int now = GetTime();
    int count;
    g_hMapCount.GetValue(key, count);
    if (limited)
    {
        int nextAllowed;
        if (g_hNextAllowed.GetValue(key, nextAllowed) && nextAllowed > now)
        {
            ReplyToCommand(client, "%s \x07EBEBEBThanks! Please wait %d seconds before sending more feedback.", RLZE_CHAT_TAG, nextAllowed - now);
            return;
        }
        int maxPerMap = g_cvMaxPerMap.IntValue;
        if (maxPerMap > 0 && count >= maxPerMap)
        {
            ReplyToCommand(client, "%s \x07EBEBEBYou've sent %d messages this map, which is the limit. Thank you! You can send more on the next map.", RLZE_CHAT_TAG, maxPerMap);
            return;
        }
    }

    // Byte limit last: never split a UTF-8 character
    bool cut = TrimUtf8(text, g_cvMaxLength.IntValue);

    g_hNextAllowed.SetValue(key, now + g_cvCooldown.IntValue);
    g_hMapCount.SetValue(key, count + 1);

    WriteLocalLog(client, kind, text);

    if (DiscordReady(kind))
    {
        SendToDiscord(client, kind, text);
        if (cut)
        {
            PrintToChat(client, "%s \x07EBEBEBYour message was long, so it was cut to %d characters.", RLZE_CHAT_TAG, g_cvMaxLength.IntValue);
        }
    }
    else
    {
        PrintToChat(client, "%s \x07EBEBEBThanks! Your %s was saved for the team.", RLZE_CHAT_TAG, g_sKindName[kind]);
    }
}

public Action Cmd_Test(int client, int args)
{
    LoadWebhooks();

    if (!g_bHttp)
    {
        ReplyToCommand(client, "[Redline] The REST in Pawn extension (rip.ext) is not loaded, so nothing can be sent to Discord. Feedback is still saved to logs/rlze_feedback.log.");
        return Plugin_Handled;
    }
    if (g_sWebhook[KIND_SUGGEST][0] == '\0')
    {
        ReplyToCommand(client, "[Redline] No Discord webhook is set. Put it in addons/sourcemod/configs/redline_ze/feedback.cfg (see feedback.example.cfg). Feedback is still saved to logs/rlze_feedback.log.");
        return Plugin_Handled;
    }

    ReplyToCommand(client, "[Redline] Sending a test message to Discord...");
    SendToDiscord(client, KIND_TEST, "This is a test from sm_rlze_feedback_test. If you can read this, !suggest and !bug reach this channel.");
    if (!StrEqual(g_sWebhook[KIND_BUG], g_sWebhook[KIND_SUGGEST]))
    {
        SendToDiscord(client, KIND_BUG, "This is a test from sm_rlze_feedback_test for the bug report channel.");
    }
    return Plugin_Handled;
}

// ------------------------------------------------------------------------
// Context about the player and the round
// ------------------------------------------------------------------------

void GetPlayerKey(int client, char[] key, int maxlen)
{
    if (!GetClientAuthId(client, AuthId_Steam2, key, maxlen))
    {
        FormatEx(key, maxlen, "ip:%d", GetClientUserId(client));
        char ip[BUF_MED];
        if (GetClientIP(client, ip, sizeof(ip)))
        {
            FormatEx(key, maxlen, "ip:%s", ip);
        }
    }
}

void GetRoundText(char[] buffer, int maxlen)
{
    int secs = RoundToFloor(GetGameTime() - g_flRoundStart);
    if (secs < 0)
    {
        secs = 0;
    }
    if (g_iRound > 0)
    {
        FormatEx(buffer, maxlen, "#%d, %d:%02d in", g_iRound, secs / 60, secs % 60);
    }
    else
    {
        FormatEx(buffer, maxlen, "before round 1, %d:%02d after map start", secs / 60, secs % 60);
    }
}

void GetTeamText(int client, char[] buffer, int maxlen)
{
    int team = GetClientTeam(client);
    char teamName[BUF_SMALL];
    switch (team)
    {
        case 2: strcopy(teamName, sizeof(teamName), "Zombie");
        case 3: strcopy(teamName, sizeof(teamName), "Survivor");
        case 1: strcopy(teamName, sizeof(teamName), "Spectator");
        default: strcopy(teamName, sizeof(teamName), "No team");
    }

    if (team < 2)
    {
        strcopy(buffer, maxlen, teamName);
        return;
    }

    int cls = view_as<int>(TF2_GetPlayerClass(client));
    if (cls < 0 || cls >= sizeof(g_sClassName))
    {
        cls = 0;
    }
    FormatEx(buffer, maxlen, "%s, %s (%s)", teamName, g_sClassName[cls], IsPlayerAlive(client) ? g_sLife[1] : g_sLife[0]);
}

void AppendLoadoutItem(char[] buffer, int maxlen, const char[] label, int entity)
{
    if (entity <= MaxClients || !IsValidEntity(entity) || strlen(buffer) >= maxlen - 1)
    {
        return;
    }

    char classname[BUF_MED];
    if (!GetEntityClassname(entity, classname, sizeof(classname)))
    {
        return;
    }

    char item[BUF_LARGE];
    if (HasEntProp(entity, Prop_Send, "m_iItemDefinitionIndex"))
    {
        FormatEx(item, sizeof(item), "%s=%s#%d", label, classname, GetEntProp(entity, Prop_Send, "m_iItemDefinitionIndex"));
    }
    else
    {
        FormatEx(item, sizeof(item), "%s=%s", label, classname);
    }

    int length = strlen(buffer);
    if (length > 0)
    {
        if (length + 2 >= maxlen)
        {
            return;
        }
        StrCat(buffer, maxlen, ", ");
        length += 2;
    }
    if (length < maxlen - 1)
    {
        StrCat(buffer, maxlen, item);
    }
}

void GetLoadoutText(int client, char[] buffer, int maxlen)
{
    static const char slotNames[8][] =
    {
        "Primary", "Secondary", "Melee", "Building", "PDA", "PDA2", "Slot6", "Slot7"
    };

    buffer[0] = '\0';
    for (int slot = 0; slot < sizeof(slotNames); slot++)
    {
        int weapon = GetPlayerWeaponSlot(client, slot);
        AppendLoadoutItem(buffer, maxlen, slotNames[slot], weapon);
    }

    int wearable = -1;
    while ((wearable = FindEntityByClassname(wearable, "tf_wearable*")) != -1)
    {
        if (IsValidEntity(wearable)
            && HasEntProp(wearable, Prop_Send, "m_hOwnerEntity")
            && GetEntPropEnt(wearable, Prop_Send, "m_hOwnerEntity") == client)
        {
            AppendLoadoutItem(buffer, maxlen, "Wearable", wearable);
            if (strlen(buffer) >= maxlen - 1)
            {
                break;
            }
        }
    }

    if (buffer[0] == '\0')
    {
        strcopy(buffer, maxlen, "none found");
    }
}

int CountHumans()
{
    int n;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
        {
            n++;
        }
    }
    return n;
}

void GetMapText(char[] buffer, int maxlen)
{
    char map[PLATFORM_MAX_PATH];
    GetCurrentMap(map, sizeof(map));
    GetMapDisplayName(map, buffer, maxlen);
}

void WriteLocalLog(int client, int kind, const char[] text)
{
    char auth[BUF_MED];
    if (!GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth)))
    {
        strcopy(auth, sizeof(auth), "unverified");
    }
    char map[BUF_LARGE];
    GetMapText(map, sizeof(map));
    char round[BUF_MED];
    GetRoundText(round, sizeof(round));
    char team[BUF_MED];
    GetTeamText(client, team, sizeof(team));
    char loadout[LOADOUT_LEN];
    GetLoadoutText(client, loadout, sizeof(loadout));

    char pos[BUF_MED];
    pos[0] = '\0';
    if (kind == KIND_BUG && IsPlayerAlive(client))
    {
        float origin[VEC3_LEN];
        GetClientAbsOrigin(client, origin);
        FormatEx(pos, sizeof(pos), " | setpos %.0f %.0f %.0f", origin[AXIS_X], origin[AXIS_Y], origin[AXIS_Z]);
    }

    // Player names can hold control characters: clean them so a name can't start a fake log line
    char name[MAX_NAME_LENGTH];
    GetClientName(client, name, sizeof(name));
    CleanText(name);

    LogToFileEx(g_sLogPath, "[%s] %s <%s> | %s | round %s | %s | loadout %s%s | %s", g_sKindTag[kind], name, auth, map, round, team, loadout, pos, text);
}

// ------------------------------------------------------------------------
// Discord
// ------------------------------------------------------------------------

void SendToDiscord(int client, int kind, const char[] text)
{
    char escaped[ESCAPED_BUF];
    EscapeDiscord(text, escaped, sizeof(escaped));

    JSONObject embed = new JSONObject();
    embed.SetString("title", g_sKindTitle[kind]);
    embed.SetString("description", escaped);
    embed.SetInt("color", g_iKindColor[kind]);

    JSONArray fields = new JSONArray();
    char value[BUF_TEXT];
    char raw[BUF_LARGE];

    bool inGame = client > 0 && IsClientInGame(client);
    if (inGame)
    {
        GetClientName(client, raw, sizeof(raw));
        CleanText(raw); // same cleaning as the report text (zero-width / bidi characters out)
        EscapeDiscord(raw, value, sizeof(value));
        AddField(fields, "Player", value, true);

        char steam2[BUF_MED];
        char steam64[BUF_MED];
        if (GetClientAuthId(client, AuthId_Steam2, steam2, sizeof(steam2)) && GetClientAuthId(client, AuthId_SteamID64, steam64, sizeof(steam64)))
        {
            FormatEx(value, sizeof(value), "[%s](https://steamcommunity.com/profiles/%s)", steam2, steam64);
        }
        else
        {
            strcopy(value, sizeof(value), "not verified by Steam");
        }
        AddField(fields, "Steam ID", value, true);
    }
    else if (kind == KIND_TEST)
    {
        AddField(fields, "Sent by", "server console", true);
    }

    GetMapText(raw, sizeof(raw));
    EscapeDiscord(raw, value, sizeof(value));
    AddField(fields, "Map", value, true);

    GetRoundText(value, sizeof(value));
    AddField(fields, "Round", value, true);

    if (inGame)
    {
        GetTeamText(client, value, sizeof(value));
        AddField(fields, "Team", value, true);

        char loadout[LOADOUT_LEN];
        GetLoadoutText(client, loadout, sizeof(loadout));
        AddField(fields, "Loadout (class names and item IDs)", loadout, false);
    }

    FormatEx(value, sizeof(value), "%d / %d", CountHumans(), MaxClients);
    AddField(fields, "Players", value, true);

    if (kind == KIND_BUG && inGame && IsPlayerAlive(client))
    {
        float origin[VEC3_LEN];
        float angles[VEC3_LEN];
        GetClientAbsOrigin(client, origin);
        GetClientEyeAngles(client, angles);
        FormatEx(value, sizeof(value), "`setpos %.0f %.0f %.0f; setang %.0f %.0f 0`", origin[AXIS_X], origin[AXIS_Y], origin[AXIS_Z], angles[AXIS_X], angles[AXIS_Y]);
        AddField(fields, "Position (paste in console)", value, false);
    }

    embed.Set("fields", fields);
    delete fields;

    char hostname[BUF_LARGE];
    ConVar cvHost = FindConVar("hostname");
    if (cvHost != null)
    {
        cvHost.GetString(hostname, sizeof(hostname));
    }
    JSONObject footer = new JSONObject();
    FormatEx(value, sizeof(value), "Redline ZE v%s", RLZE_VERSION);
    if (hostname[0] != '\0')
    {
        Format(value, sizeof(value), "%s | %s", value, hostname);
    }
    footer.SetString("text", value);
    embed.Set("footer", footer);
    delete footer;

    JSONArray embeds = new JSONArray();
    embeds.Push(embed);
    delete embed;

    // No pings at all, whatever the text says
    JSONObject mentions = new JSONObject();
    JSONArray parse = new JSONArray();
    mentions.Set("parse", parse);
    delete parse;

    JSONObject payload = new JSONObject();
    payload.SetString("username", "Redline ZE Feedback");
    payload.Set("embeds", embeds);
    payload.Set("allowed_mentions", mentions);
    delete embeds;
    delete mentions;

    int userid = inGame ? GetClientUserId(client) : 0;
    QueueWebhookPost(kind == KIND_BUG ? KIND_BUG : KIND_SUGGEST, payload, (userid << 2) | kind);
}

// Posts now when the rate limit allows and nothing is waiting, otherwise queues. Takes the payload.
void QueueWebhookPost(int hook, JSONObject payload, int value)
{
    float now = GetEngineTime();
    if (g_hSendQueue.Length == 0 && now >= g_flNextSend)
    {
        PostWebhook(hook, payload, value);
        return;
    }

    if (g_hSendQueue.Length >= DISCORD_QUEUE_MAX)
    {
        delete payload;
        int kind = value & 3;
        LogError("Too many feedback posts waiting for Discord; this %s is only in logs/rlze_feedback.log.", g_sKindName[kind]);
        int client = GetClientOfUserId(value >> 2);
        if (kind != KIND_TEST && client > 0 && IsClientInGame(client))
        {
            PrintToChat(client, "%s \x07EBEBEBThanks! Your %s was saved for the team.", RLZE_CHAT_TAG, g_sKindName[kind]);
        }
        return;
    }

    DataPack pack = new DataPack();
    pack.WriteCell(hook);
    pack.WriteCell(value);
    pack.WriteCell(payload);
    g_hSendQueue.Push(pack);
    if (g_hSendTimer == null)
    {
        float wait = g_flNextSend - now;
        g_hSendTimer = CreateTimer((wait > 0.1) ? wait : 0.1, Timer_SendQueued);
    }
}

public Action Timer_SendQueued(Handle timer)
{
    g_hSendTimer = null;
    if (g_hSendQueue.Length == 0)
    {
        return Plugin_Stop;
    }

    DataPack pack = view_as<DataPack>(g_hSendQueue.Get(0));
    g_hSendQueue.Erase(0);
    pack.Reset();
    int hook = pack.ReadCell();
    int value = pack.ReadCell();
    JSONObject payload = view_as<JSONObject>(pack.ReadCell());
    delete pack;
    PostWebhook(hook, payload, value);

    if (g_hSendQueue.Length > 0)
    {
        g_hSendTimer = CreateTimer(DISCORD_SEND_INTERVAL, Timer_SendQueued);
    }
    return Plugin_Stop;
}

void PostWebhook(int hook, JSONObject payload, int value)
{
    g_flNextSend = GetEngineTime() + DISCORD_SEND_INTERVAL;
    HTTPRequest request = new HTTPRequest(g_sWebhook[hook]);
    request.Timeout = 15;
    request.Post(payload, OnWebhookDone, value);
    delete payload; // ripext frees the request itself once it completes
}

void AddField(JSONArray fields, const char[] name, const char[] value, bool isInline)
{
    JSONObject field = new JSONObject();
    field.SetString("name", name);
    if (value[0] != '\0')
    {
        field.SetString("value", value);
    }
    else
    {
        field.SetString("value", "-");
    }
    field.SetBool("inline", isInline);
    fields.Push(field);
    delete field;
}

public void OnWebhookDone(HTTPResponse response, any value, const char[] error)
{
    int userid = view_as<int>(value) >> 2;
    int kind = view_as<int>(value) & 3;
    int client = userid > 0 ? GetClientOfUserId(userid) : 0;

    HTTPStatus status = response.Status;
    bool ok = status == HTTPStatus_NoContent || status == HTTPStatus_OK;
    if (!ok)
    {
        // Never log the webhook URL: it is a secret
        LogError("Discord webhook did not accept the %s (HTTP %d) %s. It is still in logs/rlze_feedback.log.", g_sKindName[kind], view_as<int>(status), error);
    }

    if (kind == KIND_TEST)
    {
        char msg[BUF_TEXT];
        if (ok)
        {
            strcopy(msg, sizeof(msg), "[Redline] Test message delivered. Check the Discord channel.");
        }
        else if (status == HTTPStatus_NotFound || status == HTTPStatus_Unauthorized)
        {
            strcopy(msg, sizeof(msg), "[Redline] Discord says this webhook does not exist (deleted or mistyped). Copy the URL again into feedback.cfg.");
        }
        else
        {
            FormatEx(msg, sizeof(msg), "[Redline] Test message failed (HTTP %d). See the SourceMod error log for details.", view_as<int>(status));
        }

        if (client > 0 && IsClientInGame(client))
        {
            PrintToChat(client, "%s", msg);
            PrintToConsole(client, "%s", msg);
        }
        else if (userid == 0)
        {
            PrintToServer("%s", msg);
        }
        return;
    }

    if (client > 0 && IsClientInGame(client))
    {
        if (ok)
        {
            PrintToChat(client, "%s \x07EBEBEBThanks! Your %s was sent to the Redline team.", RLZE_CHAT_TAG, g_sKindName[kind]);
        }
        else
        {
            PrintToChat(client, "%s \x07EBEBEBThanks! Your %s was saved for the team.", RLZE_CHAT_TAG, g_sKindName[kind]);
        }
    }
}

// ------------------------------------------------------------------------
// Text helpers
// ------------------------------------------------------------------------

// Invisible / direction-changing Unicode (zero-width spaces and joiners, LRM / RLM, bidi embeddings and
// overrides like U+202E, bidi isolates): they can reverse or hide text in the log and on Discord
bool IsInvisibleFormatChar(const char[] text, int i)
{
    if ((text[i] & 0xFF) != 0xE2 || text[i + 1] == '\0' || text[i + 2] == '\0')
    {
        return false;
    }
    int b1 = text[i + 1] & 0xFF;
    int b2 = text[i + 2] & 0xFF;
    return (b1 == 0x80 && ((b2 >= 0x8B && b2 <= 0x8F) || (b2 >= 0xAA && b2 <= 0xAE)))  // U+200B-200F, U+202A-202E
        || (b1 == 0x81 && (b2 == 0xA0 || (b2 >= 0xA6 && b2 <= 0xA9)));                 // U+2060, U+2066-2069
}

// Control characters (newlines, tabs, colour codes) become spaces, invisible / bidi Unicode is dropped,
// runs of spaces collapse, ends are trimmed
void CleanText(char[] text)
{
    int o = 0;
    bool lastSpace = true;
    for (int i = 0; text[i] != '\0'; i++)
    {
        if (IsInvisibleFormatChar(text, i))
        {
            i += 2;
            continue;
        }
        int c = text[i] & 0xFF;
        if (c < 0x20 || c == 0x7F)
        {
            c = ' ';
        }
        if (c == ' ')
        {
            if (lastSpace)
            {
                continue;
            }
            lastSpace = true;
        }
        else
        {
            lastSpace = false;
        }
        text[o++] = c;
    }
    text[o] = '\0';
    TrimString(text);
}

// Cuts text to at most maxBytes bytes, backing up so a multi-byte UTF-8 character is never split
bool TrimUtf8(char[] text, int maxBytes)
{
    if (strlen(text) <= maxBytes)
    {
        return false;
    }
    int cut = maxBytes;
    while (cut > 0 && (text[cut] & 0xC0) == 0x80)
    {
        cut--;
    }
    text[cut] = '\0';
    TrimString(text);
    return true;
}

// Escapes Discord markdown so player text shows as typed, and breaks up @mentions and links (":" before
// "//") with a zero-width space, so a player can't post a clickable link into the team's channel
void EscapeDiscord(const char[] input, char[] output, int maxlen)
{
    int o = 0;
    for (int i = 0; input[i] != '\0'; i++)
    {
        int c = input[i] & 0xFF;
        // # and - only start a heading / list at the very beginning (the text is one line)
        bool escape = c == '\\' || c == '*' || c == '_' || c == '~' || c == '`' || c == '|' || c == '>' || c == '[' || c == ']' || c == '<'
                   || (i == 0 && (c == '#' || c == '-'));
        bool breakAfter = c == '@' || (c == ':' && input[i + 1] == '/' && input[i + 2] == '/');
        int need = breakAfter ? 4 : (escape ? 2 : 1);
        if (o + need >= maxlen)
        {
            break;
        }
        if (escape)
        {
            output[o++] = '\\';
        }
        output[o++] = c;
        if (breakAfter)
        {
            output[o++] = 0xE2; // U+200B zero-width space
            output[o++] = 0x80;
            output[o++] = 0x8B;
        }
    }
    output[o] = '\0';
}
