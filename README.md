# Voice Limiter

[![Release](https://img.shields.io/github/v/release/Ayrton09/VoiceLimiter?label=release&color=blue)](https://github.com/Ayrton09/VoiceLimiter/releases/latest)
![SourceMod](https://img.shields.io/badge/SourceMod-1.11%2B-orange)
![Game](https://img.shields.io/badge/game-CS%3AS-lightgrey)
![Dependencies](https://img.shields.io/badge/dependencies-none-brightgreen)
[![License](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

**[Download the latest release](https://github.com/Ayrton09/VoiceLimiter/releases/latest)** · [Installation](#installation) · [ConVars](#convars) · [Commands](#commands) · [Migrating](#migrating-from-the-old-plugins)

SourceMod plugin for voice chat that does two things:

- **Speaker limit:** limits how many players can talk at the same time. When
  the limit is reached, the next player who starts talking is muted for a
  moment and gets a hint message.
- **Flood protection:** mutes, kicks or bans players who send voice packets
  faster than any real voice chat does, which is used to crash servers.

It replaces two older plugins:

- [SM Voice Amount](https://forums.alliedmods.net/showthread.php?p=1843648)
  by Franc1sco. Voice Limiter is based on it and keeps its GPLv3 license.
- [Voice Data Crash Fix](https://github.com/Franc1sco/VoiceData_CrashFix)
  by Ember, V1sual and Franc1sco. The flood protection is inspired by it, but
  it is a new implementation and uses no code from it.

Tested on Counter-Strike: Source with SourceMod 1.12.

## Requirements

- SourceMod 1.11 or newer (uses the built-in `OnClientSpeaking` /
  `OnClientSpeakingEnd` forwards).
- No other plugins or extensions. VoiceAnnounceEX is **not** needed.
- `basecomm` (ships with SourceMod) is optional: when loaded, players muted by
  an admin stay muted after a block ends.

## Installation

- `plugins/voice_limiter.smx` → `addons/sourcemod/plugins/`
- `translations/voice_limiter.phrases.txt` → `addons/sourcemod/translations/`

The config file `cfg/sourcemod/voice_limiter.cfg` is created on first load.

## ConVars

| ConVar | Default | Description |
|---|---|---|
| `sm_voicelimit_max` | `7` | How many players can talk at the same time. |
| `sm_voicelimit_blocktime` | `1.0` | Seconds a blocked player stays muted (0.1 - 60). |
| `sm_voicelimit_adminflag` | empty | Admin flag(s) never blocked by the speaker limit, e.g. `b`. Empty = nobody is immune, unless the override below is set. |
| `sm_voicelimit_flood_max` | `92` | More voice packets than this in any one second counts as a flood (max `256`). `0` = flood protection off. |
| `sm_voicelimit_flood_action` | `1` | `0` = mute until they leave, `1` = kick, `2` = ban. |
| `sm_voicelimit_flood_bantime` | `0` | Ban length in minutes for action `2`. `0` = permanent. |

Immunity to the speaker limit can also be given with the admin override
`sm_voicelimit_immunity`:

- With `sm_voicelimit_adminflag` set, the override changes which flag is
  needed, and works in `admin_overrides.cfg` and in group overrides.
- With `sm_voicelimit_adminflag` empty, only a global override in
  `admin_overrides.cfg` grants immunity, e.g. `"sm_voicelimit_immunity" "b"`.

Flood protection applies to everyone, admins included.

## Commands

- `sm_voicerate` (admin flag `b`): shows each player's voice packets in the
  last second ("now") and the highest value since they joined the current map
  ("peak"). It is the same count flood protection uses: a player is punished
  when "now" goes above `sm_voicelimit_flood_max`. `sm_voicerate reset` clears
  the peaks.

Use it to pick `sm_voicelimit_flood_max`: have people talk normally, look at
the peaks and leave a wide margin above them. The rate of normal voice chat
depends on the server tickrate and the client's network rates, so servers
running at a high tickrate (100, 128) may need a higher limit than the default.

## Behaviour

Speaker limit:

- The limit is checked when a player **starts** talking. Players already
  talking are never cut off; the one who would go over the limit is blocked.
- Players muted by an admin or another plugin do not count, even if they are
  muted while talking. If they are unmuted while talking, the limit is checked
  again at that moment.
- Only the mute bit of the listening flags is changed, so `VOICE_TEAM`,
  `VOICE_LISTENALL` and similar flags set by other plugins are kept.
- If something unmutes a blocked player early (basecomm does on spawn, death
  and `sv_alltalk` changes), the block is put back while it lasts.
- If the translation file is missing, built-in English messages are used and
  an error is logged; blocks and kicks keep working.
- `VOICE_MUTED` is a single bit shared by every plugin. If a plugin other than
  basecomm mutes a player during their block (1 second by default), the end of
  the block removes that mute too.

Flood protection:

- Packets are counted over the last second (a sliding window), so a flood
  cannot slip through by splitting its packets across two seconds.
- Each flooder is punished and logged **once**. Later packets from them are
  ignored, so a flood cannot become a flood of log writes or kicks.
- Log file: `addons/sourcemod/logs/voice_limiter.log`.
- A ban needs a validated SteamID; without one, or if the ban fails, the
  player is kicked instead. The log shows what actually happened.
- With action `0`, the mute lasts until the player leaves, map changes
  included, and comes back if something else removes it. It is forgotten when
  the player disconnects.

## Migrating from the old plugins

Remove `voice_amount.smx`, `voicedata_crashfix.smx`, `voiceannounce_ex.smx`
and `gamedata/voiceannounce_ex.games.txt`. The ConVars were renamed:

| Old | New |
|---|---|
| `sm_voiceamount_number` | `sm_voicelimit_max` |
| `sm_voiceamount_mutetime` | `sm_voicelimit_blocktime` |
| `sm_voiceamount_adminflag` (`0` = off) | `sm_voicelimit_adminflag` (empty = off) |
| override `sm_voiceamount_override` | override `sm_voicelimit_immunity` |
| `sm_voicedatacrashfix_count` | `sm_voicelimit_flood_max` |
| `sm_voicedatacrashfix_punishment` | `sm_voicelimit_flood_action` (same values) |

## License

GPLv3. See [LICENSE](LICENSE).
