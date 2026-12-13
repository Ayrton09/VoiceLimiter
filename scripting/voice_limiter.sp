/*  Voice Limiter
 *
 *  - Limits how many players can use voice chat at the same time, so the
 *    server does not lag when everyone talks at once.
 *  - Punishes players who flood the server with voice packets to crash it.
 *
 *  Based on "SM Voice Amount" by Francisco 'Franc1sco' Garcia
 *  (https://forums.alliedmods.net/showthread.php?p=1843648).
 *  The flood protection is inspired by "Voice Data Crash Fix" by Ember,
 *  V1sual & Franc1sco Franug (https://github.com/Franc1sco/VoiceData_CrashFix);
 *  it is a new implementation and uses no code from it.
 *
 *  Copyright (C) 2017-2020 Francisco 'Franc1sco' Garcia
 *  Copyright (C) 2026 Ayrton09
 *
 * This program is free software: you can redistribute it and/or modify it
 * under the terms of the GNU General Public License as published by the Free
 * Software Foundation, either version 3 of the License, or (at your option)
 * any later version.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along with
 * this program. If not, see http://www.gnu.org/licenses/.
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#undef REQUIRE_PLUGIN
#include <basecomm>

#define PLUGIN_VERSION "1.0.1"
#define LOG_FILE       "logs/voice_limiter.log"

// A speaker with no voice packet for this long no longer counts, even if
// OnClientSpeakingEnd was missed (map change, reload...). SourceMod fires
// OnClientSpeakingEnd about 0.3 s after the last packet.
#define SPEAKER_TIMEOUT 0.5

// Highest allowed sm_voicelimit_flood_max.
#define FLOOD_MAX_LIMIT 256

// Size of the per-client queue of recent packet times: one more than the
// highest limit, so "more than the limit" can always be seen.
#define PACKET_QUEUE (FLOOD_MAX_LIMIT + 1)

#define PHRASE_BLOCKED   "Voice Blocked"
#define PHRASE_FLOODKICK "Voice Flood Kick"

enum VoiceState
{
	Voice_Idle = 0,  // not speaking: the next packet starts a new speech
	Voice_Talking,   // speaking and counted against the limit
	Voice_Ignored,   // speaking while muted by something else: not counted
	Voice_Blocked    // muted by this plugin until the timer runs out
};

enum
{
	Flood_Mute = 0,
	Flood_Kick,
	Flood_Ban
};

ConVar g_cvMax;
ConVar g_cvBlockTime;
ConVar g_cvAdmFlag;
ConVar g_cvFloodMax;
ConVar g_cvFloodAction;
ConVar g_cvFloodBanTime;

int   g_iMax;
float g_fBlockTime;
int   g_iAdmFlag;
int   g_iFloodMax;
int   g_iFloodAction;
int   g_iFloodBanTime;
bool  g_bBaseComm;

// Speaker limit
VoiceState g_State[MAXPLAYERS + 1];
float      g_fLastVoice[MAXPLAYERS + 1];
Handle     g_hUnblock[MAXPLAYERS + 1];

// Voice packets received in the last second, per client. The same count
// drives flood protection and sm_voicerate, so what an admin sees is exactly
// what triggers a flood.
float g_fPacketTime[MAXPLAYERS + 1][PACKET_QUEUE]; // ring queue of packet times
int   g_iQueueHead[MAXPLAYERS + 1];                // next slot to write
int   g_iQueueCount[MAXPLAYERS + 1];               // packets in the last second
int   g_iPeak[MAXPLAYERS + 1];                     // highest count this map / since reset

bool  g_bFlooded[MAXPLAYERS + 1];
int   g_iFloodUser[MAXPLAYERS + 1]; // userid of the flooder: survives map changes, cleared on disconnect

public Plugin myinfo =
{
	name = "Voice Limiter",
	author = "Ayrton09 (based on SM Voice Amount by Franc1sco)",
	description = "Limits simultaneous voice chat and stops voice data floods",
	version = PLUGIN_VERSION,
	url = "https://github.com/Ayrton09/VoiceLimiter"
};

public void OnPluginStart()
{
	LoadTranslations("voice_limiter.phrases");
	if (!TranslationPhraseExists(PHRASE_BLOCKED) || !TranslationPhraseExists(PHRASE_FLOODKICK))
		LogError("translations/voice_limiter.phrases.txt is missing or incomplete: using built-in English messages.");

	g_cvMax         = CreateConVar("sm_voicelimit_max", "7", "How many players can talk at the same time.", _, true, 1.0);
	g_cvBlockTime    = CreateConVar("sm_voicelimit_blocktime", "1.0", "Seconds a blocked player stays muted.", _, true, 0.1, true, 60.0);
	g_cvAdmFlag      = CreateConVar("sm_voicelimit_adminflag", "", "Admin flag(s) never blocked by the speaker limit (e.g. \"b\"). Empty = nobody is immune, unless the \"sm_voicelimit_immunity\" override is set. Flood protection applies to everyone.");
	g_cvFloodMax     = CreateConVar("sm_voicelimit_flood_max", "92", "Voice packets in any one second that count as a flood (max 256). 0 = flood protection off. Use sm_voicerate to see real values.", _, true, 0.0, true, float(FLOOD_MAX_LIMIT));
	g_cvFloodAction  = CreateConVar("sm_voicelimit_flood_action", "1", "What to do with a flooder: 0 = mute until they leave, 1 = kick, 2 = ban.", _, true, 0.0, true, 2.0);
	g_cvFloodBanTime = CreateConVar("sm_voicelimit_flood_bantime", "0", "Ban length in minutes when sm_voicelimit_flood_action is 2. 0 = permanent.", _, true, 0.0);
	CreateConVar("sm_voicelimit_version", PLUGIN_VERSION, "Voice Limiter version", FCVAR_NOTIFY | FCVAR_DONTRECORD);

	g_cvMax.AddChangeHook(OnCVarChange);
	g_cvBlockTime.AddChangeHook(OnCVarChange);
	g_cvAdmFlag.AddChangeHook(OnCVarChange);
	g_cvFloodMax.AddChangeHook(OnCVarChange);
	g_cvFloodAction.AddChangeHook(OnCVarChange);
	g_cvFloodBanTime.AddChangeHook(OnCVarChange);

	RegAdminCmd("sm_voicerate", Cmd_VoiceRate, ADMFLAG_GENERIC, "Shows voice packets per second for each player. \"sm_voicerate reset\" clears the peaks.");

	// Fires only when a player really leaves, not on map changes.
	HookEvent("player_disconnect", Event_PlayerDisconnect);

	AutoExecConfig(true, "voice_limiter");
	GetCVars();
}

public void OnAllPluginsLoaded()
{
	g_bBaseComm = LibraryExists("basecomm");
}

public void OnLibraryAdded(const char[] name)
{
	if (StrEqual(name, "basecomm"))
		g_bBaseComm = true;
}

public void OnLibraryRemoved(const char[] name)
{
	if (StrEqual(name, "basecomm"))
		g_bBaseComm = false;
}

public void OnCVarChange(ConVar convar, const char[] oldValue, const char[] newValue)
{
	GetCVars();
}

public void OnConfigsExecuted()
{
	GetCVars();
}

void GetCVars()
{
	g_iMax          = g_cvMax.IntValue;
	g_fBlockTime    = g_cvBlockTime.FloatValue;
	g_iFloodMax     = g_cvFloodMax.IntValue;
	g_iFloodAction  = g_cvFloodAction.IntValue;
	g_iFloodBanTime = g_cvFloodBanTime.IntValue;

	char flags[32];
	g_cvAdmFlag.GetString(flags, sizeof(flags));
	TrimString(flags);
	g_iAdmFlag = (flags[0] == '\0' || StrEqual(flags, "0")) ? 0 : ReadFlagString(flags);
}

public void OnClientPutInServer(int client)
{
	ResetClient(client);

	// Same player after a map change: keep the flood mute.
	g_bFlooded[client] = (g_iFloodUser[client] != 0 && g_iFloodUser[client] == GetClientUserId(client));
	if (g_bFlooded[client])
		AddMute(client);
}

public void OnClientDisconnect(int client)
{
	ResetClient(client);
	g_bFlooded[client] = false;
}

public void Event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast)
{
	// The flooder really left: forget them, so the mark can never carry over
	// to anyone else in that slot.
	int userid = event.GetInt("userid");
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_iFloodUser[i] == userid)
			g_iFloodUser[i] = 0;
	}
}

void ResetClient(int client)
{
	// A map change can catch a client mid-block: lift our mute so it does
	// not outlive the timer that would have removed it.
	if (g_State[client] == Voice_Blocked && !g_bFlooded[client] && IsClientInGame(client))
		Unblock(client);

	g_State[client] = Voice_Idle;
	g_fLastVoice[client] = 0.0;
	delete g_hUnblock[client];

	g_iQueueHead[client] = 0;
	g_iQueueCount[client] = 0;
	g_iPeak[client] = 0;
}

public void OnPluginEnd()
{
	// Do not leave anyone muted by the speaker limit if the plugin is
	// unloaded mid-block. Flooders stay muted.
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_State[i] == Voice_Blocked && !g_bFlooded[i] && IsClientInGame(i))
			Unblock(i);
	}
}

// Fires on every voice packet the client sends, muted or not.
public void OnClientSpeaking(int client)
{
	// A last voice packet can arrive while the client is disconnecting;
	// listening-flag natives throw on clients that are not in game.
	if (!IsClientInGame(client))
		return;

	float now = GetEngineTime();

	if (g_bFlooded[client])
	{
		AddMute(client); // basecomm unmutes on spawn/death; keep it on
		return;
	}

	int rate = RecordPacket(client, now);
	if (g_iFloodMax > 0 && rate > g_iFloodMax)
	{
		PunishFlood(client, rate);
		return;
	}

	if (g_State[client] == Voice_Blocked)
	{
		// basecomm and others rewrite the listening flags on spawn, death and
		// sv_alltalk changes; put the mute back while the block lasts.
		AddMute(client);
		return;
	}

	// A long gap means OnClientSpeakingEnd was missed: this is a new speech.
	if (now - g_fLastVoice[client] >= SPEAKER_TIMEOUT)
		g_State[client] = Voice_Idle;

	g_fLastVoice[client] = now;

	// Follow mutes and unmutes made by admins or other plugins mid-speech.
	bool muted = (GetClientListeningFlags(client) & VOICE_MUTED) != 0;
	switch (g_State[client])
	{
		case Voice_Talking:
		{
			if (muted)
				g_State[client] = Voice_Ignored; // muted mid-speech: free the slot
			return;
		}
		case Voice_Ignored:
		{
			if (muted)
				return;
			g_State[client] = Voice_Idle; // unmuted mid-speech: check the limit now
		}
	}

	if (muted)
	{
		g_State[client] = Voice_Ignored;
		return;
	}

	if (CountSpeakers(now) >= g_iMax && !IsImmune(client))
		Block(client);
	else
		g_State[client] = Voice_Talking;
}

public void OnClientSpeakingEnd(int client)
{
	if (g_State[client] != Voice_Blocked)
		g_State[client] = Voice_Idle;
}

void AddMute(int client)
{
	int flags = GetClientListeningFlags(client);
	if (!(flags & VOICE_MUTED))
		SetClientListeningFlags(client, flags | VOICE_MUTED);
}

// Translated message for the client, or the English fallback when the
// translation file is missing, so a bad install cannot break a block or a kick.
void GetMessage(int client, const char[] phrase, const char[] fallback, char[] buffer, int maxlength)
{
	if (TranslationPhraseExists(phrase))
		FormatEx(buffer, maxlength, "%T", phrase, client);
	else
		strcopy(buffer, maxlength, fallback);
}

/* ---------------------------------------------------------------------------
 * Speaker limit
 * ------------------------------------------------------------------------- */

int CountSpeakers(float now)
{
	int count = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (g_State[i] == Voice_Talking && now - g_fLastVoice[i] < SPEAKER_TIMEOUT)
			count++;
	}
	return count;
}

bool IsImmune(int client)
{
	// With no admin flag, only a configured override grants immunity.
	// (Passing 0 flags to CheckCommandAccess would grant it to everyone.)
	int overrideFlags;
	if (g_iAdmFlag == 0 && !GetCommandOverride("sm_voicelimit_immunity", Override_Command, overrideFlags))
		return false;

	// When the override exists, CheckCommandAccess uses its flags instead.
	return CheckCommandAccess(client, "sm_voicelimit_immunity", g_iAdmFlag != 0 ? g_iAdmFlag : ADMFLAG_ROOT, true);
}

void Block(int client)
{
	// Timer first: without it the mute would never be lifted, so do not
	// block at all if it cannot be created. Nothing after this point can
	// leave the client muted.
	delete g_hUnblock[client];
	g_hUnblock[client] = CreateTimer(g_fBlockTime, Timer_Unblock, GetClientUserId(client));
	if (g_hUnblock[client] == null)
	{
		LogError("Could not create the unblock timer: %N was not blocked.", client);
		g_State[client] = Voice_Talking;
		return;
	}

	g_State[client] = Voice_Blocked;
	AddMute(client);

	char message[192];
	GetMessage(client, PHRASE_BLOCKED, "Your voice was blocked\nToo many people are talking, wait a moment", message, sizeof(message));
	PrintHintText(client, "%s", message);
}

void Unblock(int client)
{
	// Back to Idle: if the client is still holding the key, the next packet
	// is checked as a new speech.
	g_State[client] = Voice_Idle;

	// Leave the mute in place if an admin muted the client in the meantime.
	if (g_bBaseComm && BaseComm_IsClientMuted(client))
		return;

	SetClientListeningFlags(client, GetClientListeningFlags(client) & ~VOICE_MUTED);
}

public Action Timer_Unblock(Handle timer, int userid)
{
	int client = GetClientOfUserId(userid);
	if (client)
	{
		g_hUnblock[client] = null;
		if (!g_bFlooded[client] && IsClientInGame(client))
			Unblock(client);
	}
	return Plugin_Stop;
}

/* ---------------------------------------------------------------------------
 * Flood protection
 * ------------------------------------------------------------------------- */

// Drops packets older than one second from the client's queue and returns
// how many are left: the client's voice packets in the last second.
int PacketsInLastSecond(int client, float now)
{
	while (g_iQueueCount[client] > 0)
	{
		int oldest = (g_iQueueHead[client] - g_iQueueCount[client] + PACKET_QUEUE) % PACKET_QUEUE;
		if (now - g_fPacketTime[client][oldest] < 1.0)
			break;
		g_iQueueCount[client]--;
	}
	return g_iQueueCount[client];
}

// Records a voice packet and returns the packets in the last second,
// this one included. When the queue is full the oldest entry is overwritten,
// so the count stays above any allowed limit.
int RecordPacket(int client, float now)
{
	PacketsInLastSecond(client, now);

	g_fPacketTime[client][g_iQueueHead[client]] = now;
	g_iQueueHead[client] = (g_iQueueHead[client] + 1) % PACKET_QUEUE;
	if (g_iQueueCount[client] < PACKET_QUEUE)
		g_iQueueCount[client]++;

	int rate = g_iQueueCount[client];
	if (rate > g_iPeak[client])
		g_iPeak[client] = rate;
	return rate;
}

// Runs once per flooder: every later packet returns early in OnClientSpeaking,
// so a flood cannot turn into a flood of log writes or kicks.
void PunishFlood(int client, int rate)
{
	g_bFlooded[client] = true;
	g_iFloodUser[client] = GetClientUserId(client);

	// Out of the speaker limit: no slot taken, no pending unblock.
	g_State[client] = Voice_Idle;
	delete g_hUnblock[client];
	AddMute(client);

	char name[MAX_NAME_LENGTH], auth[64], ip[32], reason[128];
	GetClientName(client, name, sizeof(name));
	bool validated = GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth));
	if (!validated && !GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth), false))
		strcopy(auth, sizeof(auth), "unknown");
	GetClientIP(client, ip, sizeof(ip));
	GetMessage(client, PHRASE_FLOODKICK, "Voice data overflow detected", reason, sizeof(reason));

	int action = g_iFloodAction;
	// A ban needs a validated SteamID; without one, kick instead.
	if (action == Flood_Ban && (!validated || IsFakeClient(client)))
		action = Flood_Kick;

	char result[48];
	switch (action)
	{
		case Flood_Mute:
		{
			strcopy(result, sizeof(result), "muted");
		}
		case Flood_Kick:
		{
			if (!IsClientInKickQueue(client))
				KickClient(client, "%s", reason);
			strcopy(result, sizeof(result), "kicked");
		}
		case Flood_Ban:
		{
			if (BanClient(client, g_iFloodBanTime, BANFLAG_AUTO, "Voice data flood", reason, "sm_voicelimit"))
			{
				strcopy(result, sizeof(result), "banned");
			}
			else
			{
				if (!IsClientInKickQueue(client))
					KickClient(client, "%s", reason);
				strcopy(result, sizeof(result), "kicked (the ban failed)");
			}
		}
	}

	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), LOG_FILE);
	LogToFileEx(path, "\"%s\" (%s%s, IP: %s) was %s for voice data flood: %d packets in one second (limit %d)",
		name, auth, validated ? "" : " not validated", ip, result, rate, g_iFloodMax);
}

/* ---------------------------------------------------------------------------
 * sm_voicerate
 * ------------------------------------------------------------------------- */

public Action Cmd_VoiceRate(int client, int args)
{
	char arg[16];
	if (args > 0)
		GetCmdArg(1, arg, sizeof(arg));

	if (StrEqual(arg, "reset", false))
	{
		// Only the peaks: the live count is also what flood protection uses.
		for (int i = 1; i <= MaxClients; i++)
			g_iPeak[i] = 0;
		ReplyToCommand(client, "[Voice Limiter] Peaks cleared.");
		return Plugin_Handled;
	}

	float now = GetEngineTime();
	ReplyToCommand(client, "[Voice Limiter] Voice packets per second (flood limit: %d%s)",
		g_iFloodMax, g_iFloodMax > 0 ? "" : ", off");

	int shown = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i))
			continue;

		int current = PacketsInLastSecond(i, now);
		if (current == 0 && g_iPeak[i] == 0 && !g_bFlooded[i])
			continue;

		ReplyToCommand(client, "  %N: now %d, peak %d%s", i, current, g_iPeak[i], g_bFlooded[i] ? " [FLOOD]" : "");
		shown++;
	}

	if (shown == 0)
		ReplyToCommand(client, "  Nobody has used voice chat since the map started or the last reset.");
	return Plugin_Handled;
}
