unit uConfigManager;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  IniFiles,
  fpjson,
  jsonparser,
  uAppConsts,
  uAppTypes;

type
  { Centralized configuration loader and writer for INI settings, rover hardware specs,
    upgrade catalog, and mission scenario definitions.
    Uses locale-invariant float parsing and safe defaults to prevent startup crashes on Win32. }
  TConfigManager = class
  private
    FAppDir: string;
    FUserConfigDir: string;
    FSettings: TAppSettings;
    FBaseRoverSpecs: TRoverSpecs;
    FUpgradeCount: Integer;
    FUpgrades: array[0..MAX_UPGRADES_CATALOG - 1] of TUpgradeItem;
    FScenarios: array of TScenarioConfig;
    FInvariantFmt: TFormatSettings;

    procedure InitDefaultSettings;
    procedure InitDefaultRoverSpecs;
    procedure InitFallbackScenario;

    function ReadIniFloat(AIni: TIniFile; const ASection, AKey: string; ADefault: Double): Double;
    procedure WriteIniFloat(AIni: TIniFile; const ASection, AKey: string; AValue: Double);
    function ZoomPercentToIndex(APercent: Integer): Integer;
    function ZoomIndexToPercent(AIndex: Integer): Integer;

    procedure ParseSettingsFromIni(const AFileName: string);
    function LoadJsonFile(const AFileName: string): TJSONData;

    function GetScenarioCount: Integer; inline;
    function GetScenario(AIndex: Integer): TScenarioConfig;
    function GetUpgrade(AIndex: Integer): TUpgradeItem;
  public
    constructor Create;
    destructor Destroy; override;

    { Loads INI settings (bundled defaults overlaid with user overrides), rover specs,
      and mission scenarios. Returns True if all primary config files loaded cleanly. }
    function LoadAll: Boolean;

    { Loads app_settings.ini from app directory, then overlays user preferences from %LOCALAPPDATA%. }
    function LoadSettings: Boolean;
    { Saves user-modifiable settings exclusively to %LOCALAPPDATA% (UAC-safe on Windows). }
    function SaveUserSettings: Boolean;

    { Loads rover_specs.json into FBaseRoverSpecs and FUpgrades catalog. }
    function LoadRoverSpecs: Boolean;
    { Loads mission_scenarios.json into FScenarios array. }
    function LoadScenarios: Boolean;

    { Returns a copy of BaseRoverSpecs with all unlocked upgrades applied. }
    function BuildEffectiveRoverSpecs(const AUpgrades: array of TUpgradeItem): TRoverSpecs;

    { Finds a scenario by its unique string ID. Returns True if found. }
    function FindScenarioById(const AId: string; out AScenario: TScenarioConfig): Boolean;
    { Finds a scenario array index by ID, or returns -1 if not found. }
    function IndexOfScenario(const AId: string): Integer;

    { Resolves a relative path against the executable directory (ParamStr(0)). }
    function ResolveAppPath(const ARelPath: string): string;
    { Returns full path to an audio WAV file inside bin/asset/audio/. }
    function GetAudioFilePath(const AFileName: string): string;
    { Returns full path to the writable user database in %LOCALAPPDATA% or local asset/data. }
    function GetWritableDatabasePath: string;
    { Returns full path to the bundled SQLite database template in bin/asset/data/. }
    function GetBundledDatabasePath: string;
    { Returns full path to schema_init.sql in bin/asset/data/. }
    function GetSchemaSqlPath: string;

    property AppDir: string read FAppDir;
    property UserConfigDir: string read FUserConfigDir;
    property Settings: TAppSettings read FSettings write FSettings;
    property BaseRoverSpecs: TRoverSpecs read FBaseRoverSpecs;
    property UpgradeCount: Integer read FUpgradeCount;
    property Upgrades[AIndex: Integer]: TUpgradeItem read GetUpgrade;
    property ScenarioCount: Integer read GetScenarioCount;
    property Scenarios[AIndex: Integer]: TScenarioConfig read GetScenario;
  end;

implementation

uses
  Math;

// ===========================================================================
// SAFE JSON ACCESS HELPERS (Handles int/float coercion without exceptions)
// ===========================================================================

function JsonGetObj(AParent: TJSONObject; const AKey: string): TJSONObject; inline;
var
  Node: TJSONData;
begin
  Result := nil;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtObject) then
    Result := TJSONObject(Node);
end;

function JsonGetArr(AParent: TJSONObject; const AKey: string): TJSONArray; inline;
var
  Node: TJSONData;
begin
  Result := nil;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtArray) then
    Result := TJSONArray(Node);
end;

function JsonGetStr(AParent: TJSONObject; const AKey, ADefault: string): string; inline;
var
  Node: TJSONData;
begin
  Result := ADefault;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtString) then
    Result := Node.AsString;
end;

function JsonGetInt(AParent: TJSONObject; const AKey: string; ADefault: Integer): Integer; inline;
var
  Node: TJSONData;
begin
  Result := ADefault;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtNumber) then
    Result := Round(Node.AsFloat);
end;

function JsonGetUInt(AParent: TJSONObject; const AKey: string; ADefault: Cardinal): Cardinal; inline;
var
  Node: TJSONData;
  Val: Int64;
begin
  Result := ADefault;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtNumber) then
  begin
    Val := Round(Node.AsFloat);
    if Val >= 0 then
      Result := Cardinal(Val);
  end;
end;

function JsonGetFloat(AParent: TJSONObject; const AKey: string; ADefault: Double): Double; inline;
var
  Node: TJSONData;
begin
  Result := ADefault;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtNumber) then
    Result := Node.AsFloat;
end;

function JsonGetBool(AParent: TJSONObject; const AKey: string; ADefault: Boolean): Boolean; inline;
var
  Node: TJSONData;
begin
  Result := ADefault;
  if AParent = nil then
    Exit;
  Node := AParent.Find(AKey);
  if (Node <> nil) and (Node.JSONType = jtBoolean) then
    Result := Node.AsBoolean;
end;

{ TConfigManager }

constructor TConfigManager.Create;
begin
  inherited Create;
  FAppDir := IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0)));
  FUserConfigDir := IncludeTrailingPathDelimiter(GetAppConfigDir(False));

  // Ensure UAC-safe user config directory exists under %LOCALAPPDATA%\RegolithCommand\
  if not DirectoryExists(FUserConfigDir) then
    ForceDirectories(FUserConfigDir);

  FInvariantFmt := DefaultFormatSettings;
  FInvariantFmt.DecimalSeparator := '.';
  FInvariantFmt.ThousandSeparator := ',';

  FUpgradeCount := 0;
  SetLength(FScenarios, 0);

  InitDefaultSettings;
  InitDefaultRoverSpecs;
end;

destructor TConfigManager.Destroy;
begin
  SetLength(FScenarios, 0);
  inherited Destroy;
end;

procedure TConfigManager.InitDefaultSettings;
begin
  FSettings.WindowWidth := 1366;
  FSettings.WindowHeight := 768;
  FSettings.Maximized := True;
  FSettings.TargetFPS := DEFAULT_TARGET_FPS;
  FSettings.HighDPIAware := True;

  FSettings.MapCacheSize := MAP_SIZE_PX;
  FSettings.ShadowAngleStepDeg := SHADOW_ANGLE_STEP_DEG;
  FSettings.TelemetryGraphHz := 2;
  FSettings.HUDUpdateHz := 10;
  FSettings.MaxDustParticles := MAX_DUST_PARTICLES;
  FSettings.AntialiasVectors := True;

  FSettings.FixedTimestepSec := FIXED_TIMESTEP_SEC;
  FSettings.MaxSubstepsPerTick := MAX_SUBSTEPS_PER_TICK;
  FSettings.DefaultScenarioId := 'SCEN_01_CRATER_BASIN';
  FSettings.TelemetryRingCapacity := TELEMETRY_RING_CAP;

  FSettings.AudioEnabled := True;
  FSettings.AudioSampleRate := 44100;
  FSettings.MasterVolume := 0.80;
  FSettings.SFXVolume := 0.85;
  FSettings.AmbientVolume := 0.60;

  FSettings.PanDragThresholdPx := PAN_DRAG_THRESHOLD_PX;
  FSettings.TrackbarDebounceMs := TRACKBAR_DEBOUNCE_MS;
  FSettings.DefaultZoomIndex := DEFAULT_ZOOM_INDEX;

  FSettings.DefaultLayers := [mlContours, mlSlopeHeatmap, mlSunShadows, mlWheelTracks];

  FSettings.AudioDir := DIR_AUDIO;
  FSettings.ConfigDir := DIR_CONFIG;
  FSettings.DataDir := DIR_DATA;
  FSettings.DatabaseFile := FILE_DATABASE;
end;

procedure TConfigManager.InitDefaultRoverSpecs;
begin
  FillChar(FBaseRoverSpecs, SizeOf(TRoverSpecs), 0);
  FBaseRoverSpecs.ModelName := 'RC-6X Pathfinder';

  FBaseRoverSpecs.WheelCount := 6;
  FBaseRoverSpecs.MaxIntegrityPct := 100.0;
  FBaseRoverSpecs.DegradedThresholdPct := CHASSIS_DEGRADED_PCT;
  FBaseRoverSpecs.DegradedMotorPowerMult := CHASSIS_DEGRADED_MULT;
  FBaseRoverSpecs.ActuatorJamIntegrityPct := ACTUATOR_JAM_INT_PCT;
  FBaseRoverSpecs.ActuatorJamTempC := ACTUATOR_JAM_TEMP_C;
  FBaseRoverSpecs.ActuatorRecalSec := ACTUATOR_RECAL_SEC;
  FBaseRoverSpecs.SafeSlopeMaxDeg := SLOPE_SAFE_MAX_DEG;
  FBaseRoverSpecs.HighSlipSlopeMinDeg := SLOPE_HIGH_SLIP_DEG;
  FBaseRoverSpecs.RolloverSlopeDeg := SLOPE_ROLLOVER_DEG;
  FBaseRoverSpecs.MaxDrillSlopeDeg := SLOPE_MAX_DRILL_DEG;

  FBaseRoverSpecs.MinTargetSpeedMps := ROVER_MIN_SPEED_MPS;
  FBaseRoverSpecs.MaxTargetSpeedMps := ROVER_MAX_SPEED_MPS;
  FBaseRoverSpecs.NominalDrivePowerW := ROVER_NOMINAL_DRIVE_W;
  FBaseRoverSpecs.HighSlipWearThresholdPct := SLIP_WEAR_START_PCT;
  FBaseRoverSpecs.WheelWearPer5MinPct := WHEEL_WEAR_PER_5MIN;
  FBaseRoverSpecs.LooseSandQuadSlipDeg := SAND_QUAD_SLIP_DEG;
  FBaseRoverSpecs.RollResBedrock := ROLL_RES_BEDROCK;
  FBaseRoverSpecs.RollResRegolith := ROLL_RES_REGOLITH;
  FBaseRoverSpecs.RollResLooseSand := ROLL_RES_LOOSE_SAND;
  FBaseRoverSpecs.SandSlipReductionPct := 0.0;

  FBaseRoverSpecs.BatteryCapacityWh := BATTERY_DEFAULT_CAP_WH;
  FBaseRoverSpecs.BatteryCriticalPct := BATTERY_CRITICAL_PCT;
  FBaseRoverSpecs.BatteryDeepLossPct := BATTERY_DEEP_LOSS_PCT;
  FBaseRoverSpecs.SolarPeakOutputW := SOLAR_PEAK_OUTPUT_W;
  FBaseRoverSpecs.SolarSlopeBonusMax := SOLAR_SLOPE_BONUS_MAX;
  FBaseRoverSpecs.DustMaxEffLoss := DUST_MAX_EFF_LOSS;
  FBaseRoverSpecs.DustAccumClearPerSol := DUST_ACCUM_CLEAR_SOL;
  FBaseRoverSpecs.DustStormAccumMult := DUST_ACCUM_STORM_MULT;
  FBaseRoverSpecs.DustShedCleanPct := DUST_SHED_CLEAN_PCT;
  FBaseRoverSpecs.DustShedEnergyWh := DUST_SHED_ENERGY_WH;
  FBaseRoverSpecs.DustShedDurationSec := DUST_SHED_DURATION_SEC;
  FBaseRoverSpecs.AvionicsBaseLoadW := AVIONICS_BASE_LOAD_W;
  FBaseRoverSpecs.MaxSystemLoadW := MAX_SYSTEM_LOAD_W;

  FBaseRoverSpecs.MinTempC := TEMP_CORE_MIN_C;
  FBaseRoverSpecs.MaxTempC := TEMP_CORE_MAX_C;
  FBaseRoverSpecs.SafeMinTempC := TEMP_SAFE_MIN_C;
  FBaseRoverSpecs.SafeMaxTempC := TEMP_SAFE_MAX_C;
  FBaseRoverSpecs.DamageLowTempC := TEMP_DAMAGE_LOW_C;
  FBaseRoverSpecs.DamageHighTempC := TEMP_DAMAGE_HIGH_C;
  FBaseRoverSpecs.FatalLowTempC := TEMP_FATAL_LOW_C;
  FBaseRoverSpecs.FatalExposureSec := TEMP_FATAL_LIMIT_SEC;
  FBaseRoverSpecs.StormConvectionMult := STORM_CONVECTION_MULT;
  FBaseRoverSpecs.HeaterL1W := HEATER_L1_W;
  FBaseRoverSpecs.HeaterL2W := HEATER_L2_W;
  FBaseRoverSpecs.PassiveThermalW := 0.0;

  FBaseRoverSpecs.LidarPowerW := LIDAR_POWER_W;
  FBaseRoverSpecs.LidarRangeM := LIDAR_DEFAULT_RANGE_M;
  FBaseRoverSpecs.DrillPowerW := DRILL_POWER_W;
  FBaseRoverSpecs.DrillDurationSec := DRILL_DURATION_SEC;
  FBaseRoverSpecs.SpecPowerW := SPEC_POWER_W;
  FBaseRoverSpecs.SpecDurationSec := SPEC_DURATION_SEC;
  FBaseRoverSpecs.CommRadioPowerW := RADIO_POWER_W;
  FBaseRoverSpecs.MaxUplinkMbPerMin := RADIO_UPLINK_MB_MIN;
  FBaseRoverSpecs.SignalCutoffDbm := RADIO_CUTOFF_DBM;
  FBaseRoverSpecs.MaxScienceMemoryMb := SCIENCE_MEMORY_MAX_MB;
end;

procedure TConfigManager.InitFallbackScenario;
var
  S: TScenarioConfig;
begin
  FillChar(S, SizeOf(TScenarioConfig), 0);
  S.Id := 'SCEN_01_CRATER_BASIN';
  S.SectorIndex := 1;
  S.Title := 'Crater Basin Expedition';
  S.Difficulty := 'Standard';
  S.Description := 'Equatorial dry basin with gentle regolith slopes and low signal latency.';
  S.TerrainSeed := 104829;
  S.MaxSols := 5;
  S.StartSol := 1;
  S.StartHour := 6.5;
  S.CommLatencySec := 3.0;

  S.OrbiterAzimuthDeg := 65.0;
  S.OrbiterCycleHours := 8.0;
  S.OrbiterWindowHours := 4.0;
  S.OrbiterFirstWindowHour := 7.0;

  S.SunMaxElevationDeg := 78.0;
  S.TempDayMaxC := 12.0;
  S.TempNightMinC := -68.0;
  S.DustStormChancePerSol := 0.10;
  S.RadStormChancePerSol := 0.05;
  S.SlopeRoughnessMult := 0.85;
  S.LooseSandCoverage := 0.18;

  S.InitPos := Vec2f(1280.0, 640.0);
  S.InitHeadingDeg := 45.0;
  S.InitBatteryWh := 1150.0;
  S.InitCoreTempC := 18.0;
  S.InitDustPct := 2.0;
  S.InitChassisIntegrityPct := 100.0;

  S.SiteCount := 2;
  S.Sites[0].Id := 'SITE_01';
  S.Sites[0].Name := 'Basalt Rim Outcrop';
  S.Sites[0].SampleType := 'Basaltic Core';
  S.Sites[0].Pos := Vec2f(1350.0, 710.0);
  S.Sites[0].IsPrimary := True;
  S.Sites[0].DrillRequired := True;
  S.Sites[0].DataSizeMB := 95.0;
  S.Sites[0].SciencePoints := 100;

  S.Sites[1].Id := 'SITE_02';
  S.Sites[1].Name := 'Silicate-Iron Deposit';
  S.Sites[1].SampleType := 'Silicate/Fe Core';
  S.Sites[1].Pos := Vec2f(1452.0, 813.0);
  S.Sites[1].IsPrimary := True;
  S.Sites[1].DrillRequired := True;
  S.Sites[1].DataSizeMB := 110.0;
  S.Sites[1].SciencePoints := 120;

  SetLength(FScenarios, 1);
  FScenarios[0] := S;
end;

function TConfigManager.ReadIniFloat(AIni: TIniFile; const ASection, AKey: string;
  ADefault: Double): Double;
var
  Raw: string;
begin
  Raw := Trim(AIni.ReadString(ASection, AKey, ''));
  if (Raw = '') or (not TryStrToFloat(Raw, Result, FInvariantFmt)) then
    Result := ADefault;
end;

procedure TConfigManager.WriteIniFloat(AIni: TIniFile; const ASection, AKey: string;
  AValue: Double);
begin
  AIni.WriteString(ASection, AKey, FloatToStrF(AValue, ffFixed, 10, 2, FInvariantFmt));
end;

function TConfigManager.ZoomPercentToIndex(APercent: Integer): Integer;
var
  I, BestIdx: Integer;
  TargetZoom, Diff, BestDiff: Single;
begin
  TargetZoom := APercent * 0.01;
  BestIdx := DEFAULT_ZOOM_INDEX;
  BestDiff := 1E6;
  for I := 0 to ZOOM_LEVEL_COUNT - 1 do
  begin
    Diff := Abs(ZOOM_LEVELS[I] - TargetZoom);
    if Diff < BestDiff then
    begin
      BestDiff := Diff;
      BestIdx := I;
    end;
  end;
  Result := BestIdx;
end;

function TConfigManager.ZoomIndexToPercent(AIndex: Integer): Integer;
begin
  if (AIndex < 0) or (AIndex >= ZOOM_LEVEL_COUNT) then
    AIndex := DEFAULT_ZOOM_INDEX;
  Result := Round(ZOOM_LEVELS[AIndex] * 100.0);
end;

procedure TConfigManager.ParseSettingsFromIni(const AFileName: string);
var
  Ini: TIniFile;
  Layers: TMapLayerFlags;
begin
  if not FileExists(AFileName) then
    Exit;

  Ini := TIniFile.Create(AFileName);
  try
    FSettings.WindowWidth := EnsureRange(Ini.ReadInteger('Display', 'WindowWidth', FSettings.WindowWidth), 1024, 7680);
    FSettings.WindowHeight := EnsureRange(Ini.ReadInteger('Display', 'WindowHeight', FSettings.WindowHeight), 680, 4320);
    FSettings.Maximized := Ini.ReadBool('Display', 'Maximized', FSettings.Maximized);
    FSettings.TargetFPS := EnsureRange(Ini.ReadInteger('Display', 'TargetFPS', FSettings.TargetFPS), 30, 120);
    FSettings.HighDPIAware := Ini.ReadBool('Display', 'HighDPIAware', FSettings.HighDPIAware);

    FSettings.MapCacheSize := EnsureRange(Ini.ReadInteger('Render', 'MapCacheSize', FSettings.MapCacheSize), 1024, 4096);
    FSettings.ShadowAngleStepDeg := Single(EnsureRange(ReadIniFloat(Ini, 'Render', 'ShadowAngleStepDeg', FSettings.ShadowAngleStepDeg), 0.25, 10.0));
    FSettings.TelemetryGraphHz := EnsureRange(Ini.ReadInteger('Render', 'TelemetryGraphHz', FSettings.TelemetryGraphHz), 1, 10);
    FSettings.HUDUpdateHz := EnsureRange(Ini.ReadInteger('Render', 'HUDUpdateHz', FSettings.HUDUpdateHz), 2, 20);
    FSettings.MaxDustParticles := EnsureRange(Ini.ReadInteger('Render', 'MaxDustParticles', FSettings.MaxDustParticles), 0, MAX_DUST_PARTICLES);
    FSettings.AntialiasVectors := Ini.ReadBool('Render', 'AntialiasVectors', FSettings.AntialiasVectors);

    FSettings.FixedTimestepSec := EnsureRange(ReadIniFloat(Ini, 'Simulation', 'FixedTimestepSec', FSettings.FixedTimestepSec), 0.01, 0.25);
    FSettings.MaxSubstepsPerTick := EnsureRange(Ini.ReadInteger('Simulation', 'MaxSubstepsPerTick', FSettings.MaxSubstepsPerTick), 1, 120);
    FSettings.DefaultScenarioId := Ini.ReadString('Simulation', 'DefaultScenarioId', FSettings.DefaultScenarioId);
    FSettings.TelemetryRingCapacity := EnsureRange(Ini.ReadInteger('Simulation', 'TelemetryRingCapacity', FSettings.TelemetryRingCapacity), 60, TELEMETRY_RING_CAP);

    FSettings.AudioEnabled := Ini.ReadBool('Audio', 'Enabled', FSettings.AudioEnabled);
    FSettings.AudioSampleRate := EnsureRange(Ini.ReadInteger('Audio', 'SampleRate', FSettings.AudioSampleRate), 22050, 96000);
    FSettings.MasterVolume := Single(EnsureRange(ReadIniFloat(Ini, 'Audio', 'MasterVolume', FSettings.MasterVolume), 0.0, 1.0));
    FSettings.SFXVolume := Single(EnsureRange(ReadIniFloat(Ini, 'Audio', 'SFXVolume', FSettings.SFXVolume), 0.0, 1.0));
    FSettings.AmbientVolume := Single(EnsureRange(ReadIniFloat(Ini, 'Audio', 'AmbientVolume', FSettings.AmbientVolume), 0.0, 1.0));

    FSettings.PanDragThresholdPx := EnsureRange(Ini.ReadInteger('Input', 'PanDragThresholdPx', FSettings.PanDragThresholdPx), 2, 24);
    FSettings.TrackbarDebounceMs := EnsureRange(Ini.ReadInteger('Input', 'TrackbarDebounceMs', FSettings.TrackbarDebounceMs), 50, 500);
    FSettings.DefaultZoomIndex := ZoomPercentToIndex(
      Ini.ReadInteger('Input', 'DefaultZoomPercent', ZoomIndexToPercent(FSettings.DefaultZoomIndex))
    );

    Layers := [];
    if Ini.ReadBool('Layers', 'ShowContours', mlContours in FSettings.DefaultLayers) then
      Include(Layers, mlContours);
    if Ini.ReadBool('Layers', 'ShowSlopeHeatmap', mlSlopeHeatmap in FSettings.DefaultLayers) then
      Include(Layers, mlSlopeHeatmap);
    if Ini.ReadBool('Layers', 'ShowSunShadows', mlSunShadows in FSettings.DefaultLayers) then
      Include(Layers, mlSunShadows);
    if Ini.ReadBool('Layers', 'ShowLOSCommBlock', mlLOSBlock in FSettings.DefaultLayers) then
      Include(Layers, mlLOSBlock);
    if Ini.ReadBool('Layers', 'ShowWheelTracks', mlWheelTracks in FSettings.DefaultLayers) then
      Include(Layers, mlWheelTracks);
    FSettings.DefaultLayers := Layers;

    FSettings.AudioDir := IncludeTrailingPathDelimiter(Ini.ReadString('Paths', 'AudioDir', FSettings.AudioDir));
    FSettings.ConfigDir := IncludeTrailingPathDelimiter(Ini.ReadString('Paths', 'ConfigDir', FSettings.ConfigDir));
    FSettings.DataDir := IncludeTrailingPathDelimiter(Ini.ReadString('Paths', 'DataDir', FSettings.DataDir));
    FSettings.DatabaseFile := Ini.ReadString('Paths', 'DatabaseFile', FSettings.DatabaseFile);
  finally
    Ini.Free;
  end;
end;

function TConfigManager.LoadJsonFile(const AFileName: string): TJSONData;
var
  Stream: TFileStream;
begin
  Result := nil;
  if not FileExists(AFileName) then
    Exit;

  Stream := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    try
      Result := GetJSON(Stream);
    except
      Result := nil;
    end;
  finally
    Stream.Free;
  end;
end;

function TConfigManager.LoadAll: Boolean;
var
  OkSettings, OkRover, OkScen: Boolean;
begin
  OkSettings := LoadSettings;
  OkRover := LoadRoverSpecs;
  OkScen := LoadScenarios;
  Result := OkSettings and OkRover and OkScen;
end;

function TConfigManager.LoadSettings: Boolean;
var
  BundledPath, UserPath: string;
begin
  InitDefaultSettings;
  BundledPath := ResolveAppPath(FILE_APP_SETTINGS);
  UserPath := FUserConfigDir + 'app_settings.ini';

  Result := FileExists(BundledPath) or FileExists(UserPath);
  if FileExists(BundledPath) then
    ParseSettingsFromIni(BundledPath);
  if FileExists(UserPath) then
    ParseSettingsFromIni(UserPath);
end;

function TConfigManager.SaveUserSettings: Boolean;
var
  UserPath: string;
  Ini: TIniFile;
begin
  Result := False;
  try
    if not DirectoryExists(FUserConfigDir) then
      ForceDirectories(FUserConfigDir);

    UserPath := FUserConfigDir + 'app_settings.ini';
    Ini := TIniFile.Create(UserPath);
    try
      Ini.WriteInteger('Display', 'WindowWidth', FSettings.WindowWidth);
      Ini.WriteInteger('Display', 'WindowHeight', FSettings.WindowHeight);
      Ini.WriteBool('Display', 'Maximized', FSettings.Maximized);
      Ini.WriteInteger('Display', 'TargetFPS', FSettings.TargetFPS);

      Ini.WriteBool('Audio', 'Enabled', FSettings.AudioEnabled);
      WriteIniFloat(Ini, 'Audio', 'MasterVolume', FSettings.MasterVolume);
      WriteIniFloat(Ini, 'Audio', 'SFXVolume', FSettings.SFXVolume);
      WriteIniFloat(Ini, 'Audio', 'AmbientVolume', FSettings.AmbientVolume);

      Ini.WriteInteger('Input', 'DefaultZoomPercent', ZoomIndexToPercent(FSettings.DefaultZoomIndex));
      Ini.WriteString('Simulation', 'DefaultScenarioId', FSettings.DefaultScenarioId);

      Ini.WriteBool('Layers', 'ShowContours', mlContours in FSettings.DefaultLayers);
      Ini.WriteBool('Layers', 'ShowSlopeHeatmap', mlSlopeHeatmap in FSettings.DefaultLayers);
      Ini.WriteBool('Layers', 'ShowSunShadows', mlSunShadows in FSettings.DefaultLayers);
      Ini.WriteBool('Layers', 'ShowLOSCommBlock', mlLOSBlock in FSettings.DefaultLayers);
      Ini.WriteBool('Layers', 'ShowWheelTracks', mlWheelTracks in FSettings.DefaultLayers);

      Ini.UpdateFile;
      Result := True;
    finally
      Ini.Free;
    end;
  except
    Result := False;
  end;
end;

function TConfigManager.LoadRoverSpecs: Boolean;
var
  Data: TJSONData;
  Root, Obj, SubObj, ResObj: TJSONObject;
  Arr: TJSONArray;
  ItemObj: TJSONObject;
  I: Integer;
begin
  Result := False;
  InitDefaultRoverSpecs;
  FUpgradeCount := 0;

  Data := LoadJsonFile(ResolveAppPath(FILE_ROVER_SPECS));
  if (Data = nil) or (Data.JSONType <> jtObject) then
  begin
    Data.Free;
    Exit;
  end;

  try
    Root := TJSONObject(Data);
    FBaseRoverSpecs.ModelName := JsonGetStr(Root, 'rover_model', FBaseRoverSpecs.ModelName);

    // Chassis parameters (clamped to prevent inverted or fatal-on-spawn thresholds)
    Obj := JsonGetObj(Root, 'chassis');
    if Obj <> nil then
    begin
      FBaseRoverSpecs.WheelCount := EnsureRange(JsonGetInt(Obj, 'wheel_count', FBaseRoverSpecs.WheelCount), 4, 8);
      FBaseRoverSpecs.MaxIntegrityPct := Single(EnsureRange(JsonGetFloat(Obj, 'max_integrity_pct', FBaseRoverSpecs.MaxIntegrityPct), 50.0, 100.0));
      FBaseRoverSpecs.DegradedThresholdPct := Single(EnsureRange(JsonGetFloat(Obj, 'degraded_threshold_pct', FBaseRoverSpecs.DegradedThresholdPct), 10.0, 80.0));
      FBaseRoverSpecs.DegradedMotorPowerMult := Single(EnsureRange(JsonGetFloat(Obj, 'degraded_motor_power_mult', FBaseRoverSpecs.DegradedMotorPowerMult), 1.0, 2.5));
      FBaseRoverSpecs.ActuatorJamIntegrityPct := Single(EnsureRange(JsonGetFloat(Obj, 'actuator_jam_integrity_threshold_pct', FBaseRoverSpecs.ActuatorJamIntegrityPct), 15.0, 90.0));
      FBaseRoverSpecs.ActuatorJamTempC := Single(EnsureRange(JsonGetFloat(Obj, 'actuator_jam_temp_threshold_c', FBaseRoverSpecs.ActuatorJamTempC), -50.0, 10.0));
      FBaseRoverSpecs.ActuatorRecalSec := Single(EnsureRange(JsonGetFloat(Obj, 'actuator_recalibration_minutes', FBaseRoverSpecs.ActuatorRecalSec / 60.0) * 60.0, 60.0, 3600.0));
      FBaseRoverSpecs.SafeSlopeMaxDeg := Single(EnsureRange(JsonGetFloat(Obj, 'safe_slope_max_deg', FBaseRoverSpecs.SafeSlopeMaxDeg), 10.0, 25.0));
      FBaseRoverSpecs.HighSlipSlopeMinDeg := Single(EnsureRange(JsonGetFloat(Obj, 'high_slip_slope_min_deg', FBaseRoverSpecs.HighSlipSlopeMinDeg), FBaseRoverSpecs.SafeSlopeMaxDeg + 1.0, 30.0));
      FBaseRoverSpecs.RolloverSlopeDeg := Single(EnsureRange(JsonGetFloat(Obj, 'rollover_slope_deg', FBaseRoverSpecs.RolloverSlopeDeg), FBaseRoverSpecs.HighSlipSlopeMinDeg + 4.0, 45.0));
      FBaseRoverSpecs.MaxDrillSlopeDeg := Single(EnsureRange(JsonGetFloat(Obj, 'max_drill_slope_deg', FBaseRoverSpecs.MaxDrillSlopeDeg), 5.0, 25.0));
    end;

    // Mobility parameters
    Obj := JsonGetObj(Root, 'mobility');
    if Obj <> nil then
    begin
      FBaseRoverSpecs.MinTargetSpeedMps := Single(EnsureRange(JsonGetFloat(Obj, 'min_target_speed_mps', FBaseRoverSpecs.MinTargetSpeedMps), 0.02, 0.20));
      FBaseRoverSpecs.MaxTargetSpeedMps := Single(EnsureRange(JsonGetFloat(Obj, 'max_target_speed_mps', FBaseRoverSpecs.MaxTargetSpeedMps), FBaseRoverSpecs.MinTargetSpeedMps + 0.05, 0.50));
      FBaseRoverSpecs.NominalDrivePowerW := Single(EnsureRange(JsonGetFloat(Obj, 'nominal_drive_power_w', FBaseRoverSpecs.NominalDrivePowerW), 15.0, 180.0));
      FBaseRoverSpecs.HighSlipWearThresholdPct := Single(EnsureRange(JsonGetFloat(Obj, 'high_slip_wear_threshold_pct', FBaseRoverSpecs.HighSlipWearThresholdPct), 15.0, 80.0));
      FBaseRoverSpecs.WheelWearPer5MinPct := Single(EnsureRange(JsonGetFloat(Obj, 'wheel_wear_pct_per_5min', FBaseRoverSpecs.WheelWearPer5MinPct), 0.1, 10.0));
      FBaseRoverSpecs.LooseSandQuadSlipDeg := Single(EnsureRange(JsonGetFloat(Obj, 'loose_sand_quadratic_slip_deg', FBaseRoverSpecs.LooseSandQuadSlipDeg), 5.0, 25.0));

      ResObj := JsonGetObj(Obj, 'terrain_rolling_resistance');
      if ResObj <> nil then
      begin
        FBaseRoverSpecs.RollResBedrock := Single(EnsureRange(JsonGetFloat(ResObj, 'bedrock', FBaseRoverSpecs.RollResBedrock), 0.5, 3.0));
        FBaseRoverSpecs.RollResRegolith := Single(EnsureRange(JsonGetFloat(ResObj, 'compact_regolith', FBaseRoverSpecs.RollResRegolith), 0.5, 4.0));
        FBaseRoverSpecs.RollResLooseSand := Single(EnsureRange(JsonGetFloat(ResObj, 'loose_sand', FBaseRoverSpecs.RollResLooseSand), 1.0, 5.0));
      end;
    end;

    // Power & Solar parameters
    Obj := JsonGetObj(Root, 'power');
    if Obj <> nil then
    begin
      FBaseRoverSpecs.BatteryCapacityWh := Single(EnsureRange(JsonGetFloat(Obj, 'battery_capacity_wh', FBaseRoverSpecs.BatteryCapacityWh), 400.0, 5000.0));
      FBaseRoverSpecs.BatteryCriticalPct := Single(EnsureRange(JsonGetFloat(Obj, 'battery_critical_threshold_pct', FBaseRoverSpecs.BatteryCriticalPct), 5.0, 30.0));
      FBaseRoverSpecs.BatteryDeepLossPct := Single(EnsureRange(JsonGetFloat(Obj, 'battery_deep_discharge_loss_pct', FBaseRoverSpecs.BatteryDeepLossPct), 0.0, 15.0));
      FBaseRoverSpecs.SolarPeakOutputW := Single(EnsureRange(JsonGetFloat(Obj, 'solar_peak_output_w', FBaseRoverSpecs.SolarPeakOutputW), 50.0, 600.0));
      FBaseRoverSpecs.SolarSlopeBonusMax := Single(EnsureRange(JsonGetFloat(Obj, 'solar_slope_facing_bonus_max', FBaseRoverSpecs.SolarSlopeBonusMax), 0.0, 0.50));
      FBaseRoverSpecs.DustMaxEffLoss := Single(EnsureRange(JsonGetFloat(Obj, 'dust_max_efficiency_loss', FBaseRoverSpecs.DustMaxEffLoss), 0.10, 0.95));
      FBaseRoverSpecs.DustAccumClearPerSol := Single(EnsureRange(JsonGetFloat(Obj, 'dust_clear_accumulation_pct_per_sol', FBaseRoverSpecs.DustAccumClearPerSol), 0.0, 20.0));
      FBaseRoverSpecs.DustStormAccumMult := Single(EnsureRange(JsonGetFloat(Obj, 'dust_storm_accumulation_mult', FBaseRoverSpecs.DustStormAccumMult), 1.0, 10.0));
      FBaseRoverSpecs.DustShedCleanPct := Single(EnsureRange(JsonGetFloat(Obj, 'dust_vibration_clean_pct', FBaseRoverSpecs.DustShedCleanPct), 5.0, 100.0));
      FBaseRoverSpecs.DustShedEnergyWh := Single(EnsureRange(JsonGetFloat(Obj, 'dust_vibration_energy_wh', FBaseRoverSpecs.DustShedEnergyWh), 1.0, 100.0));
      FBaseRoverSpecs.DustShedDurationSec := Single(EnsureRange(JsonGetFloat(Obj, 'dust_vibration_duration_minutes', FBaseRoverSpecs.DustShedDurationSec / 60.0) * 60.0, 60.0, 3600.0));
      FBaseRoverSpecs.AvionicsBaseLoadW := Single(EnsureRange(JsonGetFloat(Obj, 'avionics_base_load_w', FBaseRoverSpecs.AvionicsBaseLoadW), 5.0, 60.0));
      FBaseRoverSpecs.MaxSystemLoadW := Single(EnsureRange(JsonGetFloat(Obj, 'max_system_load_w', FBaseRoverSpecs.MaxSystemLoadW), 100.0, 600.0));
    end;

    // Thermal parameters
    Obj := JsonGetObj(Root, 'thermal');
    if Obj <> nil then
    begin
      FBaseRoverSpecs.MinTempC := Single(EnsureRange(JsonGetFloat(Obj, 'min_temp_c', FBaseRoverSpecs.MinTempC), -100.0, -40.0));
      FBaseRoverSpecs.MaxTempC := Single(EnsureRange(JsonGetFloat(Obj, 'max_temp_c', FBaseRoverSpecs.MaxTempC), 40.0, 100.0));
      FBaseRoverSpecs.SafeMinTempC := Single(EnsureRange(JsonGetFloat(Obj, 'safe_min_temp_c', FBaseRoverSpecs.SafeMinTempC), -40.0, 10.0));
      FBaseRoverSpecs.SafeMaxTempC := Single(EnsureRange(JsonGetFloat(Obj, 'safe_max_temp_c', FBaseRoverSpecs.SafeMaxTempC), 20.0, 65.0));
      FBaseRoverSpecs.DamageLowTempC := Single(EnsureRange(JsonGetFloat(Obj, 'damage_low_temp_c', FBaseRoverSpecs.DamageLowTempC), -60.0, FBaseRoverSpecs.SafeMinTempC));
      FBaseRoverSpecs.DamageHighTempC := Single(EnsureRange(JsonGetFloat(Obj, 'damage_high_temp_c', FBaseRoverSpecs.DamageHighTempC), FBaseRoverSpecs.SafeMaxTempC, 80.0));
      FBaseRoverSpecs.FatalLowTempC := Single(EnsureRange(JsonGetFloat(Obj, 'fatal_low_temp_c', FBaseRoverSpecs.FatalLowTempC), -80.0, FBaseRoverSpecs.DamageLowTempC));
      FBaseRoverSpecs.FatalExposureSec := Single(EnsureRange(JsonGetFloat(Obj, 'fatal_exposure_hours', FBaseRoverSpecs.FatalExposureSec / 3600.0) * 3600.0, 600.0, 28800.0));
      FBaseRoverSpecs.StormConvectionMult := Single(EnsureRange(JsonGetFloat(Obj, 'storm_convection_cooling_mult', FBaseRoverSpecs.StormConvectionMult), 1.0, 5.0));

      SubObj := JsonGetObj(Obj, 'heater_levels_w');
      if SubObj <> nil then
      begin
        FBaseRoverSpecs.HeaterL1W := Single(EnsureRange(JsonGetFloat(SubObj, 'level_1', FBaseRoverSpecs.HeaterL1W), 10.0, 100.0));
        FBaseRoverSpecs.HeaterL2W := Single(EnsureRange(JsonGetFloat(SubObj, 'level_2', FBaseRoverSpecs.HeaterL2W), FBaseRoverSpecs.HeaterL1W, 180.0));
      end;
    end;

    // Subsystems parameters
    Obj := JsonGetObj(Root, 'subsystems');
    if Obj <> nil then
    begin
      SubObj := JsonGetObj(Obj, 'lidar');
      if SubObj <> nil then
      begin
        FBaseRoverSpecs.LidarPowerW := Single(EnsureRange(JsonGetFloat(SubObj, 'power_w', FBaseRoverSpecs.LidarPowerW), 5.0, 60.0));
        FBaseRoverSpecs.LidarRangeM := Single(EnsureRange(JsonGetFloat(SubObj, 'detection_range_m', FBaseRoverSpecs.LidarRangeM), 10.0, 120.0));
      end;

      SubObj := JsonGetObj(Obj, 'core_drill');
      if SubObj <> nil then
      begin
        FBaseRoverSpecs.DrillPowerW := Single(EnsureRange(JsonGetFloat(SubObj, 'power_w', FBaseRoverSpecs.DrillPowerW), 15.0, 150.0));
        FBaseRoverSpecs.DrillDurationSec := Single(EnsureRange(JsonGetFloat(SubObj, 'duration_minutes', FBaseRoverSpecs.DrillDurationSec / 60.0) * 60.0, 60.0, 7200.0));
      end;

      SubObj := JsonGetObj(Obj, 'spectrometer');
      if SubObj <> nil then
      begin
        FBaseRoverSpecs.SpecPowerW := Single(EnsureRange(JsonGetFloat(SubObj, 'power_w', FBaseRoverSpecs.SpecPowerW), 10.0, 100.0));
        FBaseRoverSpecs.SpecDurationSec := Single(EnsureRange(JsonGetFloat(SubObj, 'duration_minutes', FBaseRoverSpecs.SpecDurationSec / 60.0) * 60.0, 60.0, 7200.0));
      end;

      SubObj := JsonGetObj(Obj, 'comm_radio');
      if SubObj <> nil then
      begin
        FBaseRoverSpecs.CommRadioPowerW := Single(EnsureRange(JsonGetFloat(SubObj, 'power_w', FBaseRoverSpecs.CommRadioPowerW), 15.0, 180.0));
        FBaseRoverSpecs.MaxUplinkMbPerMin := Single(EnsureRange(JsonGetFloat(SubObj, 'max_uplink_mb_per_min', FBaseRoverSpecs.MaxUplinkMbPerMin), 0.2, 20.0));
        FBaseRoverSpecs.SignalCutoffDbm := Single(EnsureRange(JsonGetFloat(SubObj, 'signal_cutoff_dbm', FBaseRoverSpecs.SignalCutoffDbm), -120.0, -70.0));
      end;

      SubObj := JsonGetObj(Obj, 'storage');
      if SubObj <> nil then
        FBaseRoverSpecs.MaxScienceMemoryMb := Single(EnsureRange(JsonGetFloat(SubObj, 'max_science_memory_mb', FBaseRoverSpecs.MaxScienceMemoryMb), 128.0, 4096.0));
    end;

    // Upgrades catalog
    Arr := JsonGetArr(Root, 'upgrades');
    if Arr <> nil then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        if FUpgradeCount >= MAX_UPGRADES_CATALOG then
          Break;
        if Arr.Items[I].JSONType <> jtObject then
          Continue;

        ItemObj := TJSONObject(Arr.Items[I]);
        FillChar(FUpgrades[FUpgradeCount], SizeOf(TUpgradeItem), 0);
        FUpgrades[FUpgradeCount].Id := JsonGetStr(ItemObj, 'id', '');
        FUpgrades[FUpgradeCount].DisplayName := JsonGetStr(ItemObj, 'name', '');
        FUpgrades[FUpgradeCount].ResearchCost := EnsureRange(JsonGetInt(ItemObj, 'research_cost', 100), 0, 10000);
        FUpgrades[FUpgradeCount].EffectKey := JsonGetStr(ItemObj, 'effect_key', '');
        FUpgrades[FUpgradeCount].EffectValue := Single(JsonGetFloat(ItemObj, 'effect_value', 0.0));
        FUpgrades[FUpgradeCount].IsUnlocked := False;
        Inc(FUpgradeCount);
      end;
    end;

    Result := True;
  finally
    Data.Free;
  end;
end;

function TConfigManager.LoadScenarios: Boolean;
var
  Data: TJSONData;
  Root, ScenObj, SubObj, SiteObj: TJSONObject;
  ScenArr, SiteArr: TJSONArray;
  I, J, ValidCount: Integer;
  HasPrimary: Boolean;
  S: TScenarioConfig;
begin
  Result := False;
  SetLength(FScenarios, 0);

  Data := LoadJsonFile(ResolveAppPath(FILE_SCENARIOS));
  if (Data = nil) or (Data.JSONType <> jtObject) then
  begin
    Data.Free;
    InitFallbackScenario;
    Exit;
  end;

  try
    Root := TJSONObject(Data);
    ScenArr := JsonGetArr(Root, 'scenarios');
    if (ScenArr = nil) or (ScenArr.Count = 0) then
    begin
      InitFallbackScenario;
      Exit;
    end;

    SetLength(FScenarios, ScenArr.Count);
    ValidCount := 0;

    for I := 0 to ScenArr.Count - 1 do
    begin
      if ScenArr.Items[I].JSONType <> jtObject then
        Continue;

      ScenObj := TJSONObject(ScenArr.Items[I]);
      FillChar(S, SizeOf(TScenarioConfig), 0);

      S.Id := JsonGetStr(ScenObj, 'id', Format('SCEN_%2.2d', [I + 1]));
      S.SectorIndex := JsonGetInt(ScenObj, 'sector_index', I + 1);
      S.Title := JsonGetStr(ScenObj, 'title', 'Unnamed Sector');
      S.Difficulty := JsonGetStr(ScenObj, 'difficulty', 'Standard');
      S.Description := JsonGetStr(ScenObj, 'description', '');
      S.TerrainSeed := JsonGetUInt(ScenObj, 'terrain_seed', 104829 + Cardinal(I * 1013));
      S.MaxSols := EnsureRange(JsonGetInt(ScenObj, 'max_sols', 5), 1, 30);
      S.StartSol := EnsureRange(JsonGetInt(ScenObj, 'start_sol', 1), 1, S.MaxSols);
      S.StartHour := EnsureRange(JsonGetFloat(ScenObj, 'start_hour', 6.5), 0.0, SOL_DURATION_HOURS - 0.1);
      S.CommLatencySec := Single(EnsureRange(JsonGetFloat(ScenObj, 'comm_latency_sec', 3.0), 0.0, 60.0));

      // Orbiter parameters
      SubObj := JsonGetObj(ScenObj, 'orbiter');
      if SubObj <> nil then
      begin
        S.OrbiterAzimuthDeg := Single(JsonGetFloat(SubObj, 'azimuth_deg', 65.0));
        S.OrbiterCycleHours := EnsureRange(JsonGetFloat(SubObj, 'cycle_hours', 8.0), 2.0, SOL_DURATION_HOURS);
        S.OrbiterWindowHours := EnsureRange(JsonGetFloat(SubObj, 'window_duration_hours', 4.0), 0.5, S.OrbiterCycleHours);
        S.OrbiterFirstWindowHour := EnsureRange(JsonGetFloat(SubObj, 'first_window_hour', 7.0), 0.0, SOL_DURATION_HOURS);
      end
      else
      begin
        S.OrbiterAzimuthDeg := 65.0;
        S.OrbiterCycleHours := 8.0;
        S.OrbiterWindowHours := 4.0;
        S.OrbiterFirstWindowHour := 7.0;
      end;

      // Environment parameters (ensure TempDayMaxC > TempNightMinC)
      SubObj := JsonGetObj(ScenObj, 'environment');
      if SubObj <> nil then
      begin
        S.SunMaxElevationDeg := Single(EnsureRange(JsonGetFloat(SubObj, 'sun_max_elevation_deg', 75.0), 15.0, 90.0));
        S.TempNightMinC := Single(EnsureRange(JsonGetFloat(SubObj, 'temp_night_min_c', -68.0), -110.0, 10.0));
        S.TempDayMaxC := Single(EnsureRange(JsonGetFloat(SubObj, 'temp_day_max_c', 12.0), S.TempNightMinC + 5.0, 45.0));
        S.DustStormChancePerSol := Single(EnsureRange(JsonGetFloat(SubObj, 'dust_storm_chance_per_sol', 0.10), 0.0, 1.0));
        S.RadStormChancePerSol := Single(EnsureRange(JsonGetFloat(SubObj, 'radiation_storm_chance_per_sol', 0.05), 0.0, 1.0));
        S.SlopeRoughnessMult := Single(EnsureRange(JsonGetFloat(SubObj, 'slope_roughness_mult', 1.0), 0.4, 2.0));
        S.LooseSandCoverage := Single(EnsureRange(JsonGetFloat(SubObj, 'loose_sand_coverage', 0.20), 0.0, 0.85));
      end
      else
      begin
        S.SunMaxElevationDeg := 75.0;
        S.TempDayMaxC := 12.0;
        S.TempNightMinC := -68.0;
        S.DustStormChancePerSol := 0.10;
        S.RadStormChancePerSol := 0.05;
        S.SlopeRoughnessMult := 1.0;
        S.LooseSandCoverage := 0.20;
      end;

      // Initial rover state (clamped so player never spawns already failed)
      SubObj := JsonGetObj(ScenObj, 'rover_initial');
      if SubObj <> nil then
      begin
        S.InitPos.X := Single(EnsureRange(JsonGetFloat(SubObj, 'x', 1024.0), 32.0, MAP_MAX_COORD - 32.0));
        S.InitPos.Y := Single(EnsureRange(JsonGetFloat(SubObj, 'y', 1024.0), 32.0, MAP_MAX_COORD - 32.0));
        S.InitHeadingDeg := Single(JsonGetFloat(SubObj, 'heading_deg', 45.0));
        S.InitBatteryWh := Single(EnsureRange(JsonGetFloat(SubObj, 'battery_wh', BATTERY_DEFAULT_CAP_WH), 250.0, 3000.0));
        S.InitCoreTempC := Single(EnsureRange(JsonGetFloat(SubObj, 'core_temp_c', 18.0), TEMP_SAFE_MIN_C, TEMP_SAFE_MAX_C));
        S.InitDustPct := Single(EnsureRange(JsonGetFloat(SubObj, 'dust_pct', 0.0), 0.0, 80.0));
        S.InitChassisIntegrityPct := Single(EnsureRange(JsonGetFloat(SubObj, 'chassis_integrity_pct', 100.0), 25.0, 100.0));
      end
      else
      begin
        S.InitPos := Vec2f(1024.0, 1024.0);
        S.InitHeadingDeg := 45.0;
        S.InitBatteryWh := BATTERY_DEFAULT_CAP_WH;
        S.InitCoreTempC := 18.0;
        S.InitDustPct := 0.0;
        S.InitChassisIntegrityPct := 100.0;
      end;

      // Science target sites
      S.SiteCount := 0;
      HasPrimary := False;
      SiteArr := JsonGetArr(ScenObj, 'science_targets');
      if SiteArr <> nil then
      begin
        for J := 0 to SiteArr.Count - 1 do
        begin
          if S.SiteCount >= MAX_SCIENCE_SITES then
            Break;
          if SiteArr.Items[J].JSONType <> jtObject then
            Continue;

          SiteObj := TJSONObject(SiteArr.Items[J]);
          FillChar(S.Sites[S.SiteCount], SizeOf(TScienceSite), 0);
          S.Sites[S.SiteCount].Id := JsonGetStr(SiteObj, 'id', Format('SITE_%2.2d', [J + 1]));
          S.Sites[S.SiteCount].Name := JsonGetStr(SiteObj, 'name', 'Geology Target');
          S.Sites[S.SiteCount].SampleType := JsonGetStr(SiteObj, 'sample_type', 'Core Sample');
          S.Sites[S.SiteCount].Pos.X := Single(EnsureRange(JsonGetFloat(SiteObj, 'x', 1024.0), 32.0, MAP_MAX_COORD - 32.0));
          S.Sites[S.SiteCount].Pos.Y := Single(EnsureRange(JsonGetFloat(SiteObj, 'y', 1024.0), 32.0, MAP_MAX_COORD - 32.0));
          S.Sites[S.SiteCount].IsPrimary := JsonGetBool(SiteObj, 'is_primary', True);
          if S.Sites[S.SiteCount].IsPrimary then
            HasPrimary := True;
          S.Sites[S.SiteCount].DrillRequired := JsonGetBool(SiteObj, 'drill_required', True);
          S.Sites[S.SiteCount].DataSizeMB := Single(EnsureRange(JsonGetFloat(SiteObj, 'data_size_mb', 100.0), 10.0, 512.0));
          S.Sites[S.SiteCount].SciencePoints := Max(10, JsonGetInt(SiteObj, 'science_points', 100));
          Inc(S.SiteCount);
        end;
      end;

      // Guarantee every scenario with targets has at least one primary mission objective
      if (S.SiteCount > 0) and (not HasPrimary) then
        S.Sites[0].IsPrimary := True;

      FScenarios[ValidCount] := S;
      Inc(ValidCount);
    end;

    SetLength(FScenarios, ValidCount);
    if ValidCount = 0 then
      InitFallbackScenario
    else
      Result := True;
  finally
    Data.Free;
  end;
end;

function TConfigManager.BuildEffectiveRoverSpecs(const AUpgrades: array of TUpgradeItem): TRoverSpecs;
var
  I: Integer;
  Key: string;
begin
  Result := FBaseRoverSpecs;
  for I := Low(AUpgrades) to High(AUpgrades) do
  begin
    if not AUpgrades[I].IsUnlocked then
      Continue;

    Key := LowerCase(Trim(AUpgrades[I].EffectKey));
    if Key = 'battery_capacity_wh' then
      Result.BatteryCapacityWh := Max(Result.BatteryCapacityWh, AUpgrades[I].EffectValue)
    else if Key = 'sand_slip_reduction_pct' then
      Result.SandSlipReductionPct := EnsureRange(Max(Result.SandSlipReductionPct, AUpgrades[I].EffectValue), 0.0, 50.0)
    else if Key = 'passive_thermal_w' then
      Result.PassiveThermalW := Max(Result.PassiveThermalW, AUpgrades[I].EffectValue)
    else if Key = 'max_uplink_mb_per_min' then
      Result.MaxUplinkMbPerMin := Max(Result.MaxUplinkMbPerMin, AUpgrades[I].EffectValue)
    else if Key = 'lidar_detection_range_m' then
      Result.LidarRangeM := Max(Result.LidarRangeM, AUpgrades[I].EffectValue);
  end;
end;

function TConfigManager.FindScenarioById(const AId: string; out AScenario: TScenarioConfig): Boolean;
var
  Idx: Integer;
begin
  Idx := IndexOfScenario(AId);
  if Idx >= 0 then
  begin
    AScenario := FScenarios[Idx];
    Result := True;
  end
  else
  begin
    FillChar(AScenario, SizeOf(TScenarioConfig), 0);
    Result := False;
  end;
end;

function TConfigManager.IndexOfScenario(const AId: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Length(FScenarios) - 1 do
    if SameText(FScenarios[I].Id, AId) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function TConfigManager.ResolveAppPath(const ARelPath: string): string;
begin
  if (Length(ARelPath) >= 2) and ((ARelPath[2] = ':') or ((ARelPath[1] = '\') and (ARelPath[2] = '\'))) then
    Result := ARelPath
  else
    Result := FAppDir + ARelPath;
end;

function TConfigManager.GetAudioFilePath(const AFileName: string): string;
begin
  Result := ResolveAppPath(FSettings.AudioDir) + AFileName;
end;

function TConfigManager.GetWritableDatabasePath: string;
begin
  // Store active mutable SQLite database in %LOCALAPPDATA% to avoid Program Files UAC failures
  Result := FUserConfigDir + ExtractFileName(FSettings.DatabaseFile);
end;

function TConfigManager.GetBundledDatabasePath: string;
begin
  Result := ResolveAppPath(FSettings.DatabaseFile);
end;

function TConfigManager.GetSchemaSqlPath: string;
begin
  Result := ResolveAppPath(FILE_SCHEMA_SQL);
end;

function TConfigManager.GetScenarioCount: Integer; inline;
begin
  Result := Length(FScenarios);
end;

function TConfigManager.GetScenario(AIndex: Integer): TScenarioConfig;
begin
  if (AIndex >= 0) and (AIndex < Length(FScenarios)) then
    Result := FScenarios[AIndex]
  else
    FillChar(Result, SizeOf(TScenarioConfig), 0);
end;

function TConfigManager.GetUpgrade(AIndex: Integer): TUpgradeItem;
begin
  if (AIndex >= 0) and (AIndex < FUpgradeCount) then
    Result := FUpgrades[AIndex]
  else
    FillChar(Result, SizeOf(TUpgradeItem), 0);
end;

end.
