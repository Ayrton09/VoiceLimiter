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

#define PLUGIN_VERSION "1.0.0"
#define LOG_FILE       "logs/voice_limiter.log"

// A speaker with no voice packet for this long no longer counts, even if
// OnClientSpeakingEnd was missed (map change, reload...). SourceMod fires
// OnClientSpeakingEnd about 0.3 s after the last packet.
#define SPEAKER_TIMEOUT 0.5

enum VoiceState
{
	Voice_Idle = 0,  // not speaking: the next packet starts a new speech
	Voice_Talking,   // speaking and counted against the limit
	Voice_Ignored,   // speaking while already muted by something else: not counted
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

// Flood protection
float g_fWindowStart[MAXPLAYERS + 1];
int   g_iPackets[MAXPLAYERS + 1];
int   g_iPeak[MAXPLAYERS + 1];
bool  g_bFlooded[MAXPLAYERS + 1];
int   g_iFloodUser[MAXPLAYERS + 1]; // userid of the flooder, survives map changes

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

	g_cvMax          = CreateConVar("sm_voicelimit_max", "7", "How many players can talk at the same time.", _, true, 1.0);
	g_cvBlockTime    = CreateConVar("sm_voicelimit_blocktime", "1.0", "Seconds a blocked player stays muted.", _, true, 0.1, true, 60.0);
	g_cvAdmFlag      = CreateConVar("sm_voicelimit_adminflag", "", "Admin flag(s) never blocked by the speaker limit (e.g. \"b\"). Empty = nobody is immune. Can be overridden with \"sm_voicelimit_immunity\". Flood protection applies to everyone.");
	g_cvFloodMax     = CreateConVar("sm_voicelimit_flood_max", "92", "Voice packets per second that count as a flood. 0 = flood protection off. Use sm_voicerate to see real values.", _, true, 0.0);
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

void ResetClient(int client)
{
	// A map change can catch a client mid-block: lift our mute so it does
	// not outlive the timer that would have removed it.
	if (g_State[client] == Voice_Blocked && !g_bFlooded[client] && IsClientInGame(client))
		Unblock(client);

	g_State[client] = Voice_Idle;
	g_fLastVoice[client] = 0.0;
	delete g_hUnblock[client];

	g_fWindowStart[client] = 0.0;
	g_iPackets[client] = 0;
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

	// Packets per second, in one-second windows per client.
	if (now - g_fWindowStart[client] >= 1.0)
	{
		g_fWindowStart[client] = now;
		g_iPackets[client] = 0;
	}
	if (++g_iPackets[client] > g_iPeak[client])
		g_iPeak[client] = g_iPackets[client];

	if (g_iFloodMax > 0 && g_iPackets[client] > g_iFloodMax)
	{
		PunishFlood(client);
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

	if (g_State[client] != Voice_Idle)
		return; // already checked at the start of this speech

	if (GetClientListeningFlags(client) & VOICE_MUTED)
	{
		g_State[client] = Voice_Ignored; // muted by an admin or another plugin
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
	return g_iAdmFlag != 0 && CheckCommandAccess(client, "sm_voicelimit_immunity", g_iAdmFlag, true);
}

void Block(int client)
{
	g_State[client] = Voice_Blocked;
	AddMute(client);
	PrintHintText(client, "%t", "Voice Blocked");

	delete g_hUnblock[client];
	g_hUnblock[client] = CreateTimer(g_fBlockTime, Timer_Unblock, GetClientUserId(client));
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

// Runs once per flooder: every later packet returns early in OnClientSpeaking,
// so a flood cannot turn into a flood of log writes or kicks.
void PunishFlood(int client)
{
	g_bFlooded[client] = true;
	g_iFloodUser[client] = GetClientUserId(client);

	// Out of the speaker limit: no slot taken, no pending unblock.
	g_State[client] = Voice_Idle;
	delete g_hUnblock[client];
	AddMute(client);

	char auth[64], ip[32];
	bool validated = GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth));
	if (!validated && !GetClientAuthId(client, AuthId_Steam2, auth, sizeof(auth), false))
		strcopy(auth, sizeof(auth), "unknown");
	GetClientIP(client, ip, sizeof(ip));

	int action = g_iFloodAction;
	// A ban needs a validated SteamID; without one, kick instead.
	if (action == Flood_Ban && (!validated || IsFakeClient(client)))
		action = Flood_Kick;

	static const char actionName[][] = { "muted", "kicked", "banned" };
	char path[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, path, sizeof(path), LOG_FILE);
	LogToFileEx(path, "\"%N\" (%s%s, IP: %s) was %s for voice data flood: %d packets in under a second (limit %d)",
		client, auth, validated ? "" : " not validated", ip, actionName[action],
		g_iPackets[client], g_iFloodMax);

	char reason[128];
	FormatEx(reason, sizeof(reason), "%T", "Voice Flood Kick", client);

	switch (action)
	{
		case Flood_Kick:
		{
			if (!IsClientInKickQueue(client))
				KickClient(client, "%s", reason);
		}
		case Flood_Ban:
		{
			BanClient(client, g_iFloodBanTime, BANFLAG_AUTO, "Voice data flood", reason, "sm_voicelimit");
		}
	}
}

public Action Cmd_VoiceRate(int client, int args)
{
	char arg[16];
	if (args > 0)
		GetCmdArg(1, arg, sizeof(arg));

	if (StrEqual(arg, "reset", false))
	{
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
		if (!IsClientInGame(i) || (g_iPeak[i] == 0 && !g_bFlooded[i]))
			continue;

		int current = (now - g_fWindowStart[i] < 1.0) ? g_iPackets[i] : 0;
		ReplyToCommand(client, "  %N: now %d, peak %d%s", i, current, g_iPeak[i], g_bFlooded[i] ? " [FLOOD]" : "");
		shown++;
	}

	if (shown == 0)
		ReplyToCommand(client, "  Nobody has used voice chat since connecting.");
	return Plugin_Handled;
}
