unit uAnomalyManager;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uTerrainMap;

type
  { Deterministic event & impact flags emitted by a single anomaly manager tick. }
  TAnomalyStepResult = record
    DustStormStarted: Boolean;
    DustStormEnded: Boolean;

    RadWarningStarted: Boolean;
    RadBlackoutStarted: Boolean;
    RadBlackoutEnded: Boolean;
    RadDataCorrupted: Boolean;
    RadCorruptedMB: Single;
    RadCommandDropChance: Single;   // Non-zero when unshielded rover suffers queue corruption

    ActuatorJammedNow: Boolean;
    ActuatorJamDirSign: Single;     // -1.0 (left lock) or +1.0 (right lock)

    HazardsDetectedNow: Integer;
    LastDetectedKind: THazardType;
    HitHiddenRock: Boolean;
    RockDamagePct: Single;
    HitSoftSand: Boolean;
    SandSlipSpikePct: Single;
  end;

  { Operational anomaly & micro-hazard controller for the simulation worker thread.
    Manages regional dust storms, solar radiation storms (warning + blackout + corruption),
    cold/worn steering actuator jams, and LiDAR-detectable hidden rocks / soft sand pockets.
    Uses a private Xorshift32 PRNG and fixed-size arrays for thread-safe zero-allocation
    execution on Windows 32-bit. }
  TAnomalyManager = class
  private
    FSpecs: TRoverSpecs;
    FScenario: TScenarioConfig;
    FRngState: Cardinal;

    FHazardCount: Integer;
    FHazards: array[0..MAX_HIDDEN_HAZARDS - 1] of THiddenHazard;

    // Timestep-independent accumulators and storm cooldowns (simulation seconds)
    FWeatherCheckAccumSec: Single;
    FDustStormCooldownSec: Single;
    FDustyTailRemSec: Single;

    FRadCheckAccumSec: Single;
    FRadStormCooldownSec: Single;
    FRadCorruptionApplied: Boolean;

    FActuatorCheckAccumSec: Single;
    FActuatorGraceSec: Single;

    // Private deterministic Xorshift32 PRNG (thread-safe, isolated from System.RandSeed)
    function NextRand: Cardinal; inline;
    function RandFloat: Single; inline;
    function RandRange(AMin, AMax: Single): Single; inline;

    function IsClearOfKeyLocations(const APos: TVec2f): Boolean;
    procedure GenerateHiddenHazards(ATerrain: TTerrainMap);

    procedure UpdateLidarDetection(const ARover: TRoverTelemetry;
      var ARes: TAnomalyStepResult);
    procedure CheckHazardCollisions(var ARover: TRoverTelemetry;
      var ARes: TAnomalyStepResult);
    procedure UpdateDustStorm(var AEnv: TEnvTelemetry; ADtSec: Single;
      var ARes: TAnomalyStepResult);
    procedure UpdateRadiationStorm(var ARover: TRoverTelemetry;
      var AEnv: TEnvTelemetry; ADtSec: Single; var ARes: TAnomalyStepResult);
    procedure UpdateActuatorJam(var ARover: TRoverTelemetry; ADtSec: Single;
      var ARes: TAnomalyStepResult);

    function GetHazard(AIndex: Integer): THiddenHazard; inline;
  public
    constructor Create;

    { Resets all timers/cooldowns and procedurally places hidden micro-hazards. }
    procedure Reset(ATerrain: TTerrainMap; const ASpecs: TRoverSpecs;
      const AScenario: TScenarioConfig);
    { Updates hardware specifications (e.g., extended-range 45m LiDAR upgrade). }
    procedure ApplySpecs(const ASpecs: TRoverSpecs);

    { Advances weather storms, radiation events, actuator jam checks, LiDAR cone sweeps,
      and micro-hazard collision detection by one fixed timestep (ADtSec). }
    procedure Step(var ARover: TRoverTelemetry; var AEnv: TEnvTelemetry;
      ADtSec: Single; out ARes: TAnomalyStepResult);

    { Releases a steering actuator jam after recalibration and grants brief immunity. }
    procedure NotifyActuatorRecalibrated(var ARover: TRoverTelemetry);

    { Copies hidden hazard states into a simulation snapshot for Layer 3/4 rendering. }
    procedure ExportToSnapshot(var ASnap: TSimSnapshot); inline;

    property HazardCount: Integer read FHazardCount;
    property Hazards[AIndex: Integer]: THiddenHazard read GetHazard;
  end;

implementation

const
  DEG_TO_RAD              = Pi / 180.0;
  WEATHER_CHECK_STEP_SEC  = 3600.0;  // Roll regional weather events once per sim hour
  RAD_CHECK_STEP_SEC      = 3600.0;  // Roll solar radiation events once per sim hour
  ACTUATOR_CHECK_STEP_SEC = 60.0;    // Evaluate cold/worn steering jam once per sim minute

  DUST_STORM_COOLDOWN_SEC = 43200.0; // Minimum 12 sim hours between regional dust storms
  RAD_STORM_COOLDOWN_SEC  = 57600.0; // Minimum 16 sim hours between radiation storms
  ACTUATOR_GRACE_SEC      = 3600.0;  // 1 sim hour grace after successful recalibration

  START_SAFE_RADIUS_M     = 38.0;
  SITE_SAFE_RADIUS_M      = 24.0;
  HAZARD_MIN_SPACING_M    = 22.0;

{ TAnomalyManager }

constructor TAnomalyManager.Create;
begin
  inherited Create;
  FillChar(FSpecs, SizeOf(TRoverSpecs), 0);
  FillChar(FScenario, SizeOf(TScenarioConfig), 0);
  FillChar(FHazards, SizeOf(FHazards), 0);
  FHazardCount := 0;
  FRngState := $A5A51357;
end;

function TAnomalyManager.NextRand: Cardinal; inline;
var
  X: Cardinal;
begin
  X := FRngState;
  X := X xor (X shl 13);
  X := X xor (X shr 17);
  X := X xor (X shl 5);
  FRngState := X;
  Result := X;
end;

function TAnomalyManager.RandFloat: Single; inline;
begin
  Result := Single(NextRand and $00FFFFFF) * (1.0 / 16777216.0);
end;

function TAnomalyManager.RandRange(AMin, AMax: Single): Single; inline;
begin
  Result := AMin + (AMax - AMin) * RandFloat;
end;

function TAnomalyManager.IsClearOfKeyLocations(const APos: TVec2f): Boolean;
var
  I: Integer;
begin
  Result := False;

  // Keep landing zone clear of hidden hazards
  if Vec2fDist(APos, FScenario.InitPos) < START_SAFE_RADIUS_M then
    Exit;

  // Keep science target drill pads clear
  for I := 0 to FScenario.SiteCount - 1 do
    if Vec2fDist(APos, FScenario.Sites[I].Pos) < SITE_SAFE_RADIUS_M then
      Exit;

  // Avoid overlapping multiple hazards in the same spot
  for I := 0 to FHazardCount - 1 do
    if Vec2fDist(APos, FHazards[I].Pos) < HAZARD_MIN_SPACING_M then
      Exit;

  Result := True;
end;

procedure TAnomalyManager.GenerateHiddenHazards(ATerrain: TTerrainMap);
var
  TargetCount, CorridorCount, Attempts, SiteIdx: Integer;
  T, Spread, Ang, Dist: Single;
  CandPos: TVec2f;
  Surf: TTerrainSurface;
  SlopeDeg: Single;
  Kind: THazardType;
begin
  FHazardCount := 0;
  FillChar(FHazards, SizeOf(FHazards), 0);

  // Scale hazard density with campaign sector index while staying within fixed array cap
  TargetCount := Min(MAX_HIDDEN_HAZARDS, Max(1, 24 + FScenario.SectorIndex * 8));
  CorridorCount := Min(TargetCount div 2, FScenario.SiteCount * 5);

  // 1. Place tactical hazards along plausible routes between landing site and science targets
  Attempts := 0;
  while (FHazardCount < CorridorCount) and (Attempts < CorridorCount * 16) do
  begin
    Inc(Attempts);
    if FScenario.SiteCount <= 0 then
      Break;

    SiteIdx := Integer(NextRand mod Cardinal(FScenario.SiteCount));
    T := RandRange(0.18, 0.85);
    Ang := RandRange(0.0, 2.0 * Pi);
    Spread := RandRange(12.0, 110.0);

    CandPos.X := EnsureRange(
      FScenario.InitPos.X + (FScenario.Sites[SiteIdx].Pos.X - FScenario.InitPos.X) * T + Cos(Ang) * Spread,
      40.0, MAP_MAX_COORD - 40.0
    );
    CandPos.Y := EnsureRange(
      FScenario.InitPos.Y + (FScenario.Sites[SiteIdx].Pos.Y - FScenario.InitPos.Y) * T + Sin(Ang) * Spread,
      40.0, MAP_MAX_COORD - 40.0
    );

    if not IsClearOfKeyLocations(CandPos) then
      Continue;

    if (ATerrain <> nil) and ATerrain.IsGenerated then
    begin
      SlopeDeg := ATerrain.GetSlopeDeg(CandPos.X, CandPos.Y);
      if SlopeDeg >= FSpecs.RolloverSlopeDeg - 3.0 then
        Continue;
      Surf := ATerrain.GetSurface(CandPos.X, CandPos.Y);
      if Surf = tsLooseSand then
        Kind := htSoftSandPocket
      else if (Surf = tsBedrock) or (RandFloat < 0.55) then
        Kind := htHiddenRock
      else
        Kind := htSoftSandPocket;
    end
    else
    begin
      if RandFloat < 0.50 then
        Kind := htHiddenRock
      else
        Kind := htSoftSandPocket;
    end;

    FHazards[FHazardCount].Pos := CandPos;
    FHazards[FHazardCount].Kind := Kind;
    if Kind = htSoftSandPocket then
      FHazards[FHazardCount].RadiusM := RandRange(6.0, 9.5)
    else
      FHazards[FHazardCount].RadiusM := RandRange(4.0, 6.5);
    FHazards[FHazardCount].Detected := False;
    FHazards[FHazardCount].Triggered := False;
    Inc(FHazardCount);
  end;

  // 2. Scatter remaining micro-hazards across the wider operational basin
  Attempts := 0;
  while (FHazardCount < TargetCount) and (Attempts < TargetCount * 14) do
  begin
    Inc(Attempts);
    Dist := RandRange(80.0, 820.0);
    Ang := RandRange(0.0, 2.0 * Pi);
    CandPos.X := EnsureRange(FScenario.InitPos.X + Cos(Ang) * Dist, 40.0, MAP_MAX_COORD - 40.0);
    CandPos.Y := EnsureRange(FScenario.InitPos.Y + Sin(Ang) * Dist, 40.0, MAP_MAX_COORD - 40.0);

    if not IsClearOfKeyLocations(CandPos) then
      Continue;

    if (ATerrain <> nil) and ATerrain.IsGenerated then
    begin
      if ATerrain.GetSlopeDeg(CandPos.X, CandPos.Y) >= FSpecs.RolloverSlopeDeg - 3.0 then
        Continue;
      Surf := ATerrain.GetSurface(CandPos.X, CandPos.Y);
      if Surf = tsLooseSand then
        Kind := htSoftSandPocket
      else if Surf = tsBedrock then
        Kind := htHiddenRock
      else if RandFloat < 0.50 then
        Kind := htHiddenRock
      else
        Kind := htSoftSandPocket;
    end
    else
    begin
      if RandFloat < 0.50 then
        Kind := htHiddenRock
      else
        Kind := htSoftSandPocket;
    end;

    FHazards[FHazardCount].Pos := CandPos;
    FHazards[FHazardCount].Kind := Kind;
    if Kind = htSoftSandPocket then
      FHazards[FHazardCount].RadiusM := RandRange(6.0, 9.5)
    else
      FHazards[FHazardCount].RadiusM := RandRange(4.0, 6.5);
    FHazards[FHazardCount].Detected := False;
    FHazards[FHazardCount].Triggered := False;
    Inc(FHazardCount);
  end;
end;

procedure TAnomalyManager.Reset(ATerrain: TTerrainMap; const ASpecs: TRoverSpecs;
  const AScenario: TScenarioConfig);
begin
  FSpecs := ASpecs;
  FScenario := AScenario;

  // Mix terrain seed with constant salt so anomaly stream differs from heightfield noise
  FRngState := AScenario.TerrainSeed xor $A5A51357;
  if FRngState = 0 then
    FRngState := $6D2B79F5;

  FWeatherCheckAccumSec := 0.0;
  // Brief opening grace period (4 sim hours) so players can orient before major storms
  FDustStormCooldownSec := 14400.0;
  FDustyTailRemSec := 0.0;

  FRadCheckAccumSec := 0.0;
  FRadStormCooldownSec := 18000.0;
  FRadCorruptionApplied := False;

  FActuatorCheckAccumSec := 0.0;
  FActuatorGraceSec := 0.0;

  GenerateHiddenHazards(ATerrain);
end;

procedure TAnomalyManager.ApplySpecs(const ASpecs: TRoverSpecs);
begin
  FSpecs := ASpecs;
end;

procedure TAnomalyManager.UpdateLidarDetection(const ARover: TRoverTelemetry;
  var ARes: TAnomalyStepResult);
var
  I: Integer;
  RangeM, RangeSq, HeadingRad, FwdX, FwdY, CosHalfFov: Single;
  DX, DY, DistSq, InvDist, DotFwd: Single;
begin
  // LiDAR requires active sensor switch and non-hibernating operational power mode
  if (not ARover.LidarEnabled) or
     (not (ARover.PowerMode in [pmExploration, pmPowerSave])) or
     (ARover.State in [rsHibernating, rsFailed]) then
    Exit;

  RangeM := Max(5.0, FSpecs.LidarRangeM);
  RangeSq := RangeM * RangeM;

  HeadingRad := ARover.HeadingDeg * DEG_TO_RAD;
  FwdX := Sin(HeadingRad);
  FwdY := Cos(HeadingRad);
  CosHalfFov := Cos(LIDAR_FOV_HALF_DEG * DEG_TO_RAD);

  for I := 0 to FHazardCount - 1 do
  begin
    if FHazards[I].Detected then
      Continue;

    DX := FHazards[I].Pos.X - ARover.Pos.X;
    DY := FHazards[I].Pos.Y - ARover.Pos.Y;
    DistSq := DX * DX + DY * DY;

    if (DistSq > RangeSq) or (DistSq < 0.0001) then
      Continue;

    InvDist := 1.0 / Sqrt(DistSq);
    DotFwd := (DX * FwdX + DY * FwdY) * InvDist;

    if DotFwd >= CosHalfFov then
    begin
      FHazards[I].Detected := True;
      Inc(ARes.HazardsDetectedNow);
      ARes.LastDetectedKind := FHazards[I].Kind;
    end;
  end;
end;

procedure TAnomalyManager.CheckHazardCollisions(var ARover: TRoverTelemetry;
  var ARes: TAnomalyStepResult);
var
  I: Integer;
  DX, DY, DistSq, HitRadiusSq: Single;
begin
  if (ARover.State <> rsMoving) or (ARover.ActualSpeedMps <= 0.0005) then
    Exit;

  for I := 0 to FHazardCount - 1 do
  begin
    if FHazards[I].Triggered then
      Continue;

    DX := FHazards[I].Pos.X - ARover.Pos.X;
    DY := FHazards[I].Pos.Y - ARover.Pos.Y;
    DistSq := DX * DX + DY * DY;
    HitRadiusSq := Sqr(FHazards[I].RadiusM);

    if DistSq <= HitRadiusSq then
    begin
      FHazards[I].Triggered := True;

      // Full damage or slip spike occurs only when driven over undetected (LiDAR off/missed)
      if not FHazards[I].Detected then
      begin
        FHazards[I].Detected := True;
        case FHazards[I].Kind of
          htHiddenRock:
            begin
              ARover.ChassisIntegrityPct := Max(0.0, ARover.ChassisIntegrityPct - HAZARD_ROCK_DAMAGE_PCT);
              ARes.HitHiddenRock := True;
              ARes.RockDamagePct := HAZARD_ROCK_DAMAGE_PCT;
            end;
          htSoftSandPocket:
            begin
              ARes.HitSoftSand := True;
              ARes.SandSlipSpikePct := HAZARD_SAND_SLIP_SPIKE;
            end;
        end;
      end;
    end;
  end;
end;

procedure TAnomalyManager.UpdateDustStorm(var AEnv: TEnvTelemetry; ADtSec: Single;
  var ARes: TAnomalyStepResult);
var
  HourlyProb: Single;
begin
  if AEnv.Weather = wsDustStorm then
  begin
    AEnv.DustStormRemSec := AEnv.DustStormRemSec - ADtSec;
    if AEnv.DustStormRemSec <= 0.0 then
    begin
      AEnv.DustStormRemSec := 0.0;
      AEnv.Weather := wsDusty;
      FDustyTailRemSec := RandRange(1800.0, 3600.0); // 30..60 min settling dust haze
      FDustStormCooldownSec := DUST_STORM_COOLDOWN_SEC;
      ARes.DustStormEnded := True;
    end;
    Exit;
  end;

  if AEnv.Weather = wsDusty then
  begin
    FDustyTailRemSec := FDustyTailRemSec - ADtSec;
    if FDustyTailRemSec <= 0.0 then
    begin
      FDustyTailRemSec := 0.0;
      AEnv.Weather := wsClear;
    end;
    Exit;
  end;

  if FDustStormCooldownSec > 0.0 then
  begin
    FDustStormCooldownSec := Max(0.0, FDustStormCooldownSec - ADtSec);
    Exit;
  end;

  FWeatherCheckAccumSec := FWeatherCheckAccumSec + ADtSec;
  if FWeatherCheckAccumSec >= WEATHER_CHECK_STEP_SEC then
  begin
    FWeatherCheckAccumSec := FWeatherCheckAccumSec - WEATHER_CHECK_STEP_SEC;
    if FScenario.DustStormChancePerSol > 0.0 then
    begin
      HourlyProb := EnsureRange(FScenario.DustStormChancePerSol / SOL_DURATION_HOURS, 0.0, 0.25);
      if RandFloat < HourlyProb then
      begin
        AEnv.Weather := wsDustStorm;
        AEnv.DustStormRemSec := RandRange(DUST_STORM_MIN_HRS, DUST_STORM_MAX_HRS) * 3600.0;
        ARes.DustStormStarted := True;
      end;
    end;
  end;
end;

procedure TAnomalyManager.UpdateRadiationStorm(var ARover: TRoverTelemetry;
  var AEnv: TEnvTelemetry; ADtSec: Single; var ARes: TAnomalyStepResult);
var
  HourlyProb, LostMB: Single;
begin
  // Phase 1: 20-minute early warning countdown before solar proton blackout
  if AEnv.RadWarningActive then
  begin
    AEnv.RadEventRemSec := AEnv.RadEventRemSec - ADtSec;
    if AEnv.RadEventRemSec <= 0.0 then
    begin
      AEnv.RadWarningActive := False;
      AEnv.RadBlackoutActive := True;
      AEnv.RadEventRemSec := RandRange(RAD_STORM_MIN_SEC, RAD_STORM_MAX_SEC);
      FRadCorruptionApplied := False;
      ARes.RadBlackoutStarted := True;
    end;
    Exit;
  end;

  // Phase 2: Active 30..90 minute communication blackout & unshielded avionics corruption
  if AEnv.RadBlackoutActive then
  begin
    if (not FRadCorruptionApplied) and (ARover.PowerMode <> pmSafeMode) then
    begin
      FRadCorruptionApplied := True;
      ARes.RadDataCorrupted := True;
      ARes.RadCommandDropChance := 0.35;

      if ARover.StoredDataMB > 0.0 then
      begin
        LostMB := ARover.StoredDataMB * (RAD_STORM_CORRUPT_PCT * 0.01);
        ARover.StoredDataMB := Max(0.0, ARover.StoredDataMB - LostMB);
        ARes.RadCorruptedMB := LostMB;
      end;
    end;

    AEnv.RadEventRemSec := AEnv.RadEventRemSec - ADtSec;
    if AEnv.RadEventRemSec <= 0.0 then
    begin
      AEnv.RadBlackoutActive := False;
      AEnv.RadEventRemSec := 0.0;
      FRadStormCooldownSec := RAD_STORM_COOLDOWN_SEC;
      ARes.RadBlackoutEnded := True;
    end;
    Exit;
  end;

  // Phase 3: Idle cooldown and hourly storm initiation check
  if FRadStormCooldownSec > 0.0 then
  begin
    FRadStormCooldownSec := Max(0.0, FRadStormCooldownSec - ADtSec);
    Exit;
  end;

  FRadCheckAccumSec := FRadCheckAccumSec + ADtSec;
  if FRadCheckAccumSec >= RAD_CHECK_STEP_SEC then
  begin
    FRadCheckAccumSec := FRadCheckAccumSec - RAD_CHECK_STEP_SEC;
    if FScenario.RadStormChancePerSol > 0.0 then
    begin
      HourlyProb := EnsureRange(FScenario.RadStormChancePerSol / SOL_DURATION_HOURS, 0.0, 0.20);
      if RandFloat < HourlyProb then
      begin
        AEnv.RadWarningActive := True;
        AEnv.RadBlackoutActive := False;
        AEnv.RadEventRemSec := RAD_STORM_WARN_SEC;
        ARes.RadWarningStarted := True;
      end;
    end;
  end;
end;

procedure TAnomalyManager.UpdateActuatorJam(var ARover: TRoverTelemetry;
  ADtSec: Single; var ARes: TAnomalyStepResult);
var
  WearSeverity, ColdSeverity, MinuteProb: Single;
begin
  if FActuatorGraceSec > 0.0 then
    FActuatorGraceSec := Max(0.0, FActuatorGraceSec - ADtSec);

  if ARover.ActuatorJammed or (FActuatorGraceSec > 0.0) or (ARover.State <> rsMoving) then
    Exit;

  // Actuator jam risk only activates when integrity < 60% AND core temperature < -15 C
  if (ARover.ChassisIntegrityPct >= FSpecs.ActuatorJamIntegrityPct) or
     (ARover.CoreTempC >= FSpecs.ActuatorJamTempC) then
  begin
    FActuatorCheckAccumSec := 0.0;
    Exit;
  end;

  FActuatorCheckAccumSec := FActuatorCheckAccumSec + ADtSec;
  if FActuatorCheckAccumSec >= ACTUATOR_CHECK_STEP_SEC then
  begin
    FActuatorCheckAccumSec := FActuatorCheckAccumSec - ACTUATOR_CHECK_STEP_SEC;

    WearSeverity := EnsureRange(
      (FSpecs.ActuatorJamIntegrityPct - ARover.ChassisIntegrityPct) / 60.0, 0.05, 1.0
    );
    ColdSeverity := EnsureRange(
      (FSpecs.ActuatorJamTempC - ARover.CoreTempC) / 35.0, 0.05, 1.0
    );
    // Balanced 0.8%..5.0% per sim minute so cold/worn driving is risky without feeling spammy
    MinuteProb := EnsureRange(0.008 + 0.042 * WearSeverity * ColdSeverity, 0.008, 0.05);

    if RandFloat < MinuteProb then
    begin
      ARover.ActuatorJammed := True;
      ARes.ActuatorJammedNow := True;
      if (NextRand and 1) = 0 then
        ARes.ActuatorJamDirSign := -1.0
      else
        ARes.ActuatorJamDirSign := 1.0;
    end;
  end;
end;

procedure TAnomalyManager.Step(var ARover: TRoverTelemetry; var AEnv: TEnvTelemetry;
  ADtSec: Single; out ARes: TAnomalyStepResult);
begin
  FillChar(ARes, SizeOf(TAnomalyStepResult), 0);
  if ADtSec <= 0.0 then
    Exit;

  UpdateLidarDetection(ARover, ARes);
  CheckHazardCollisions(ARover, ARes);
  UpdateDustStorm(AEnv, ADtSec, ARes);
  UpdateRadiationStorm(ARover, AEnv, ADtSec, ARes);
  UpdateActuatorJam(ARover, ADtSec, ARes);
end;

procedure TAnomalyManager.NotifyActuatorRecalibrated(var ARover: TRoverTelemetry);
begin
  ARover.ActuatorJammed := False;
  FActuatorCheckAccumSec := 0.0;
  FActuatorGraceSec := ACTUATOR_GRACE_SEC;
end;

procedure TAnomalyManager.ExportToSnapshot(var ASnap: TSimSnapshot); inline;
var
  Count: Integer;
begin
  Count := Min(FHazardCount, MAX_HIDDEN_HAZARDS);
  ASnap.HazardCount := Count;
  if Count > 0 then
    Move(FHazards[0], ASnap.Hazards[0], Count * SizeOf(THiddenHazard));
end;

function TAnomalyManager.GetHazard(AIndex: Integer): THiddenHazard; inline;
begin
  if (AIndex >= 0) and (AIndex < FHazardCount) then
    Result := FHazards[AIndex]
  else
    FillChar(Result, SizeOf(THiddenHazard), 0);
end;

end.
