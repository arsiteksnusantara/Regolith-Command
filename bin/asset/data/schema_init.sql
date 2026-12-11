PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;

-- ---------------------------------------------------------------------------
-- 1. Operations Director Profile (Persistent Campaign Progression)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS director_profile (
    profile_id INTEGER PRIMARY KEY CHECK (profile_id = 1),
    director_callsign TEXT NOT NULL DEFAULT 'DIRECTOR-01',
    available_research_pts INTEGER NOT NULL DEFAULT 0,
    lifetime_research_pts INTEGER NOT NULL DEFAULT 0,
    lifetime_sols_operated REAL NOT NULL DEFAULT 0.0,
    lifetime_samples_uploaded INTEGER NOT NULL DEFAULT 0,
    last_scenario_id TEXT NOT NULL DEFAULT 'SCEN_01_CRATER_BASIN',
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

-- ---------------------------------------------------------------------------
-- 2. Rover Subsystem Upgrades Catalog & Unlock State
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS rover_upgrades (
    upgrade_id TEXT PRIMARY KEY,
    display_name TEXT NOT NULL,
    research_cost INTEGER NOT NULL,
    effect_key TEXT NOT NULL,
    effect_value REAL NOT NULL,
    is_unlocked INTEGER NOT NULL DEFAULT 0 CHECK (is_unlocked IN (0, 1)),
    unlocked_at TEXT
);

-- ---------------------------------------------------------------------------
-- 3. Sector Mission Best Records & Medal Ranks
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mission_records (
    scenario_id TEXT PRIMARY KEY,
    sector_index INTEGER NOT NULL,
    is_unlocked INTEGER NOT NULL DEFAULT 0 CHECK (is_unlocked IN (0, 1)),
    attempts_count INTEGER NOT NULL DEFAULT 0,
    completions_count INTEGER NOT NULL DEFAULT 0,
    best_total_score INTEGER NOT NULL DEFAULT 0,
    best_science_score INTEGER NOT NULL DEFAULT 0,
    best_energy_score INTEGER NOT NULL DEFAULT 0,
    best_hardware_score INTEGER NOT NULL DEFAULT 0,
    best_nav_score INTEGER NOT NULL DEFAULT 0,
    best_rank TEXT NOT NULL DEFAULT 'UNRANKED',
    fastest_sols REAL,
    last_played_at TEXT
);

-- ---------------------------------------------------------------------------
-- 4. Mission Save Slots (Serialized Simulation Snapshots)
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS save_slots (
    slot_id INTEGER PRIMARY KEY AUTOINCREMENT,
    slot_name TEXT NOT NULL,
    scenario_id TEXT NOT NULL,
    is_autosave INTEGER NOT NULL DEFAULT 0 CHECK (is_autosave IN (0, 1)),
    current_sol INTEGER NOT NULL DEFAULT 1,
    current_hour REAL NOT NULL DEFAULT 6.0,
    battery_wh REAL NOT NULL DEFAULT 1200.0,
    core_temp_c REAL NOT NULL DEFAULT 18.0,
    chassis_integrity_pct REAL NOT NULL DEFAULT 100.0,
    primary_progress_pct REAL NOT NULL DEFAULT 0.0,
    sim_state_json TEXT NOT NULL,
    created_at TEXT NOT NULL DEFAULT (datetime('now')),
    updated_at TEXT NOT NULL DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_save_slots_scenario ON save_slots(scenario_id);
CREATE INDEX IF NOT EXISTS idx_save_slots_updated ON save_slots(updated_at DESC);

-- ---------------------------------------------------------------------------
-- 5. Tactical Telemetry & Anomaly Event Logs per Save Slot
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS mission_logs (
    log_id INTEGER PRIMARY KEY AUTOINCREMENT,
    slot_id INTEGER NOT NULL,
    sol INTEGER NOT NULL,
    mission_hour REAL NOT NULL,
    severity TEXT NOT NULL DEFAULT 'INFO' CHECK (severity IN ('INFO', 'WARN', 'CRIT', 'SCI')),
    message TEXT NOT NULL,
    FOREIGN KEY (slot_id) REFERENCES save_slots(slot_id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_mission_logs_slot ON mission_logs(slot_id, log_id DESC);

-- ===========================================================================
-- SEED DATA (Idempotent Initialization)
-- ===========================================================================

INSERT OR IGNORE INTO director_profile (
    profile_id, director_callsign, available_research_pts, lifetime_research_pts,
    lifetime_sols_operated, lifetime_samples_uploaded, last_scenario_id
) VALUES (
    1, 'DIRECTOR-01', 0, 0, 0.0, 0, 'SCEN_01_CRATER_BASIN'
);

INSERT OR IGNORE INTO rover_upgrades (upgrade_id, display_name, research_cost, effect_key, effect_value, is_unlocked) VALUES
    ('UPG_BATTERY_1500',    'High-Density Lithium-Sulfur Pack', 120, 'battery_capacity_wh',     1500.0, 0),
    ('UPG_DEEP_GRIP_TIRES', 'Deep-Grouser Titanium Mesh Wheels', 100, 'sand_slip_reduction_pct',   15.0, 0),
    ('UPG_RHU_HEATER',      'Radioisotope Heater Units (RHU)',   150, 'passive_thermal_w',         10.0, 0),
    ('UPG_DATA_COMPRESSOR', 'Lossless Telemetry Compressor',     110, 'max_uplink_mb_per_min',      3.5, 0),
    ('UPG_LONGRANGE_LIDAR', 'Extended-Range Hazard LiDAR',       130, 'lidar_detection_range_m',   45.0, 0);

INSERT OR IGNORE INTO mission_records (scenario_id, sector_index, is_unlocked) VALUES
    ('SCEN_01_CRATER_BASIN', 1, 1),
    ('SCEN_02_LOOSE_SAND',   2, 0),
    ('SCEN_03_LONG_SHADOW',  3, 0),
    ('SCEN_04_DUST_RIDGE',   4, 0),
    ('SCEN_05_POLAR_RIM',    5, 0);

