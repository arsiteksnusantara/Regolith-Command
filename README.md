# Regolith Command: Sol Operations

A tactical, real-time planetary rover exploration and survival simulator built for Win32 in Free Pascal / Lazarus. Step into the role of Mission Operations Director and command the **RC-6X Pathfinder** across five increasingly hostile planetary sectors under realistic signal latency, energy budgets, and cryogenic nights.

<img width="817" height="428" alt="image" src="https://github.com/user-attachments/assets/b5117383-cc78-4032-acb5-505adc34516f" />


## Key Features

* **Delayed RF Command Pipeline:** Plot multi-waypoint routes and subsystem directives as drafts, uplink them through simulated RF latency (3s–18s), and monitor execution via a live command queue.
* **Deterministic Terrain & Mobility:** Procedurally generated `2048×2048` heightfields (1m/px) with 4-corner chassis footprint probing, surface rolling resistance (Bedrock, Regolith, Loose Sand), quadratic sand slip, and rollover physics.
* **Power, Solar & Thermal Simulation:** Manage a 24.6-hour planetary Sol cycle, dynamic terrain shadows, solar dust accumulation/shedding, battery deep-discharge aging, and active resistive heaters against `-85°C` nights.
* **Orbiter Relay & 2D LOS Raymarching:** Schedule science uplinks around periodic orbital pass windows and terrain line-of-sight occlusions.
* **Hazards & Dynamic Anomalies:** Sweep for hidden rocks and soft sand pockets with LiDAR, weather regional dust storms, shield data in Safe Mode during solar radiation blackouts, and recalibrate cold-jammed steering actuators.
* **Campaign Progression:** 5 sectors, 0–1000 mission scoring with medal ranks, SQLite checkpoint saves, and persistent Research Points (RP) for 5 permanent R&D rover upgrades.

## Tech Stack

* **Language / IDE:** Free Pascal (`{$mode objfpc}`) / Lazarus (Win32 `i386`)
* **Architecture:** Decoupled 20 Hz fixed-timestep simulation worker thread + triple-buffered snapshot rendering (60 FPS target, zero-allocation tick loop)
* **Dependencies:** `BGRABitmap`, `sqlite3.dll`, `bass.dll`

## Build & Run

1. Open the Lazarus project (`.lpi`) in **Lazarus IDE (Win32/i386)**.
2. Ensure `BGRABitmap` is installed in your Lazarus package list.
3. Place `sqlite3.dll` and `bass.dll` alongside the compiled executable, with the `asset/` directory (`audio/`, `config/`, `data/`) intact.


## Quick Controls

| Key | Action |
| :--- | :--- |
| `Space` | Pause / Resume simulation |
| `1` – `4` | Time Warp (`1x`, `5x`, `20x`, `60x`) |
| `W` / `Enter` / `Backspace` | Plot Waypoint / Uplink Drafts / Undo Draft |
| `H` | Emergency Halt (locks motors & purges queue) |
| `L` | Toggle Hazard LiDAR scanner |
| `C` / `F` / `0` | Center Rover / Follow Rover / Reset Zoom |
| `F1` – `F5` | Toggle Map Layers (Contours, Slope, Shadows, LOS, Tracks) |

## License

This project is licensed under the GPL 3.0
