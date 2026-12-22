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
    name        = "[Redline ZE] Map Items",
    author      = RLZE_AUTHOR,
    description = "Pick up, hold and use ported CS:S map items (E key / !item) - TF2 version of entWatch-style items.",
    version     = RLZE_VERSION,
    url         = "https://github.com/redline-ze/ze-plugins"
};

// ========================================================================
// How it works
//
// The CS:S->TF2 porter replaces every item weapon (weapon_elite etc.) with a prop_dynamic "carrier" of the
// same targetname, converts the weapon's OnPlayerPickup outputs onto a logic_relay named <item>_rlze_pickup,
// and lists the item in the map profile ("items" block). This plugin:
//   * gives a free carrier to the first Human Survivor who walks into it (no key, so no E-spam races),
//   * fires the pickup relay with the player as !activator (map tags the holder, plays effects...),
//   * parents the carrier to the player so everything the map parented to the item follows the holder,
//   * lets the holder use the item with E / !item by pressing the item's child func_button(s),
//   * drops the item where the holder died / was infected / left.
// Items with "team" "zombie" in the profile (a Zombie boss knife...) work the same way, for Zombies only.
// Items marked "templated" in the profile are removed by their point_template at map spawn and only exist
// once the map ForceSpawns the template: their carrier is picked up from the template's OnEntitySpawned,
// by name, or by name + the "&0001" suffix a template without "Preserve entity names" adds.
// ========================================================================

#define MAX_ITEMS          64
#define ITEM_MAX_HELD      1

ConVar g_cvEnabled;
ConVar g_cvRange;
ConVar g_cvUseCooldown;
ConVar g_cvUseKey;

Handle g_hItemHud;
int    g_iPrevButtons[MAXPLAYERS + 1];

#define USEKEY_E        0
#define USEKEY_RELOAD   1
#define USEKEY_MOUSE3   2

int   g_iItemCount;
char  g_sItemName[MAX_ITEMS][BUF_MED];
char  g_sItemDisplay[MAX_ITEMS][BUF_MED];
char  g_sItemRelay[MAX_ITEMS][BUF_MED];
char  g_sItemButtons[MAX_ITEMS][BUF_TEXT];
bool  g_bItemAbility[MAX_ITEMS];
bool  g_bItemTemplated[MAX_ITEMS];
bool  g_bItemZombie[MAX_ITEMS];              // "team" "zombie": only Zombies can hold it, else only Survivors
char  g_sItemSuffix[MAX_ITEMS][BUF_SMALL];   // "&0001"-style name fixup of a templated carrier, else empty
int   g_iItemCarrier[MAX_ITEMS];
int   g_iItemSprite[MAX_ITEMS];
int   g_iItemOwner[MAX_ITEMS];
float g_flItemUseNext[MAX_ITEMS];
float g_flItemReadyAt[MAX_ITEMS];
float g_flItemCooldown[MAX_ITEMS];
// The map's own cooldown (it locks the item's button after use): learned from the first use per map,
// so the HUD can count it down from then on
float g_flItemUsedAt[MAX_ITEMS];
float g_flItemMapCooldown[MAX_ITEMS];
bool  g_bItemSawLock[MAX_ITEMS];
#define ITEM_HUD_HOLD 2.0
float g_flItemPickupAt[MAX_ITEMS];   // a dropped item can't be picked up again before this time
int   g_iItemLastDropper[MAX_ITEMS]; // userid that dropped it: can't walk-pick it again until they step away
#define ITEM_REPICKUP_DELAY 3.0
float g_vItemLastPos[MAX_ITEMS][VEC3_LEN];
char  g_sHolderPrevName[MAX_ITEMS][BUF_MED];
char  g_sHolderName[MAX_ITEMS][BUF_MED];

float g_flNextHint[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_cvEnabled     = CreateConVar("sm_rlze_items", "1", "Enable map items (pickup / hold / use of ported CS:S ZE items).", _, true, 0.0, true, 1.0);
    g_cvRange       = CreateConVar("sm_rlze_item_range", "64.0", "How close (from the player's body) a Survivor must walk to a map item to pick it up automatically.", _, true, 32.0, true, 200.0);
    g_cvUseCooldown = CreateConVar("sm_rlze_item_use_cooldown", "0.8", "Minimum seconds between item activations by one holder (the map adds its own cooldowns).", _, true, 0.1, true, 10.0);

    g_cvUseKey      = CreateConVar("sm_rlze_item_use_key", "0", "Key that uses a held item: 0 = E (map buttons are pressed by hitting them, so E is free), 1 = Reload (R, can waste items when reloading), 2 = Mouse3 (middle click). Items are picked up by walking into them.", _, true, 0.0, true, 2.0);

    AutoExecConfig(true, "redline_ze_items");

    g_hItemHud = CreateHudSynchronizer();

    HookEvent("teamplay_round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("player_death", Event_PlayerDeath);

    AddCommandListener(Command_VoiceMenu, "voicemenu");
    RegConsoleCmd("sm_item", Command_UseItem, "Use the map item you are holding.");
    RegConsoleCmd("sm_useitem", Command_UseItem, "Use the map item you are holding.");
    RegConsoleCmd("sm_dropitem", Command_DropItem, "Drop the map item you are holding.");
    RegConsoleCmd("sm_drop", Command_DropItem, "Drop the map item you are holding.");
    AddCommandListener(Listener_DropItem, "dropitem");

    HookEntityOutput("point_template", "OnEntitySpawned", Output_TemplateSpawned);

    CreateTimer(0.5, Timer_Maintain, _, TIMER_REPEAT);
    CreateTimer(0.1, Timer_WalkPickup, _, TIMER_REPEAT);

    LoadItemProfile();
    CreateTimer(1.0, Timer_ResolveItems, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapStart()
{
    PrecacheModel("materials/sprites/glow01.vmt", true);
    LoadItemProfile();
    CreateTimer(1.5, Timer_ResolveItems, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnPluginEnd()
{
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] != 0)
        {
            DropItem(i);
        }
    }
}

// ========================================================================
// Profile loading & entity resolution
// ========================================================================

void StrToLowerInPlace(char[] str)
{
    for (int i = 0; str[i] != '\0'; i++)
    {
        str[i] = CharToLower(str[i]);
    }
}

void LoadItemProfile()
{
    g_iItemCount = 0;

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
        delete kv;
        return;
    }

    if (kv.JumpToKey("items") && kv.GotoFirstSubKey())
    {
        do
        {
            if (g_iItemCount >= MAX_ITEMS)
            {
                break;
            }

            int i = g_iItemCount;
            char type[BUF_SMALL];
            char team[BUF_SMALL];
            kv.GetSectionName(g_sItemName[i], sizeof(g_sItemName[]));
            kv.GetString("display", g_sItemDisplay[i], sizeof(g_sItemDisplay[]), g_sItemName[i]);
            kv.GetString("pickup_relay", g_sItemRelay[i], sizeof(g_sItemRelay[]), "");
            kv.GetString("buttons", g_sItemButtons[i], sizeof(g_sItemButtons[]), "");
            kv.GetString("type", type, sizeof(type), "ability");

            kv.GetString("team", team, sizeof(team), "human");

            g_bItemAbility[i]   = StrEqual(type, "ability", false);
            g_bItemZombie[i]    = StrEqual(team, "zombie", false);
            g_bItemTemplated[i] = (kv.GetNum("templated", 0) != 0);
            g_sItemSuffix[i][0] = '\0';
            g_iItemCarrier[i]   = INVALID_ENT_REFERENCE;
            g_iItemSprite[i]    = INVALID_ENT_REFERENCE;
            g_iItemOwner[i]     = 0;
            g_flItemUseNext[i]  = 0.0;
            g_flItemReadyAt[i]  = 0.0;
            g_flItemCooldown[i] = kv.GetFloat("cooldown", 0.0);
            g_flItemUsedAt[i]   = 0.0;
            g_flItemMapCooldown[i] = 0.0;
            g_bItemSawLock[i]   = false;
            g_iItemCount++;
        }
        while (kv.GotoNextKey());
    }

    delete kv;

    if (g_iItemCount > 0)
    {
        LogMessage("[Redline ZE Items] Loaded %d map item(s) for '%s'.", g_iItemCount, mapName);
    }
}

int FindEntByName(const char[] classname, const char[] name)
{
    int ent = -1;
    char buf[BUF_MED];
    while ((ent = FindEntityByClassname(ent, classname)) != -1)
    {
        GetEntPropString(ent, Prop_Data, "m_iName", buf, sizeof(buf));
        if (StrEqual(buf, name, false))
        {
            return ent;
        }
    }
    return -1;
}

int FindButtonByName(const char[] name)
{
    int ent = FindEntByName("func_button", name);
    if (ent == -1)
    {
        ent = FindEntByName("func_rot_button", name);
    }
    return ent;
}

// A templated item's buttons come from the same template, so they carry the carrier's name suffix
int FindItemButton(int idx, const char[] name)
{
    if (g_sItemSuffix[idx][0] != '\0')
    {
        char fixed[BUF_MED];
        FormatEx(fixed, sizeof(fixed), "%s%s", name, g_sItemSuffix[idx]);
        int ent = FindButtonByName(fixed);
        if (ent != -1)
        {
            return ent;
        }
    }
    return FindButtonByName(name);
}

// The pickup relay: a template that renames what it spawns gives it the carrier's "&NNNN" suffix too
int FindItemRelay(int idx)
{
    if (g_sItemSuffix[idx][0] != '\0')
    {
        char fixed[BUF_MED];
        FormatEx(fixed, sizeof(fixed), "%s%s", g_sItemRelay[idx], g_sItemSuffix[idx]);
        int ent = FindEntByName("logic_relay", fixed);
        if (ent != -1)
        {
            return ent;
        }
    }
    return FindEntByName("logic_relay", g_sItemRelay[idx]);
}

bool IsCarrierTaken(int ent, int exceptIdx)
{
    for (int j = 0; j < g_iItemCount; j++)
    {
        if (j != exceptIdx && EntRefToEntIndex(g_iItemCarrier[j]) == ent)
        {
            return true;
        }
    }
    return false;
}

// The item's carrier prop. Templated items also match "<name>&NNNN" (template name fixup), never a
// longer name such as "<name>_2".
int FindItemCarrier(int idx)
{
    int len = strlen(g_sItemName[idx]);
    int ent = -1;
    char buf[BUF_MED];
    while ((ent = FindEntityByClassname(ent, "prop_dynamic")) != -1)
    {
        GetEntPropString(ent, Prop_Data, "m_iName", buf, sizeof(buf));
        if (StrEqual(buf, g_sItemName[idx], false))
        {
            if (!IsCarrierTaken(ent, idx))
            {
                return ent;
            }
        }
        else if (g_bItemTemplated[idx] && buf[len] == '&' && strncmp(buf, g_sItemName[idx], len, false) == 0
            && !IsCarrierTaken(ent, idx))
        {
            return ent;
        }
    }
    return -1;
}

void BindItemCarrier(int idx, int carrier)
{
    char buf[BUF_MED];
    GetEntPropString(carrier, Prop_Data, "m_iName", buf, sizeof(buf));
    int len = strlen(g_sItemName[idx]);
    strcopy(g_sItemSuffix[idx], sizeof(g_sItemSuffix[]), buf[len]);

    g_iItemCarrier[idx] = EntIndexToEntRef(carrier);
    g_iItemSprite[idx]  = SpawnItemOrb(carrier);
    g_flItemUseNext[idx] = 0.0;
}

// A point_template spawned its entities: give every templated item still without a carrier its new one
public void Output_TemplateSpawned(const char[] output, int caller, int activator, float delay)
{
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (!g_bItemTemplated[i] || g_iItemOwner[i] != 0)
        {
            continue;
        }
        int old = EntRefToEntIndex(g_iItemCarrier[i]);
        if (old != INVALID_ENT_REFERENCE && IsValidEntity(old))
        {
            continue;
        }

        int carrier = FindItemCarrier(i);
        if (carrier == -1)
        {
            continue;
        }
        int oldSprite = EntRefToEntIndex(g_iItemSprite[i]);
        if (oldSprite != INVALID_ENT_REFERENCE && oldSprite > MaxClients && IsValidEntity(oldSprite))
        {
            AcceptEntityInput(oldSprite, "Kill");
        }
        g_flItemPickupAt[i] = 0.0;
        g_iItemLastDropper[i] = 0;
        BindItemCarrier(i, carrier);
        LogMessage("[Redline ZE Items] Templated item '%s' spawned (carrier '%s%s').", g_sItemName[i], g_sItemName[i], g_sItemSuffix[i]);
    }
}

public Action Timer_ResolveItems(Handle timer)
{
    ResolveItems();
    return Plugin_Stop;
}

void ResolveItems()
{
    int resolved = 0;
    for (int i = 0; i < g_iItemCount; i++)
    {
        int oldSprite = EntRefToEntIndex(g_iItemSprite[i]);
        if (oldSprite != INVALID_ENT_REFERENCE && oldSprite > MaxClients && IsValidEntity(oldSprite))
        {
            AcceptEntityInput(oldSprite, "Kill");
        }

        g_iItemOwner[i]   = 0;
        g_flItemReadyAt[i] = 0.0;
        g_flItemUsedAt[i] = 0.0;
        g_bItemSawLock[i] = false;
        g_flItemPickupAt[i] = 0.0;
        g_iItemLastDropper[i] = 0;
        g_iItemCarrier[i] = INVALID_ENT_REFERENCE;
        g_iItemSprite[i]  = INVALID_ENT_REFERENCE;
        g_sItemSuffix[i][0] = '\0';

        int carrier = FindItemCarrier(i);
        if (carrier == -1)
        {
            if (g_bItemTemplated[i])
            {
                LogMessage("[Redline ZE Items] '%s' is spawned by a point_template; waiting for the map to spawn it.", g_sItemName[i]);
            }
            continue;
        }

        // A carrier still parented to a player is last round's (the map was not reset): say so in the log
        int parent = GetEntPropEnt(carrier, Prop_Data, "m_hMoveParent");
        if (parent >= 1 && parent <= MaxClients)
        {
            LogMessage("[Redline ZE Items] '%s' is still attached to a player at round start: the map was not reset.", g_sItemName[i]);
            AcceptEntityInput(carrier, "ClearParent");
        }

        BindItemCarrier(i, carrier);
        resolved++;
    }

    if (g_iItemCount > 0)
    {
        LogMessage("[Redline ZE Items] %d of %d map item(s) found and ready.", resolved, g_iItemCount);
    }
}

int SpawnItemOrb(int carrier)
{
    int sprite = CreateEntityByName("env_sprite");
    if (sprite == -1)
    {
        return INVALID_ENT_REFERENCE;
    }

    float pos[VEC3_LEN];
    GetEntPropVector(carrier, Prop_Data, "m_vecAbsOrigin", pos);

    DispatchKeyValue(sprite, "model", "materials/sprites/glow01.vmt");
    DispatchKeyValue(sprite, "rendermode", "9");
    DispatchKeyValue(sprite, "renderamt", "230");
    DispatchKeyValue(sprite, "rendercolor", "80 170 255");
    DispatchKeyValue(sprite, "scale", "0.6");
    DispatchKeyValue(sprite, "GlowProxySize", "16.0");
    DispatchSpawn(sprite);
    ActivateEntity(sprite);

    pos[AXIS_Z] += 12.0;
    TeleportEntity(sprite, pos, NULL_VECTOR, NULL_VECTOR);
    SetVariantString("!activator");
    AcceptEntityInput(sprite, "SetParent", carrier);
    AcceptEntityInput(sprite, "ShowSprite");
    return EntIndexToEntRef(sprite);
}

// ========================================================================
// Pickup / drop / use
// ========================================================================

// Alive and on the side the item is for: Survivors, or Zombies for a "team" "zombie" item
bool CanHoldItem(int idx, int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || !IsPlayerAlive(client))
    {
        return false;
    }
    // Fail closed: no rlze_core means no item pickups
    return LibraryExists("redline_ze") && RLZE_IsEnabled() && RLZE_IsPlayerZombie(client) == g_bItemZombie[idx];
}

int GetHeldItem(int client)
{
    int uid = GetClientUserId(client);
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] == uid)
        {
            return i;
        }
    }
    return -1;
}

int CountHeldItems(int client)
{
    int uid = GetClientUserId(client);
    int count = 0;
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] == uid)
        {
            count++;
        }
    }
    return count;
}

// Walk-over pickup: a free item goes to the closest eligible player whose body reaches it.
// No key press, so there is no E-spam race for items and no accidental use while fighting for one.
public Action Timer_WalkPickup(Handle timer)
{
    if (!g_cvEnabled.BoolValue || g_iItemCount == 0)
    {
        return Plugin_Continue;
    }

    float now = GetGameTime();
    float range = g_cvRange.FloatValue;
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] != 0 || now < g_flItemPickupAt[i])
        {
            continue;
        }

        int carrier = EntRefToEntIndex(g_iItemCarrier[i]);
        if (carrier == INVALID_ENT_REFERENCE || !IsValidEntity(carrier))
        {
            continue;
        }

        float pos[VEC3_LEN];
        GetEntPropVector(carrier, Prop_Data, "m_vecAbsOrigin", pos);

        int best = -1;
        float bestDist = range;
        bool dropperNear = false;
        int dropper = (g_iItemLastDropper[i] != 0) ? GetClientOfUserId(g_iItemLastDropper[i]) : 0;
        for (int client = 1; client <= MaxClients; client++)
        {
            if (!CanHoldItem(i, client) || IsFakeClient(client))
            {
                continue;
            }

            float dist = GetDistanceToBody(client, pos);
            if (client == dropper)
            {
                // Whoever dropped it must step away first, or !drop would hand it straight back
                if (dist <= range * 1.5)
                {
                    dropperNear = true;
                }
                continue;
            }

            if (dist <= bestDist && CountHeldItems(client) < ITEM_MAX_HELD)
            {
                float eye[VEC3_LEN];
                GetClientEyePosition(client, eye);
                if (CanSeeCarrier(eye, pos, carrier))
                {
                    bestDist = dist;
                    best = client;
                }
            }
        }

        if (!dropperNear)
        {
            g_iItemLastDropper[i] = 0;
        }
        if (best != -1)
        {
            PickupItem(i, best);
        }
    }
    return Plugin_Continue;
}

// Distance from a point to the player's standing body (a vertical segment from feet to eyes), so an
// item lying on the floor and one floating at chest height are both reached by walking into them
float GetDistanceToBody(int client, const float pos[VEC3_LEN])
{
    float feet[VEC3_LEN];
    float eye[VEC3_LEN];
    GetClientAbsOrigin(client, feet);
    GetClientEyePosition(client, eye);

    float point[VEC3_LEN];
    point = feet;
    if (pos[AXIS_Z] > eye[AXIS_Z])
    {
        point[AXIS_Z] = eye[AXIS_Z];
    }
    else if (pos[AXIS_Z] > feet[AXIS_Z])
    {
        point[AXIS_Z] = pos[AXIS_Z];
    }
    return GetVectorDistance(point, pos);
}

// No grabbing items through walls / floors: the carrier (or something parented to it) must be the first thing hit
bool CanSeeCarrier(const float eye[VEC3_LEN], const float pos[VEC3_LEN], int carrier)
{
    float target[VEC3_LEN];
    target = pos;
    target[AXIS_Z] += 8.0;

    Handle tr = TR_TraceRayFilterEx(eye, target, MASK_SOLID, RayType_EndPoint, TraceFilter_ItemLos, carrier);

    bool visible = true;
    if (TR_DidHit(tr))
    {
        float hit[VEC3_LEN];
        TR_GetEndPosition(hit, tr);
        visible = GetVectorDistance(hit, target) <= 24.0;
    }
    delete tr;
    return visible;
}

public bool TraceFilter_ItemLos(int entity, int contentsMask, any carrier)
{
    if (entity >= 1 && entity <= MaxClients)
    {
        return false;
    }
    if (entity == carrier)
    {
        return false;
    }
    if (entity > MaxClients && HasEntProp(entity, Prop_Data, "m_hMoveParent")
        && GetEntPropEnt(entity, Prop_Data, "m_hMoveParent") == carrier)
    {
        return false;
    }
    return true;
}

void SetItemVisible(int idx, bool visible)
{
    int carrier = EntRefToEntIndex(g_iItemCarrier[idx]);
    if (carrier != INVALID_ENT_REFERENCE && IsValidEntity(carrier))
    {
        AcceptEntityInput(carrier, visible ? "EnableDraw" : "DisableDraw");
    }

    int sprite = EntRefToEntIndex(g_iItemSprite[idx]);
    if (sprite != INVALID_ENT_REFERENCE && IsValidEntity(sprite))
    {
        AcceptEntityInput(sprite, visible ? "ShowSprite" : "HideSprite");
    }
}

void PickupItem(int idx, int client)
{
    int carrier = EntRefToEntIndex(g_iItemCarrier[idx]);
    if (carrier == INVALID_ENT_REFERENCE || !IsValidEntity(carrier))
    {
        return;
    }

    g_iItemOwner[idx] = GetClientUserId(client);
    GetClientAbsOrigin(client, g_vItemLastPos[idx]);

    // Remember the name before the map's pickup relay renames the holder, so a drop can undo it
    GetEntPropString(client, Prop_Data, "m_iName", g_sHolderPrevName[idx], sizeof(g_sHolderPrevName[]));
    g_sHolderName[idx][0] = '\0';
    DataPack pack;
    CreateDataTimer(0.3, Timer_CaptureHolderName, pack, TIMER_FLAG_NO_MAPCHANGE);
    pack.WriteCell(idx);
    pack.WriteCell(g_iItemOwner[idx]);
    pack.WriteString(g_sHolderPrevName[idx]);

    // Map-side pickup logic first (tags the holder, plays effects, announces...)
    if (g_sItemRelay[idx][0] != '\0')
    {
        int relay = FindItemRelay(idx);
        if (relay != -1)
        {
            AcceptEntityInput(relay, "Trigger", client, client);
        }
    }

    // Carry: everything the map parented to the item now follows the holder. Move the carrier onto
    // the holder while still unparented, then parent: TeleportEntity on a parented entity sets its
    // world position, so a zero teleport after SetParent would fling it to the map origin.
    float holderPos[VEC3_LEN];
    float holderAng[VEC3_LEN];
    GetClientAbsOrigin(client, holderPos);
    GetClientAbsAngles(client, holderAng);
    TeleportEntity(carrier, holderPos, holderAng, NULL_VECTOR);
    SetVariantString("!activator");
    AcceptEntityInput(carrier, "SetParent", client);
    SetItemVisible(idx, false);

    char keyName[BUF_SMALL];
    GetUseKeyName(keyName, sizeof(keyName));

    PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBpicked up \x07FFD700%s\x07EBEBEB!", RLZE_CHAT_TAG, client, g_sItemDisplay[idx]);
    if (g_bItemAbility[idx])
    {
        PrintToChat(client, "%s \x07EBEBEBPress \x07FFD700%s\x07EBEBEB (or type \x07FFD700!item\x07EBEBEB) to use it, \x07FFD700!drop\x07EBEBEB to drop it.", RLZE_CHAT_TAG, keyName);
    }
    else
    {
        PrintToChat(client, "%s \x07EBEBEBType \x07FFD700!drop\x07EBEBEB to drop it.", RLZE_CHAT_TAG);
    }
    g_flNextHint[client] = 0.0;
}

void GetUseKeyName(char[] buffer, int maxlen)
{
    switch (g_cvUseKey.IntValue)
    {
        case USEKEY_E:      strcopy(buffer, maxlen, "E");
        case USEKEY_MOUSE3: strcopy(buffer, maxlen, "Mouse3 (middle click)");
        default:            strcopy(buffer, maxlen, "R");
    }
}

// Relay outputs run through the event queue, so read the holder's new name a moment after pickup
public Action Timer_CaptureHolderName(Handle timer, DataPack pack)
{
    pack.Reset();
    int idx = pack.ReadCell();
    int uid = pack.ReadCell();
    char prevName[BUF_MED];
    pack.ReadString(prevName, sizeof(prevName));

    int client = GetClientOfUserId(uid);
    if (idx >= g_iItemCount || client <= 0 || !IsClientInGame(client))
    {
        return Plugin_Stop;
    }

    char name[BUF_MED];
    GetEntPropString(client, Prop_Data, "m_iName", name, sizeof(name));
    if (g_iItemOwner[idx] == uid)
    {
        if (!StrEqual(name, g_sHolderPrevName[idx]))
        {
            strcopy(g_sHolderName[idx], sizeof(g_sHolderName[]), name);
        }
    }
    else if (!StrEqual(name, prevName) && GetHeldItem(client) == -1)
    {
        // Dropped, died or turned before the map's rename landed: the tag arrived after the drop
        // already ran, so take it off now or they keep passing the item's name filters all round.
        SetEntPropString(client, Prop_Data, "m_iName", prevName);
    }
    return Plugin_Stop;
}

// Undo the map's holder tag so an ex-holder no longer passes the item's filter_activator_name checks
void RestoreHolderName(int idx, int owner)
{
    if (owner > 0 && IsClientInGame(owner) && g_sHolderName[idx][0] != '\0')
    {
        char name[BUF_MED];
        GetEntPropString(owner, Prop_Data, "m_iName", name, sizeof(name));
        if (StrEqual(name, g_sHolderName[idx]))
        {
            SetEntPropString(owner, Prop_Data, "m_iName", g_sHolderPrevName[idx]);
        }
    }
    g_sHolderName[idx][0] = '\0';
    g_sHolderPrevName[idx][0] = '\0';
}

void DropItem(int idx)
{
    int owner = GetClientOfUserId(g_iItemOwner[idx]);
    RestoreHolderName(idx, owner);
    float pos[VEC3_LEN];
    if (owner > 0 && IsClientInGame(owner))
    {
        GetClientAbsOrigin(owner, pos);
    }
    else
    {
        pos = g_vItemLastPos[idx];
    }

    int carrier = EntRefToEntIndex(g_iItemCarrier[idx]);
    if (carrier != INVALID_ENT_REFERENCE && IsValidEntity(carrier))
    {
        AcceptEntityInput(carrier, "ClearParent");
        pos[AXIS_Z] += 16.0;
        TeleportEntity(carrier, pos, NULL_VECTOR, NULL_VECTOR);
    }

    g_iItemLastDropper[idx] = g_iItemOwner[idx];
    g_iItemOwner[idx] = 0;
    // The lock is only watched while someone holds the item: if the map unlocks it on the ground,
    // the next holder must not time the whole gap as the map's cooldown
    g_bItemSawLock[idx] = false;
    // Short delay before anyone can grab it again: drop / re-grab spam would replay the map's pickup
    // relay (effects, announcements, sometimes the map's own item resets) every time.
    g_flItemPickupAt[idx] = GetGameTime() + ITEM_REPICKUP_DELAY;
    SetItemVisible(idx, true);

    if (owner > 0 && IsClientInGame(owner))
    {
        PrintToChatAll("%s \x0766CCFF%N \x07EBEBEBdropped \x07FFD700%s\x07EBEBEB.", RLZE_CHAT_TAG, owner, g_sItemDisplay[idx]);
    }
}

void UseItem(int client)
{
    int idx = GetHeldItem(client);
    if (idx == -1)
    {
        PrintToChat(client, "%s \x07EBEBEBYou are not holding a map item.", RLZE_CHAT_TAG);
        return;
    }

    if (!g_bItemAbility[idx])
    {
        PrintToChat(client, "%s \x07FFD700%s \x07EBEBEBhas no active ability.", RLZE_CHAT_TAG, g_sItemDisplay[idx]);
        return;
    }

    float cdLeft = g_flItemReadyAt[idx] - GetGameTime();
    if (cdLeft > 0.0)
    {
        PrintToChat(client, "%s \x07FF5050%s is on cooldown (%ds).", RLZE_CHAT_TAG, g_sItemDisplay[idx], RoundToCeil(cdLeft));
        return;
    }

    float now = GetGameTime();
    if (now < g_flItemUseNext[idx])
    {
        return;
    }
    g_flItemUseNext[idx] = now + g_cvUseCooldown.FloatValue;

    char names[BUF_TEXT];
    strcopy(names, sizeof(names), g_sItemButtons[idx]);

    char parts[8][BUF_MED];
    int count = ExplodeString(names, ",", parts, sizeof(parts), sizeof(parts[]));
    int pressed = 0;
    int found = 0;
    for (int i = 0; i < count; i++)
    {
        TrimString(parts[i]);
        if (parts[i][0] == '\0')
        {
            continue;
        }

        int button = FindItemButton(idx, parts[i]);
        if (button == -1)
        {
            continue;
        }
        found++;

        // "Press" ignores the lock, but maps lock item buttons as their own cooldown / stage gate
        if (HasEntProp(button, Prop_Data, "m_bLocked") && GetEntProp(button, Prop_Data, "m_bLocked") != 0)
        {
            continue;
        }
        AcceptEntityInput(button, "Press", client, client);
        pressed++;
    }

    if (pressed == 0 && found > 0)
    {
        PrintToChat(client, "%s \x07FF5050%s is not ready yet.", RLZE_CHAT_TAG, g_sItemDisplay[idx]);
        LogMessage("[Redline ZE Items] %N used '%s': all %d of its button(s) are locked by the map.", client, g_sItemName[idx], found);
    }
    else if (pressed > 0)
    {
        PrintToChat(client, "%s Used %s.", RLZE_CHAT_TAG, g_sItemDisplay[idx]);
        g_flItemUsedAt[idx] = GetGameTime();
        g_bItemSawLock[idx] = false;
        if (g_flItemCooldown[idx] > 0.0)
        {
            g_flItemReadyAt[idx] = GetGameTime() + g_flItemCooldown[idx];
        }
    }
    else if (pressed == 0)
    {
        PrintToChat(client, "%s \x07FF5050%s has no usable trigger on this map.", RLZE_CHAT_TAG, g_sItemDisplay[idx]);
        LogMessage("[Redline ZE Items] %N used '%s': none of its buttons (%s) exist right now.", client, g_sItemName[idx], g_sItemButtons[idx]);
    }
}

// ========================================================================
// Input: E key (MEDIC! voice) and commands
// ========================================================================

public Action Command_VoiceMenu(int client, const char[] command, int argc)
{
    if (!g_cvEnabled.BoolValue || g_iItemCount == 0 || argc < 2 || client < 1 || !IsClientInGame(client))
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

    // Items are picked up by walking into them and map buttons by hitting them, so E only uses items
    int idx = GetHeldItem(client);
    if (g_cvUseKey.IntValue == USEKEY_E && idx != -1 && CanHoldItem(idx, client))
    {
        UseItem(client);
        return Plugin_Handled;
    }

    return Plugin_Continue;
}

// Reload / Mouse3 use keys: consume the press so it does not also reload / do its normal action.
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse)
{
    int prev = g_iPrevButtons[client];
    g_iPrevButtons[client] = buttons;

    int useKey = g_cvUseKey.IntValue;
    if (!g_cvEnabled.BoolValue || g_iItemCount == 0 || useKey == USEKEY_E || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Continue;
    }

    int mask = (useKey == USEKEY_MOUSE3) ? IN_ATTACK3 : IN_RELOAD;
    if ((buttons & mask) == 0 || GetHeldItem(client) == -1)
    {
        return Plugin_Continue;
    }

    if ((prev & mask) == 0)
    {
        UseItem(client);
    }

    buttons &= ~mask;
    return Plugin_Changed;
}

public Action Command_UseItem(int client, int args)
{
    if (g_cvEnabled.BoolValue && client > 0 && IsClientInGame(client) && IsPlayerAlive(client))
    {
        UseItem(client);
    }
    return Plugin_Handled;
}

public Action Command_DropItem(int client, int args)
{
    if (!g_cvEnabled.BoolValue || client < 1 || !IsClientInGame(client))
    {
        return Plugin_Handled;
    }

    int idx = GetHeldItem(client);
    if (idx == -1)
    {
        PrintToChat(client, "%s \x07EBEBEBYou are not holding a map item.", RLZE_CHAT_TAG);
    }
    else
    {
        DropItem(idx);
    }
    return Plugin_Handled;
}

// ========================================================================
// Upkeep: round reset, deaths, infection, disconnects
// ========================================================================

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    // The map's entities were respawned; just untag last round's holders and forget ownership
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] != 0)
        {
            RestoreHolderName(i, GetClientOfUserId(g_iItemOwner[i]));
        }
        g_iItemOwner[i] = 0;
    }
    CreateTimer(1.0, Timer_ResolveItems, _, TIMER_FLAG_NO_MAPCHANGE);
}

void DropItemsOf(int client)
{
    if (client < 1 || client > MaxClients)
    {
        return;
    }

    int uid = GetClientUserId(client);
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] == uid)
        {
            DropItem(i);
        }
    }
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    DropItemsOf(GetClientOfUserId(event.GetInt("userid")));
}

public void RLZE_OnPlayerInfected(int victim, int attacker, bool alpha)
{
    DropItemsOf(victim);
}

public void OnClientDisconnect(int client)
{
    DropItemsOf(client);
}

public Action Timer_Maintain(Handle timer)
{
    if (g_iItemCount == 0)
    {
        return Plugin_Continue;
    }

    float now = GetGameTime();
    for (int i = 0; i < g_iItemCount; i++)
    {
        if (g_iItemOwner[i] == 0)
        {
            continue;
        }

        int owner = GetClientOfUserId(g_iItemOwner[i]);
        if (owner == 0 || !CanHoldItem(i, owner))
        {
            DropItem(i);
            continue;
        }

        GetClientAbsOrigin(owner, g_vItemLastPos[i]);
        int lockState = LearnItemCooldown(i, now);

        // Own HUD channel (left side) so it never fights the bottom-of-screen boss / breakable HP hints.
        // Redrawn every ~1 s and held 2 s: the old 1.3 s hold could run out between two 0.5 s ticks.
        if (now >= g_flNextHint[owner])
        {
            g_flNextHint[owner] = now + 0.9;
            ShowItemHud(owner, i, now, lockState);
        }
    }
    return Plugin_Continue;
}

// 1 = every button of the item is locked by the map (its own cooldown / stage gate), 0 = usable,
// -1 = none of its buttons exist right now
int GetItemLockState(int idx)
{
    char names[BUF_TEXT];
    strcopy(names, sizeof(names), g_sItemButtons[idx]);
    char parts[8][BUF_MED];
    int count = ExplodeString(names, ",", parts, sizeof(parts), sizeof(parts[]));
    int found = 0;
    for (int i = 0; i < count; i++)
    {
        TrimString(parts[i]);
        if (parts[i][0] == '\0')
        {
            continue;
        }
        int button = FindItemButton(idx, parts[i]);
        if (button == -1)
        {
            continue;
        }
        found++;
        if (!HasEntProp(button, Prop_Data, "m_bLocked") || GetEntProp(button, Prop_Data, "m_bLocked") == 0)
        {
            return 0;
        }
    }
    return (found > 0) ? 1 : -1;
}

// Learns the map's own cooldown for an item: the time from use until the map unlocks its button.
// Runs every tick for every held item (not only on HUD redraws, which skip a second held item).
// Returns GetItemLockState().
int LearnItemCooldown(int i, float now)
{
    if (!g_bItemAbility[i])
    {
        return 0;
    }
    int state = GetItemLockState(i);
    bool locked = (state == 1);
    if (locked && g_flItemUsedAt[i] > 0.0)
    {
        g_bItemSawLock[i] = true;
    }
    else if (!locked && g_bItemSawLock[i])
    {
        // The map just unlocked it (or removed it): that's how long its cooldown is (kept for the map)
        if (state == 0)
        {
            g_flItemMapCooldown[i] = now - g_flItemUsedAt[i];
        }
        g_bItemSawLock[i] = false;
    }
    return state;
}

void ShowItemHud(int owner, int i, float now, int lockState)
{
    if (!g_bItemAbility[i])
    {
        SetHudTextParams(0.015, 0.42, ITEM_HUD_HOLD, 255, 220, 60, 255, 0, 0.0, 0.0, 0.0);
        ShowSyncHudText(owner, g_hItemHud, "ITEM: %s\n!drop to drop", g_sItemDisplay[i]);
        return;
    }

    bool locked = (lockState == 1);
    float remain = g_flItemReadyAt[i] - now;
    if (locked && g_flItemMapCooldown[i] > 0.0 && g_flItemUsedAt[i] > 0.0)
    {
        float mapRemain = g_flItemUsedAt[i] + g_flItemMapCooldown[i] - now;
        if (mapRemain > remain)
        {
            remain = mapRemain;
        }
    }

    if (remain > 0.0)
    {
        SetHudTextParams(0.015, 0.42, ITEM_HUD_HOLD, 255, 90, 90, 255, 0, 0.0, 0.0, 0.0);
        ShowSyncHudText(owner, g_hItemHud, "ITEM: %s\nCOOLDOWN: %ds   !drop to drop", g_sItemDisplay[i], RoundToCeil(remain));
    }
    else if (locked)
    {
        // Locked with no known time yet (first use on this map, or a stage gate)
        SetHudTextParams(0.015, 0.42, ITEM_HUD_HOLD, 255, 90, 90, 255, 0, 0.0, 0.0, 0.0);
        ShowSyncHudText(owner, g_hItemHud, "ITEM: %s\nRECHARGING...   !drop to drop", g_sItemDisplay[i]);
    }
    else if (lockState == -1 && g_flItemUsedAt[i] > 0.0)
    {
        // Used, and the map removed its button: a one-shot item (or its stage ended)
        SetHudTextParams(0.015, 0.42, ITEM_HUD_HOLD, 160, 160, 160, 255, 0, 0.0, 0.0, 0.0);
        ShowSyncHudText(owner, g_hItemHud, "ITEM: %s\nUSED   !drop to drop", g_sItemDisplay[i]);
    }
    else
    {
        char keyName[BUF_SMALL];
        GetUseKeyName(keyName, sizeof(keyName));
        SetHudTextParams(0.015, 0.42, ITEM_HUD_HOLD, 255, 220, 60, 255, 0, 0.0, 0.0, 0.0);
        ShowSyncHudText(owner, g_hItemHud, "ITEM: %s\n[%s] READY   !drop to drop", g_sItemDisplay[i], keyName);
    }
}

// TF2's built-in "Drop Item" key (default L) sends the console command "dropitem"; use it to drop a held map item
public Action Listener_DropItem(int client, const char[] command, int argc)
{
    if (!g_cvEnabled.BoolValue || client < 1 || client > MaxClients || !IsClientInGame(client))
    {
        return Plugin_Continue;
    }

    int idx = GetHeldItem(client);
    if (idx == -1)
    {
        return Plugin_Continue;
    }

    DropItem(idx);  // announces the drop to everyone, the dropper included
    return Plugin_Handled;
}
