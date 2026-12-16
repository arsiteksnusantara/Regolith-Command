# 🚀 Regolith Command: Sol Operations
![Lazarus Supported](https://img.shields.io/badge/Lazarus-Supported-blue.svg)
![FPC Supported](https://img.shields.io/badge/FPC-Supported-yellow.svg)
![BGRABitmap](https://img.shields.io/badge/Dependency-BGRABitmap-brightgreen.svg)

**Regolith Command: Sol Operations** is a tactical planetary rover command and telemetry simulation game built with **Free Pascal / Lazarus**. As Mission Operations Director, you guide the autonomous **RC-6X Pathfinder** rover across a 2048×2048 meter alien terrain—balancing solar power, cryogenic thermal survival, RF signal latency, terrain traction, and orbital communication windows.

<img width="952" height="503" alt="image" src="https://github.com/user-attachments/assets/9f450f48-1989-4cad-8f07-7956d19e1d0d" />

## ✨ Core Features

* **Tactical Waypoint Navigation & RF Latency:** Draft multi-point routes with distance, slope, and energy previews, then uplink commands with realistic signal delays (3–18 seconds per sector).
* **Procedural 2048×2048 Terrain & 4-Corner Kinematics:** Deterministic heightfields featuring craters, real-time shadows, surface types (*Bedrock*, *Compact Regolith*, *Loose Sand*), quadratic wheel slip, and rollover hazards ($\ge 32^\circ$).
* **Solar Power, Battery & Thermal Survival:** Manage a 24.6-hour Sol cycle, sun-facing slope bonuses, solar dust accumulation, power modes, and resistive heaters to survive nights down to $-85^\circ\text{C}$.
* **Science Acquisition & Orbiter Uplinks:** Perform *Core Drills* and *Spectrometer Scans*, then transmit data during open orbiter passes with clear terrain Line-of-Sight (LOS).
* **Dynamic Anomalies & R&D Upgrades:** Survive dust storms, solar radiation blackouts, actuator jams, and LiDAR-detectable hazards across **5 campaign sectors** to earn Research Points (RP) for permanent hardware upgrades.

## 🛠️ Architecture

* **Engine:** Free Pascal / Lazarus (Win32)
* **Threading:** Decoupled 20 Hz fixed-timestep simulation worker thread + 60 FPS render thread via triple-buffered snapshots (`uSimSnapshot.pas`).
* **Performance:** Zero-allocation simulation ticks and a 24 MB read-only lock-free terrain buffer (`uTerrainMap.pas`).
* **Libraries:** **BGRABitmap** (2D tactical rendering), **BASS Audio** (SFX/ambience), **SQLite / JSON** (save/load & Sol-dawn autosave).

## ⌨️ Quick Controls

* `SPACE` — Pause / Resume
* `1`–`4` — Time Warp (1x / 5x / 20x / 60x)
* `W` / `ENTER` / `BACKSPACE` — Plot Waypoint / Uplink Drafts / Undo
* `H` — Emergency Halt
* `L` — Toggle Hazard LiDAR
* `F1`–`F5` — Toggle Map Layers (Contours, Slope, Shadows, LOS, Tracks)

## 📦 Build & Run

1. Install **Lazarus IDE** and **Free Pascal Compiler (FPC)**.
2. Ensure **BGRABitmap** is installed and Win32 **BASS** / **SQLite3** DLLs are placed in the executable directory.
3. Place the required `.wav` audio assets (PCM 16-bit, 44.1 kHz) in the assets folder as defined in `uAppConsts.pas`.
4. Open the project in Lazarus, press `Shift + F9` to build, and `F9` to run.


## 📄 License

This project is licensed under the **GNU General Public License v3.0 (GPL-3.0)**. See the `LICENSE` file for details.
