# Cortex Drone Assets

The models and vehicle data for Cortex Drone: the drone (`rcmavic`), its backpack (`cxdrone_pack`) and battery (`cxdrone_battery`), the drone's `vehicles.meta`, `handling.meta` and `carvariations.meta`, and the PolaWing Nest and Perch docks (`cxdrone_dock*`, `cxdrone_perch*`).

## Install

1. Put `cortex-drone-assets` beside `cortex-drone` in your resources folder. Keep the folder name exactly `cortex-drone-assets`.
2. You do not need to ensure it yourself: `cortex-drone` lists it as a dependency, so the server starts it first.

It is a separate resource so that restarting `cortex-drone` never unloads the drone model or its vehicle data while a drone, pack or dock is in the world. Restart this resource only when no drone, pack or dock is out, and have players reconnect afterwards.

Version 1.1.0. Licensed with Cortex Drone; see `LICENSE`.
