# Changelog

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
