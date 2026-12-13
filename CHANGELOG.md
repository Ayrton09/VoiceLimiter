# Changelog

## 1.0.1

- Fixed: a missing translation file could leave a blocked player muted until
  the map changed. The unblock timer is now created before the hint message,
  and built-in English messages are used (with an error in the log) when the
  translation file is missing.
- Fixed: a player muted by an admin or another plugin while talking kept a
  speaker slot, and a player unmuted while talking skipped the limit. The mute
  state is now followed on every voice packet.
- Fixed: the `sm_voicelimit_immunity` override did nothing when
  `sm_voicelimit_adminflag` was empty. A global override now grants immunity
  on its own.
- Flood protection counts the packets of the last second (a sliding window)
  instead of fixed windows, so a flood can no longer be split across two
  windows. `sm_voicelimit_flood_max` now has a maximum of 256.
- `sm_voicerate` uses that same count, so its numbers match what triggers a
  flood. Before, it could show a peak below the limit for a player who was
  then punished. The flood log now shows the real packet count.
- If a ban fails, the flooder is kicked instead, and the log shows what
  actually happened instead of always saying "banned".
- `sm_voicerate` lists anyone talking right now even after a reset, and no
  longer claims nobody used voice chat on the map after a reset. The README
  now says the statistics restart on each map.
- A block is skipped (with an error in the log) if its unblock timer cannot be
  created, so a player can never stay muted without a timer to lift it.
- The flood mark is cleared when a player really disconnects, so it can never
  carry over to someone else in the same slot.

## 1.0.0

First release. Replaces SM Voice Amount and Voice Data Crash Fix with a single
plugin that needs nothing beyond SourceMod 1.11+.

- Speaker limit: at most `sm_voicelimit_max` players can talk at once; the
  next one who starts talking is muted for `sm_voicelimit_blocktime` seconds.
- Flood protection: players who send more than `sm_voicelimit_flood_max`
  voice packets per second are muted, kicked or banned
  (`sm_voicelimit_flood_action`), and logged once to
  `logs/voice_limiter.log`.
- `sm_voicerate` admin command to see voice packets per second per player.
- Uses SourceMod's built-in `OnClientSpeaking` / `OnClientSpeakingEnd`
  forwards: no VoiceAnnounceEX, DHooks or gamedata.
- Only the mute bit of the listening flags is changed; other flags are kept.
- A block or flood mute removed by basecomm or another plugin is put back.
- basecomm is optional.
