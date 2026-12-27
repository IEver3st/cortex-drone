# Changelog

## 1.3.0 (2026-12-26)

### Fixed
- Startup now detects missing `ox_inventory` item definitions and warns in the server console. Launch notices distinguish an item not set up on the server from one missing from your inventory. The README guide now covers setup with the exact item names (`drone`, `drone_police`, `drone_fpv`).
- Restarting the script removes roof drones, docks, tablets and drones in flight, and gives the camera back.
- Added `install/qb_items.lua` for QBCore's own inventory.

## 1.2.0 (2026-12-16)

### Fixed
- The free license covers both Cortex Drone and Cortex Drone Assets on servers you own or administer, including commercial servers. The GitHub download requires no Tebex claim.

## 1.1.0 (2026-12-16)

### Action required
- Requires `cortex-lib` 4.6.0 or newer and OneSync.
- The download now holds two folders, `cortex-drone` and `cortex-drone-assets`. Put both in your resources and ensure `cortex-lib`, then `cortex-drone-assets`, then `cortex-drone`.

### Added
- Drone carrier vehicles (`Config.carriers`), pre-configured for the GSD Drone Tahoe (`GSD25DroneTahoe`, vehicle sold separately) and customizable for other vehicles: launch from a roof pad, reconnect, land back onto an animated roof dock, recharge on the pad, respawn after configurable cooldowns, and stream the live drone feed to a rear command monitor.
- A roof dock that opens for launch and landing. A drone back within 12 m of its dock shows a LAND prompt; hold E (D-pad left on a pad) to set it down.
- `Config.flight.deployCooldownSeconds`: an optional per-player cooldown after a handheld flight ends.

### Changed
- Reduced client frame cost with delta-encoded HUD telemetry updates, cached carrier bone lookups, lighter remote rotor/background loops, and fewer native calls per frame while hovering and gliding. Handling, camera and server checks are unchanged.
- Updated translations across all 8 non-English locales (`de`, `es`, `fr`, `it`, `nl`, `pl`, `pt-BR`, `tr`).
- The settings help text explains each option more fully.

### Fixed
- Restarting `cortex-drone` on a live server no longer crashes players. The drone, pack, battery and dock models and the drone's vehicle data moved to `cortex-drone-assets`, which stays loaded through a restart.
- Restarting `cortex-drone` no longer stops Cortex Drone Races and leaves it stopped.
- The edges of the flight display text are no longer clipped.

## 1.0.0 (2026-11-01)

### Added
- First public release.
- Camera, Police and FPV drones you toss up from your inventory and fly through a stabilised gimbal camera.
- Cine, Normal and Sport flight modes, plus Acro on every drone in two styles: Glide and Manual.
- Cinematic mode with automatic Track, Follow, Orbit, Dronie, Rocket and Helix shots, and Film me.
- Police tools: night and thermal vision, 16x zoom, target lock and follow, plate and ID lookup, and a taser.
- Per-drone batteries that drain and recharge, and battery swaps by hand.
- Signal range, return-to-home, no-fly zones and obstacle sensing.
- Standalone, Qbox or qb-core, with ox_inventory support.
