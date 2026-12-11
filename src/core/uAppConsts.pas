unit uAppConsts;

{$mode objfpc}{$H+}

interface

const
  // =========================================================================
  // APPLICATION METADATA
  // =========================================================================
  APP_TITLE           = 'Regolith Command: Sol Operations';
  APP_SHORT_NAME      = 'RegolithCommand';
  APP_VERSION         = '1.0.0';
  APP_BUILD_ARCH      = 'Win32 (i386)';

  // =========================================================================
  // RELATIVE PATHS & EXTERNAL BINARIES
  // =========================================================================
  DLL_SQLITE          = 'sqlite3.dll';
  DLL_BASS            = 'bass.dll';

  DIR_ASSET           = 'asset\';
  DIR_AUDIO           = 'asset\audio\';
  DIR_CONFIG          = 'asset\config\';
  DIR_DATA            = 'asset\data\';

  FILE_APP_SETTINGS   = 'asset\config\app_settings.ini';
  FILE_ROVER_SPECS    = 'asset\config\rover_specs.json';
  FILE_SCENARIOS      = 'asset\config\mission_scenarios.json';
  FILE_DATABASE       = 'asset\data\regolith_ops.db';
  FILE_SCHEMA_SQL     = 'asset\data\schema_init.sql';

  // Audio asset filenames
  SFX_AMB_AVIONICS    = 'amb_avionics_hum.wav';
  SFX_AMB_DUST_WIND   = 'amb_dust_wind.wav';
  SFX_ALARM_CRITICAL  = 'sfx_alarm_critical.wav';
  SFX_ALARM_WARNING   = 'sfx_alarm_warning.wav';
  SFX_DRILL_LOOP      = 'sfx_drill_loop.wav';
  SFX_MOTOR_LOOP      = 'sfx_motor_loop.wav';
  SFX_UI_CLICK        = 'sfx_ui_click.wav';
  SFX_UPLINK_TX       = 'sfx_uplink_tx.wav';

  // =========================================================================
  // SIMULATION TIMING & PLANETARY CONSTANTS
  // =========================================================================
  SOL_DURATION_HOURS     = 24.6;
  SOL_DURATION_SECONDS   = 88560.0;   // 24.6 * 3600
  DAYLIGHT_HOURS         = 12.3;
  NIGHT_HOURS            = 12.3;
  SUNRISE_HOUR           = 6.15;
  SUNSET_HOUR            = 18.45;

  FIXED_TIMESTEP_SEC     = 0.05;      // 20 Hz deterministic physics step
  MAX_SUBSTEPS_PER_TICK  = 60;        // Cap substeps to prevent spiral of death
  MAX_REAL_DT_SEC        = 0.10;      // Clamp real-time frame delta on stall

  TIME_WARP_COUNT        = 5;
  TIME_WARP_LEVELS: array[0..TIME_WARP_COUNT - 1] of Integer = (0, 1, 5, 20, 60);

  // =========================================================================
  // TERRAIN MAP, RENDERING & PERFORMANCE BUDGET (WIN32 CPU-OPTIMIZED)
  // =========================================================================
  MAP_SIZE_PX            = 2048;      // 2048x2048 px (1 meter = 1 pixel)
  MAP_MAX_COORD          = 2047.0;
  MAP_GRID_SPACING_M     = 100;       // Tactical coordinate grid interval

  DEFAULT_TARGET_FPS     = 60;
  RENDER_INTERVAL_MS     = 16;        // ~60 Hz render pass target
  HUD_UPDATE_INTERVAL_MS = 100;       // 10 Hz throttled LCL HUD refresh
  GRAPH_UPDATE_INTERVAL_MS = 500;     // 2 Hz telemetry graph refresh

  SHADOW_ANGLE_STEP_DEG  = 1.0;       // Redraw shadow cache only per 1 deg sun shift
  TELEMETRY_RING_CAP     = 360;       // Fixed ring buffer (12 sim hours @ 2 min/sample)
  TELEMETRY_SAMPLE_SEC   = 120.0;     // Record one telemetry point every 2 sim minutes
  MAX_DUST_PARTICLES     = 40;        // Hard cap for Win32 CPU particle budget
  MAX_COMMAND_QUEUE      = 128;       // Pre-allocated command buffer limit
  MAX_TRACK_QUEUE        = 256;       // Pre-allocated wheel track drain buffer limit
  MAX_LOG_LINES          = 400;       // Trim log console beyond 400 lines to prevent GDI lag

  ZOOM_LEVEL_COUNT       = 5;
  ZOOM_LEVELS: array[0..ZOOM_LEVEL_COUNT - 1] of Single = (0.50, 0.75, 1.00, 1.50, 2.00);
  DEFAULT_ZOOM_INDEX     = 2;         // 100%

  // Input interaction thresholds
  PAN_DRAG_THRESHOLD_PX  = 5;         // Min cursor delta before panning activates
  TRACKBAR_DEBOUNCE_MS   = 150;       // Debounce delay for continuous speed slider
  WAYPOINT_ARRIVAL_M     = 3.0;       // Tolerance radius to complete a waypoint
  SITE_INTERACT_RADIUS_M = 12.0;      // Max distance from geology site to drill/scan

  // =========================================================================
  // ROVER POWER & SOLAR CONSTANTS
  // =========================================================================
  BATTERY_DEFAULT_CAP_WH = 1200.0;
  BATTERY_WARN_PCT       = 15.0;      // Triggers header warning
  BATTERY_CRITICAL_PCT   = 10.0;      // Triggers permanent chemical capacity loss
  BATTERY_DEEP_LOSS_PCT  = 2.0;       // -2% max capacity per deep discharge event

  SOLAR_PEAK_OUTPUT_W    = 180.0;
  SOLAR_SLOPE_BONUS_MAX  = 0.15;      // Up to +15% when tilted toward sun
  AVIONICS_BASE_LOAD_W   = 15.0;
  MAX_SYSTEM_LOAD_W      = 260.0;

  DUST_MAX_EFF_LOSS      = 0.80;      // 100% dust cuts solar efficiency by 80%
  DUST_ACCUM_CLEAR_SOL   = 1.5;       // +1.5% dust per Sol in clear weather
  DUST_ACCUM_STORM_MULT  = 4.0;       // 4x faster accumulation during dust storm
  DUST_SHED_CLEAN_PCT    = 25.0;      // Vibration cleaning removes 25% dust
  DUST_SHED_ENERGY_WH    = 15.0;      // Energy cost for vibration cycle
  DUST_SHED_DURATION_SEC = 600.0;     // 10 sim minutes

  // =========================================================================
  // ROVER THERMAL CONSTANTS
  // =========================================================================
  TEMP_CORE_MIN_C        = -70.0;
  TEMP_CORE_MAX_C        = 65.0;
  TEMP_SAFE_MIN_C        = -20.0;
  TEMP_SAFE_MAX_C        = 45.0;
  TEMP_DAMAGE_LOW_C      = -35.0;
  TEMP_DAMAGE_HIGH_C     = 55.0;
  TEMP_FATAL_LOW_C       = -55.0;
  TEMP_FATAL_LIMIT_SEC   = 7200.0;    // 2 sim hours below -55C = permanent failure

  TEMP_ENV_MIN_C         = -85.0;
  TEMP_ENV_MAX_C         = 15.0;
  STORM_CONVECTION_MULT  = 2.2;       // Heat loss multiplier in dust storms

  HEATER_OFF_W           = 0.0;
  HEATER_L1_W            = 30.0;
  HEATER_L2_W            = 60.0;

  // =========================================================================
  // ROVER MOBILITY, CHASSIS & TERRAIN CONSTANTS
  // =========================================================================
  ROVER_MIN_SPEED_MPS    = 0.05;
  ROVER_MAX_SPEED_MPS    = 0.30;      // Aligned with UI speed trackbar (0.05..0.30 m/s)
  ROVER_NOMINAL_DRIVE_W  = 55.0;
  ROVER_WHEELBASE_M      = 3.0;       // Half-footprint probe offset for 4-corner slope

  SLOPE_SAFE_MAX_DEG     = 18.0;      // Caution band starts at 18 deg before high slip (23 deg)
  SLOPE_HIGH_SLIP_DEG    = 23.0;
  SLOPE_ROLLOVER_DEG     = 32.0;      // Permanent rollover threshold
  SLOPE_MAX_DRILL_DEG    = 12.0;      // Max slope allowed for core drilling

  SLIP_WARN_PCT          = 35.0;      // Warn player before wheel wear begins (40%)
  SLIP_WEAR_START_PCT    = 40.0;      // Wheel wear begins above 40% slip
  SLIP_PENALTY_PCT       = 50.0;      // Score penalty incident threshold
  SLIP_IMMOBILIZED_PCT   = 100.0;
  WHEEL_WEAR_PER_5MIN    = 1.0;       // -1% integrity per 5 sim mins at high slip
  SAND_QUAD_SLIP_DEG     = 15.0;      // Quadratic slip onset on loose sand

  ROLL_RES_BEDROCK       = 1.0;
  ROLL_RES_REGOLITH      = 1.3;
  ROLL_RES_LOOSE_SAND    = 2.1;

  CHASSIS_DEGRADED_PCT   = 40.0;      // Below 40% causes drift & +35% motor draw
  CHASSIS_DEGRADED_MULT  = 1.35;
  ACTUATOR_JAM_INT_PCT   = 60.0;
  ACTUATOR_JAM_TEMP_C    = -15.0;
  ACTUATOR_RECAL_SEC     = 900.0;     // 15 sim minutes

  // =========================================================================
  // SUBSYSTEMS, SENSORS & COMMUNICATIONS
  // =========================================================================
  LIDAR_POWER_W          = 15.0;      // Aligned with HUD display (15W)
  LIDAR_DEFAULT_RANGE_M  = 25.0;
  LIDAR_FOV_HALF_DEG     = 35.0;

  DRILL_POWER_W          = 65.0;
  DRILL_DURATION_SEC     = 1800.0;    // 30 sim minutes
  SPEC_POWER_W           = 35.0;
  SPEC_DURATION_SEC      = 900.0;     // 15 sim minutes

  RADIO_POWER_W          = 80.0;
  RADIO_UPLINK_MB_MIN    = 2.0;
  RADIO_SIGNAL_MIN_DBM   = -120.0;
  RADIO_SIGNAL_MAX_DBM   = -60.0;
  RADIO_CUTOFF_DBM       = -110.0;
  SCIENCE_MEMORY_MAX_MB  = 512.0;

  // =========================================================================
  // ANOMALIES & HAZARDS
  // =========================================================================
  HAZARD_ROCK_DAMAGE_PCT = 12.0;      // Undetected hidden rock impact damage
  HAZARD_SAND_SLIP_SPIKE = 60.0;      // Undetected soft sand slip spike
  DUST_STORM_MIN_HRS     = 6.0;
  DUST_STORM_MAX_HRS     = 18.0;
  DUST_STORM_SOLAR_MULT  = 0.25;      // -75% solar irradiance at peak storm

  RAD_STORM_WARN_SEC     = 1200.0;    // 20 sim mins early warning
  RAD_STORM_MIN_SEC      = 1800.0;    // 30 sim mins blackout
  RAD_STORM_MAX_SEC      = 5400.0;    // 90 sim mins blackout
  RAD_STORM_CORRUPT_PCT  = 15.0;      // Data loss if not in Safe Mode

  // =========================================================================
  // PROGRESSION & MISSION SCORING (0 - 1000 PTS)
  // =========================================================================
  SCORE_MAX_TOTAL        = 1000;
  SCORE_MAX_SCIENCE      = 400;       // 40% weight
  SCORE_MAX_ENERGY_TIME  = 250;       // 25% weight (150 time + 100 energy)
  SCORE_MAX_TIME_SUB     = 150;
  SCORE_MAX_ENERGY_SUB   = 100;
  SCORE_MAX_HARDWARE     = 200;       // 20% weight (120 chassis + 80 battery health)
  SCORE_MAX_CHASSIS_SUB  = 120;
  SCORE_MAX_BAT_SUB      = 80;
  SCORE_MAX_NAV_RISK     = 150;       // 15% weight

  SCORE_UNUPLOADED_MULT  = 0.20;      // Collected but not uploaded = 20% value
  SCORE_BAT_DISCIPLINE_PCT = 20.0;

  PENALTY_HIGH_SLIP      = 10;
  PENALTY_TEMP_BREACH    = 15;
  PENALTY_EMERGENCY_HALT = 10;

  RANK_BRONZE_MIN        = 500;
  RANK_SILVER_MIN        = 650;
  RANK_GOLD_MIN          = 800;
  RANK_PERFECT_MIN       = 920;

  // =========================================================================
  // TACTICAL DARK UI COLOR PALETTE (Win32 TColor format: $00BBGGRR)
  // =========================================================================
  CLR_BG_MAIN            = $00221A14; // Deep tactical slate (#141A22)
  CLR_BG_PANEL           = $002B211A; // Secondary card panel (#1A212B)
  CLR_BG_HEADER          = $001E1712; // Header bar background (#12171E)
  CLR_BORDER_SUBTLE      = $0047382D; // Panel border line (#2D3847)
  CLR_TEXT_PRIMARY       = $00EFE8E0; // Crisp off-white (#E0E8EF)
  CLR_TEXT_MUTED         = $00A69688; // Muted telemetry label (#8896A6)
  CLR_ACCENT_CYAN        = $00E8C840; // Active waypoint / LiDAR (#40C8E8)
  CLR_STATUS_SAFE        = $0068C838; // Nominal / green (#38C868)
  CLR_STATUS_WARN        = $0030A8E8; // Warning / amber (#E8A830)
  CLR_STATUS_CRIT        = $004040E0; // Critical / red (#E04040)
  CLR_STATUS_COLD        = $00E89030; // Cold avionics / blue (#3090E8)

implementation

end.
