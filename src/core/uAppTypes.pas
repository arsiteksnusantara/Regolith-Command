unit uAppTypes;

{$mode objfpc}{$H+}

interface

uses
  uAppConsts;

const
  // Fixed upper bounds for zero-allocation thread-safe snapshots on Win32
  MAX_SCIENCE_SITES    = 16;
  MAX_HIDDEN_HAZARDS   = 64;
  MAX_DRAFT_WAYPOINTS  = 32;
  MAX_UPGRADES_CATALOG = 16;

type
  // =========================================================================
  // BASIC GEOMETRY & MATH TYPES
  // =========================================================================
  PVec2f = ^TVec2f;
  TVec2f = record
    X: Single;
    Y: Single;
  end;

  // =========================================================================
  // DOMAIN ENUMERATIONS
  // =========================================================================
  TTerrainSurface = (
    tsBedrock,
    tsCompactRegolith,
    tsLooseSand
  );

  TPowerMode = (
    pmExploration,
    pmPowerSave,
    pmThermalHibernate,
    pmSafeMode
  );

  THeaterLevel = (
    hlOff,
    hlLevel1,
    hlLevel2
  );

  TRoverState = (
    rsIdle,
    rsMoving,
    rsDrilling,
    rsScanning,
    rsUploading,
    rsSheddingDust,
    rsRecalibrating,
    rsHibernating,
    rsEmergencyHalt,
    rsFailed
  );

  TMissionOutcome = (
    moInProgress,
    moVictory,
    moFailThermal,
    moFailRollover,
    moFailStructural,
    moFailImmobilized,
    moFailTimeout
  );

  TCommandType = (
    cmdMoveTo,
    cmdCoreDrill,
    cmdSpecScan,
    cmdUplinkData,
    cmdShedDust,
    cmdSetPowerMode,
    cmdSetHeater,
    cmdSetLidar,
    cmdSetSpeed,
    cmdEmergencyHalt,
    cmdRecalibrate,
    cmdClearQueue
  );

  TCommandStatus = (
    csDraft,
    csInTransit,
    csQueued,
    csExecuting,
    csCompleted,
    csCancelled,
    csFailed
  );

  TLogSeverity = (
    lsInfo,
    lsWarn,
    lsCrit,
    lsSci
  );

  TWeatherState = (
    wsClear,
    wsDusty,
    wsDustStorm
  );

  THazardType = (
    htHiddenRock,
    htSoftSandPocket
  );

  TAlertFlag = (
    afLowBattery,
    afHighSlip,
    afTempWarn,
    afTempCrit,
    afDustStorm,
    afRadWarning,
    afRadBlackout,
    afActuatorJam,
    afStorageFull,
    afNoSignal,
    afSteepSlope
  );
  TAlertFlags = set of TAlertFlag;

  TMapLayerFlag = (
    mlContours,
    mlSlopeHeatmap,
    mlSunShadows,
    mlLOSBlock,
    mlWheelTracks
  );
  TMapLayerFlags = set of TMapLayerFlag;

  TSelectionType = (
    selNone,
    selRover,
    selTerrain,
    selScienceSite,
    selWaypoint,
    selHazard
  );

  TMissionRank = (
    mrUnranked,
    mrBronze,
    mrSilver,
    mrGold,
    mrPerfectDirective
  );

  // =========================================================================
  // CONFIGURATION & SCENARIO RECORDS
  // =========================================================================
  TAppSettings = record
    WindowWidth: Integer;
    WindowHeight: Integer;
    Maximized: Boolean;
    TargetFPS: Integer;
    HighDPIAware: Boolean;

    MapCacheSize: Integer;
    ShadowAngleStepDeg: Single;
    TelemetryGraphHz: Integer;
    HUDUpdateHz: Integer;
    MaxDustParticles: Integer;
    AntialiasVectors: Boolean;

    FixedTimestepSec: Double;
    MaxSubstepsPerTick: Integer;
    DefaultScenarioId: string;
    TelemetryRingCapacity: Integer;

    AudioEnabled: Boolean;
    AudioSampleRate: Integer;
    MasterVolume: Single;
    SFXVolume: Single;
    AmbientVolume: Single;

    PanDragThresholdPx: Integer;
    TrackbarDebounceMs: Integer;
    DefaultZoomIndex: Integer;

    DefaultLayers: TMapLayerFlags;

    AudioDir: string;
    ConfigDir: string;
    DataDir: string;
    DatabaseFile: string;
  end;

  TUpgradeItem = record
    Id: string[31];
    DisplayName: string[63];
    ResearchCost: Integer;
    EffectKey: string[31];
    EffectValue: Single;
    IsUnlocked: Boolean;
  end;

  TRoverSpecs = record
    ModelName: string[47];

    // Chassis & slope limits
    WheelCount: Integer;
    MaxIntegrityPct: Single;
    DegradedThresholdPct: Single;
    DegradedMotorPowerMult: Single;
    ActuatorJamIntegrityPct: Single;
    ActuatorJamTempC: Single;
    ActuatorRecalSec: Single;
    SafeSlopeMaxDeg: Single;
    HighSlipSlopeMinDeg: Single;
    RolloverSlopeDeg: Single;
    MaxDrillSlopeDeg: Single;

    // Mobility & traction
    MinTargetSpeedMps: Single;
    MaxTargetSpeedMps: Single;
    NominalDrivePowerW: Single;
    HighSlipWearThresholdPct: Single;
    WheelWearPer5MinPct: Single;
    LooseSandQuadSlipDeg: Single;
    RollResBedrock: Single;
    RollResRegolith: Single;
    RollResLooseSand: Single;
    SandSlipReductionPct: Single; // Upgraded by UPG_DEEP_GRIP_TIRES

    // Power & solar
    BatteryCapacityWh: Single;    // Upgraded by UPG_BATTERY_1500
    BatteryCriticalPct: Single;
    BatteryDeepLossPct: Single;
    SolarPeakOutputW: Single;
    SolarSlopeBonusMax: Single;
    DustMaxEffLoss: Single;
    DustAccumClearPerSol: Single;
    DustStormAccumMult: Single;
    DustShedCleanPct: Single;
    DustShedEnergyWh: Single;
    DustShedDurationSec: Single;
    AvionicsBaseLoadW: Single;
    MaxSystemLoadW: Single;

    // Thermal
    MinTempC: Single;
    MaxTempC: Single;
    SafeMinTempC: Single;
    SafeMaxTempC: Single;
    DamageLowTempC: Single;
    DamageHighTempC: Single;
    FatalLowTempC: Single;
    FatalExposureSec: Single;
    StormConvectionMult: Single;
    HeaterL1W: Single;
    HeaterL2W: Single;
    PassiveThermalW: Single;      // Upgraded by UPG_RHU_HEATER

    // Subsystems
    LidarPowerW: Single;
    LidarRangeM: Single;          // Upgraded by UPG_LONGRANGE_LIDAR
    DrillPowerW: Single;
    DrillDurationSec: Single;
    SpecPowerW: Single;
    SpecDurationSec: Single;
    CommRadioPowerW: Single;
    MaxUplinkMbPerMin: Single;    // Upgraded by UPG_DATA_COMPRESSOR
    SignalCutoffDbm: Single;
    MaxScienceMemoryMb: Single;
  end;

  TScienceSite = record
    Id: string[15];
    Name: string[47];
    SampleType: string[31];
    Pos: TVec2f;
    IsPrimary: Boolean;
    DrillRequired: Boolean;
    DataSizeMB: Single;
    SciencePoints: Integer;
    IsCollected: Boolean;
    IsUploaded: Boolean;
    CollectProgressPct: Single;
  end;

  TScenarioConfig = record
    Id: string[31];
    SectorIndex: Integer;
    Title: string[63];
    Difficulty: string[23];
    Description: string[191];
    TerrainSeed: Cardinal;
    MaxSols: Integer;
    StartSol: Integer;
    StartHour: Double;
    CommLatencySec: Single;

    // Orbiter schedule
    OrbiterAzimuthDeg: Single;
    OrbiterCycleHours: Double;
    OrbiterWindowHours: Double;
    OrbiterFirstWindowHour: Double;

    // Environment parameters
    SunMaxElevationDeg: Single;
    TempDayMaxC: Single;
    TempNightMinC: Single;
    DustStormChancePerSol: Single;
    RadStormChancePerSol: Single;
    SlopeRoughnessMult: Single;
    LooseSandCoverage: Single;

    // Initial rover state
    InitPos: TVec2f;
    InitHeadingDeg: Single;
    InitBatteryWh: Single;
    InitCoreTempC: Single;
    InitDustPct: Single;
    InitChassisIntegrityPct: Single;

    // Science targets
    SiteCount: Integer;
    Sites: array[0..MAX_SCIENCE_SITES - 1] of TScienceSite;
  end;

  // =========================================================================
  // SIMULATION COMMANDS, ENTITIES & TELEMETRY (POD FOR THREAD-SAFE COPY)
  // =========================================================================
  PRoverCommand = ^TRoverCommand;
  TRoverCommand = record
    CmdId: Integer;
    CmdType: TCommandType;
    Status: TCommandStatus;
    TargetPos: TVec2f;
    TargetSpeedMps: Single;
    ParamInt: Integer;
    ParamFloat: Single;
    LatencyRemSec: Single;
    ProgressPct: Single;
    EstEnergyWh: Single;
    EstDurationSec: Single;
    Description: string[63];
  end;

  THiddenHazard = record
    Pos: TVec2f;
    RadiusM: Single;
    Kind: THazardType;
    Detected: Boolean;
    Triggered: Boolean;
  end;

  TDustParticle = record
    Pos: TVec2f;
    Vel: TVec2f;
    LifeSec: Single;
    MaxLifeSec: Single;
    SizePx: Single;
    Active: Boolean;
  end;

  TTelemetryPoint = record
    SimHours: Double;
    BatteryWh: Single;
    CoreTempC: Single;
    SlopeDeg: Single;
  end;

  TLogEntry = record
    Sol: Integer;
    MissionHour: Double;
    Severity: TLogSeverity;
    Message: string[127];
  end;

  TRoverTelemetry = record
    Pos: TVec2f;
    PrevPos: TVec2f;
    HeadingDeg: Single;
    PrevHeadingDeg: Single;
    SteerAngleDeg: Single;
    AntennaAngleDeg: Single;

    State: TRoverState;
    PowerMode: TPowerMode;
    HeaterLevel: THeaterLevel;
    LidarEnabled: Boolean;
    ActuatorJammed: Boolean;

    TargetSpeedMps: Single;
    ActualSpeedMps: Single;
    SlopeDeg: Single;
    PitchDeg: Single;
    RollDeg: Single;
    Surface: TTerrainSurface;
    SlipPct: Single;
    ElevationM: Single;

    BatteryWh: Double;
    BatteryMaxCapWh: Double;
    SolarInputW: Single;
    SystemLoadW: Single;
    DustPct: Single;
    ChassisIntegrityPct: Single;

    CoreTempC: Single;
    FatalColdTimerSec: Single;
    InShadow: Boolean;

    StoredDataMB: Single;
    MaxDataMB: Single;
    PrimaryUploadedCount: Integer;
    PrimaryTotalCount: Integer;
    BonusUploadedCount: Integer;
  end;

  TEnvTelemetry = record
    CurrentSol: Integer;
    MaxSols: Integer;
    SolHour: Double;
    TotalSimSec: Double;
    TimeWarp: Integer;
    IsPaused: Boolean;

    SunElevationDeg: Single;
    SunAzimuthDeg: Single;
    SurfaceTempC: Single;
    AtmosphericClarity: Single;
    Weather: TWeatherState;
    DustStormRemSec: Single;

    RadWarningActive: Boolean;
    RadBlackoutActive: Boolean;
    RadEventRemSec: Single;
  end;

  TCommTelemetry = record
    OrbiterWindowOpen: Boolean;
    WindowTimeRemSec: Single;
    NextWindowInSec: Single;
    OrbiterAzimuthDeg: Single;
    HasLineOfSight: Boolean;
    SignalDbm: Single;
    LatencySec: Single;
    UplinkRateMbPerMin: Single;
    IsTransmitting: Boolean;
  end;

  // =========================================================================
  // SCORING, INSPECTOR & PERSISTENCE RECORDS
  // =========================================================================
  TMissionScoreBreakdown = record
    ScienceScore: Integer;
    TimeScore: Integer;
    EnergyScore: Integer;
    ChassisScore: Integer;
    BatteryHealthScore: Integer;
    NavRiskScore: Integer;
    TotalScore: Integer;
    Rank: TMissionRank;

    HighSlipIncidents: Integer;
    TempBreachIncidents: Integer;
    EmergencyHaltCount: Integer;
    AvgBatteryAbove20Ratio: Single;
  end;

  TInspectorData = record
    SelectionType: TSelectionType;
    TargetIndex: Integer;
    Title: string[47];
    WorldPos: TVec2f;
    ElevationM: Single;
    RelElevationM: Single;
    SlopeDeg: Single;
    Surface: TTerrainSurface;
    InShadow: Boolean;
    HasLOS: Boolean;
    EstEnergyWh: Single;
    EstTimeSec: Single;
    ScienceLabel: string[47];
    DataSizeMB: Single;
  end;

  TDirectorProfile = record
    DirectorCallsign: string[31];
    AvailableResearchPts: Integer;
    LifetimeResearchPts: Integer;
    LifetimeSolsOperated: Double;
    LifetimeSamplesUploaded: Integer;
    LastScenarioId: string[31];
  end;

  TMissionRecord = record
    ScenarioId: string[31];
    SectorIndex: Integer;
    IsUnlocked: Boolean;
    AttemptsCount: Integer;
    CompletionsCount: Integer;
    BestTotalScore: Integer;
    BestScienceScore: Integer;
    BestEnergyScore: Integer;
    BestHardwareScore: Integer;
    BestNavScore: Integer;
    BestRank: TMissionRank;
    FastestSols: Double;
  end;

  TSaveSlotHeader = record
    SlotId: Integer;
    SlotName: string[63];
    ScenarioId: string[31];
    IsAutosave: Boolean;
    CurrentSol: Integer;
    CurrentHour: Double;
    BatteryWh: Double;
    CoreTempC: Single;
    ChassisIntegrityPct: Single;
    PrimaryProgressPct: Single;
    UpdatedAt: string[31];
  end;

// ===========================================================================
// INLINE CONSTRUCTORS & STRING FORMATTING HELPERS
// ===========================================================================
function Vec2f(AX, AY: Single): TVec2f; inline;
function Vec2fDist(const A, B: TVec2f): Single; inline;
function SurfaceTypeToStr(ASurface: TTerrainSurface): string;
function PowerModeToStr(AMode: TPowerMode): string;
function RoverStateToStr(AState: TRoverState): string;
function CommandStatusToStr(AStatus: TCommandStatus): string;
function MissionRankToStr(ARank: TMissionRank): string;
function StrToMissionRank(const S: string): TMissionRank;
function LogSeverityToStr(ASev: TLogSeverity): string;
function FormatSolTime(AHour: Double): string;
function FormatDurationMMSS(ASec: Single): string;

implementation

uses
  SysUtils, Math;

function Vec2f(AX, AY: Single): TVec2f; inline;
begin
  Result.X := AX;
  Result.Y := AY;
end;

function Vec2fDist(const A, B: TVec2f): Single; inline;
var
  DX, DY: Single;
begin
  DX := B.X - A.X;
  DY := B.Y - A.Y;
  Result := Sqrt(DX * DX + DY * DY);
end;

function SurfaceTypeToStr(ASurface: TTerrainSurface): string;
begin
  case ASurface of
    tsBedrock:         Result := 'Bedrock';
    tsCompactRegolith: Result := 'Compact Regolith';
    tsLooseSand:       Result := 'Loose Sand';
  else
    Result := 'Unknown';
  end;
end;

function PowerModeToStr(AMode: TPowerMode): string;
begin
  case AMode of
    pmExploration:      Result := 'EXPLORATION MODE';
    pmPowerSave:        Result := 'POWER SAVE';
    pmThermalHibernate: Result := 'THERMAL HIBERNATION';
    pmSafeMode:         Result := 'SAFE MODE';
  else
    Result := 'UNKNOWN';
  end;
end;

function RoverStateToStr(AState: TRoverState): string;
begin
  case AState of
    rsIdle:          Result := 'IDLE';
    rsMoving:        Result := 'MOVING';
    rsDrilling:      Result := 'DRILLING';
    rsScanning:      Result := 'SCANNING';
    rsUploading:     Result := 'UPLOADING';
    rsSheddingDust:  Result := 'SHEDDING DUST';
    rsRecalibrating: Result := 'RECALIBRATING';
    rsHibernating:   Result := 'HIBERNATING';
    rsEmergencyHalt: Result := 'EMERGENCY HALT';
    rsFailed:        Result := 'SYSTEM FAILED';
  else
    Result := 'UNKNOWN';
  end;
end;

function CommandStatusToStr(AStatus: TCommandStatus): string;
begin
  case AStatus of
    csDraft:     Result := 'DRAFT';
    csInTransit: Result := 'IN TRANSIT';
    csQueued:    Result := 'QUEUED';
    csExecuting: Result := 'EXECUTING';
    csCompleted: Result := 'COMPLETED';
    csCancelled: Result := 'CANCELLED';
    csFailed:    Result := 'FAILED';
  else
    Result := 'UNKNOWN';
  end;
end;

function MissionRankToStr(ARank: TMissionRank): string;
begin
  case ARank of
    mrBronze:           Result := 'BRONZE';
    mrSilver:           Result := 'SILVER';
    mrGold:             Result := 'GOLD';
    mrPerfectDirective: Result := 'PERFECT DIRECTIVE';
  else
    Result := 'UNRANKED';
  end;
end;

function StrToMissionRank(const S: string): TMissionRank;
var
  Upper: string;
begin
  Upper := UpperCase(Trim(S));
  if Upper = 'BRONZE' then
    Result := mrBronze
  else if Upper = 'SILVER' then
    Result := mrSilver
  else if Upper = 'GOLD' then
    Result := mrGold
  else if Upper = 'PERFECT DIRECTIVE' then
    Result := mrPerfectDirective
  else
    Result := mrUnranked;
end;

function LogSeverityToStr(ASev: TLogSeverity): string;
begin
  case ASev of
    lsInfo: Result := 'INFO';
    lsWarn: Result := 'WARN';
    lsCrit: Result := 'CRIT';
    lsSci:  Result := 'SCI';
  else
    Result := 'INFO';
  end;
end;

function FormatSolTime(AHour: Double): string;
var
  TotalSec, H, M, S: Integer;
begin
  if AHour < 0.0 then
    AHour := 0.0;
  TotalSec := Trunc(AHour * 3600.0);
  H := TotalSec div 3600;
  M := (TotalSec mod 3600) div 60;
  S := TotalSec mod 60;
  Result := Format('%.2d:%.2d:%.2d', [H, M, S]);
end;

function FormatDurationMMSS(ASec: Single): string;
var
  TotalSec, H, M, S: Integer;
begin
  if ASec < 0.0 then
    ASec := 0.0;
  TotalSec := Round(ASec);
  if TotalSec >= 3600 then
  begin
    H := TotalSec div 3600;
    M := (TotalSec mod 3600) div 60;
    Result := Format('%.2dh %.2dm', [H, M]);
  end
  else
  begin
    M := TotalSec div 60;
    S := TotalSec mod 60;
    Result := Format('%.2d:%.2d', [M, S]);
  end;
end;

end.

