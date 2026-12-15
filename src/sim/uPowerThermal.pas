unit uPowerThermal;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes,
  uTerrainMap;

type
  { Deterministic metrics and edge-triggered events produced by a single
    fixed-timestep power, solar, dust, and thermal simulation step. }
  TPowerThermalStepResult = record
    ThermalFailure: Boolean;      // True if core stayed below -55 C for > 2 sim hours
    TempBreachIncident: Boolean;  // Edge-triggered flag when leaving safe zone [-20..+45 C]
    DeepDischargeEvent: Boolean;  // Edge-triggered flag when battery drops below 10%
    BatteryDepleted: Boolean;     // True if battery reached 0 Wh during this step
    HeaterPowerW: Single;         // Actual electrical power consumed by resistive heater
    AvionicsPowerW: Single;       // Active avionics + LiDAR electrical draw
    NetPowerW: Single;            // SolarInputW - SystemLoadW
  end;

  { Integrated planetary insolation, battery chemistry, dust accumulation, and
    avionics thermal equilibrium model.
    Zero heap allocation during simulation ticks; optimized for Win32 FPU/SSE2. }
  TPowerThermalModel = class
  private
    FSpecs: TRoverSpecs;
    FScenario: TScenarioConfig;

    // Hysteresis latches for edge-triggered penalties & chemical aging
    FInDeepDischarge: Boolean;
    FInTempBreach: Boolean;

    // Shadow query throttling cache (reduces raymarching during high time-warp)
    FLastShadowPos: TVec2f;
    FLastShadowSunAz: Single;
    FLastShadowSunEl: Single;
    FCachedInShadow: Boolean;
    FHasShadowCache: Boolean;

    function ComputeAvionicsBaseW(AMode: TPowerMode): Single; inline;
    function ComputeHeaterDemandW(ALevel: THeaterLevel; AMode: TPowerMode): Single; inline;
    function ComputeSolarFacingBonus(ATerrain: TTerrainMap; const APos: TVec2f;
      ASunAzimuthDeg, ASunElevationDeg: Single): Single;
    function QueryShadowCached(ATerrain: TTerrainMap; const APos: TVec2f;
      ASunAzimuthDeg, ASunElevationDeg: Single): Boolean;
  public
    constructor Create;

    { Resets model caches and binds rover specs and active scenario environment. }
    procedure Reset(const ASpecs: TRoverSpecs; const AScenario: TScenarioConfig);
    { Updates hardware specs (e.g., after installing battery or RHU upgrades). }
    procedure ApplySpecs(const ASpecs: TRoverSpecs);

    { Evaluates planetary sun elevation/azimuth and diurnal surface temperature
      from current SolHour and weather state. }
    procedure UpdateEnvironment(var AEnv: TEnvTelemetry);

    { Advances solar generation, dust accumulation, battery charge/aging, and
      avionics thermal balance by one fixed timestep (ADtSec). }
    procedure Step(ATerrain: TTerrainMap; var ARover: TRoverTelemetry;
      const AEnv: TEnvTelemetry; AMotorPowerW, AMotorWasteHeatW,
      ASubsystemWorkW, ARadioPowerW, ADtSec: Single;
      out ARes: TPowerThermalStepResult);

    { Executes solar panel vibration dust-shedding cleaning burst.
      Returns True if sufficient battery energy was available to clean panels. }
    function ExecuteDustShed(var ARover: TRoverTelemetry): Boolean;
  end;

implementation

const
  DEG_TO_RAD            = Pi / 180.0;
  INV_3600              = 1.0 / 3600.0;
  INV_SOL_SEC           = 1.0 / SOL_DURATION_SECONDS;

  // Avionics thermal network constants calibrated to blueprint survival targets:
  // - Standard night (-70C) + Heater Off  -> cools below -55C (fatal if unheated)
  // - Standard night (-70C) + Heater L1   -> stabilizes ~ -5C (safe zone)
  // - Dust storm night (-75C) + Heater L2 -> avoids damage (< -35C)
  // - Daytime driving + Heater L2         -> risks overheat (> +55C)
  THERMAL_CAP_J_PER_C   = 2400.0;  // Effective thermal mass of insulated avionics bay
  BASE_HEAT_LOSS_W_C    = 0.58;    // Passive conduction/radiation loss (W / deg C)
  LOUVER_OPEN_TEMP_C    = 28.0;    // Passive thermal louver opens above +28 C
  LOUVER_EXTRA_LOSS_W_C = 1.25;    // Additional radiator conductance when louver open
  MOTOR_HEAT_COUPLING   = 0.22;    // Fraction of chassis motor waste heat reaching core
  AVIONICS_HEAT_FRAC    = 0.70;    // Fraction of internal electronics load becoming core heat
  SOLAR_RAD_HEAT_PEAK_W = 14.0;    // Direct insolation warming of rover deck at zenith
  THERMAL_DMG_PCT_SEC   = 1.8 / 3600.0; // Integrity wear per sec in damage temp band

  SHADOW_POS_EPS_SQ     = 0.25;    // Re-raycast if rover moved > 0.5 m
  SHADOW_SUN_EPS_DEG    = 0.35;    // Re-raycast if sun shifted > 0.35 deg

{ TPowerThermalModel }

constructor TPowerThermalModel.Create;
begin
  inherited Create;
  FillChar(FSpecs, SizeOf(TRoverSpecs), 0);
  FillChar(FScenario, SizeOf(TScenarioConfig), 0);
  FInDeepDischarge := False;
  FInTempBreach := False;
  FHasShadowCache := False;
  FCachedInShadow := False;
end;

procedure TPowerThermalModel.Reset(const ASpecs: TRoverSpecs;
  const AScenario: TScenarioConfig);
begin
  FSpecs := ASpecs;
  FScenario := AScenario;
  FInDeepDischarge := False;
  FInTempBreach := False;
  FHasShadowCache := False;
  FCachedInShadow := False;
  FLastShadowPos := Vec2f(-1000.0, -1000.0);
  FLastShadowSunAz := -999.0;
  FLastShadowSunEl := -999.0;
end;

procedure TPowerThermalModel.ApplySpecs(const ASpecs: TRoverSpecs);
begin
  FSpecs := ASpecs;
end;

function TPowerThermalModel.ComputeAvionicsBaseW(AMode: TPowerMode): Single; inline;
begin
  case AMode of
    pmExploration:      Result := FSpecs.AvionicsBaseLoadW;
    pmPowerSave:        Result := FSpecs.AvionicsBaseLoadW * 0.78;
    pmThermalHibernate: Result := FSpecs.AvionicsBaseLoadW * 0.52;
    pmSafeMode:         Result := FSpecs.AvionicsBaseLoadW * 0.65;
  else
    Result := FSpecs.AvionicsBaseLoadW;
  end;
end;

function TPowerThermalModel.ComputeHeaterDemandW(ALevel: THeaterLevel;
  AMode: TPowerMode): Single; inline;
begin
  case ALevel of
    hlLevel1: Result := FSpecs.HeaterL1W;
    hlLevel2: Result := FSpecs.HeaterL2W;
  else
    Result := 0.0;
  end;

  // Power Save caps active heating unless player explicitly selects Level 2
  if (AMode = pmPowerSave) and (ALevel = hlLevel2) then
    Result := FSpecs.HeaterL2W;
end;

function TPowerThermalModel.ComputeSolarFacingBonus(ATerrain: TTerrainMap;
  const APos: TVec2f; ASunAzimuthDeg, ASunElevationDeg: Single): Single;
var
  SlopeDeg, GradX, GradY: Single;
  InvNorm, Nx, Ny, Nz: Single;
  AzRad, ElRad, CosEl, Sx, Sy, Sz: Single;
  DotFlat, DotTilted, Ratio: Single;
begin
  Result := 1.0;
  if (ATerrain = nil) or (not ATerrain.IsGenerated) or (ASunElevationDeg <= 2.0) then
    Exit;

  ATerrain.GetSlopeAndGradient(APos.X, APos.Y, SlopeDeg, GradX, GradY);
  if SlopeDeg < 1.0 then
    Exit;

  // Unit surface normal pointing upward from local terrain gradient (-dH/dX, -dH/dY, 1)
  InvNorm := 1.0 / Sqrt(GradX * GradX + GradY * GradY + 1.0);
  Nx := -GradX * InvNorm;
  Ny := -GradY * InvNorm;
  Nz := InvNorm;

  // Unit sun direction vector (+X = East, +Y = North, +Z = Up)
  AzRad := ASunAzimuthDeg * DEG_TO_RAD;
  ElRad := ASunElevationDeg * DEG_TO_RAD;
  CosEl := Cos(ElRad);
  Sx := Sin(AzRad) * CosEl;
  Sy := Cos(AzRad) * CosEl;
  Sz := Sin(ElRad);

  DotFlat := Sz;
  DotTilted := Nx * Sx + Ny * Sy + Nz * Sz;

  if (DotFlat > 0.05) and (DotTilted > DotFlat) then
  begin
    // Cap sun-facing slope bonus to blueprint +15% maximum
    Ratio := (DotTilted / DotFlat) - 1.0;
    Result := 1.0 + EnsureRange(Ratio, 0.0, FSpecs.SolarSlopeBonusMax);
  end
  else if (DotFlat > 0.05) and (DotTilted < DotFlat) then
  begin
    // Tilting away from low sun slightly attenuates panel incidence
    Result := EnsureRange(DotTilted / DotFlat, 0.70, 1.0);
  end;
end;

function TPowerThermalModel.QueryShadowCached(ATerrain: TTerrainMap;
  const APos: TVec2f; ASunAzimuthDeg, ASunElevationDeg: Single): Boolean;
var
  DistSq: Single;
begin
  if ASunElevationDeg <= 0.5 then
  begin
    FCachedInShadow := True;
    FHasShadowCache := True;
    Result := True;
    Exit;
  end;

  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
  begin
    Result := False;
    Exit;
  end;

  DistSq := Sqr(APos.X - FLastShadowPos.X) + Sqr(APos.Y - FLastShadowPos.Y);
  if (not FHasShadowCache) or
     (DistSq >= SHADOW_POS_EPS_SQ) or
     (Abs(ASunAzimuthDeg - FLastShadowSunAz) >= SHADOW_SUN_EPS_DEG) or
     (Abs(ASunElevationDeg - FLastShadowSunEl) >= SHADOW_SUN_EPS_DEG) then
  begin
    FCachedInShadow := ATerrain.IsPointInShadow(APos.X, APos.Y, ASunAzimuthDeg, ASunElevationDeg);
    FLastShadowPos := APos;
    FLastShadowSunAz := ASunAzimuthDeg;
    FLastShadowSunEl := ASunElevationDeg;
    FHasShadowCache := True;
  end;

  Result := FCachedInShadow;
end;

procedure TPowerThermalModel.UpdateEnvironment(var AEnv: TEnvTelemetry);
var
  DayFrac, TempPhase, DiurnalFactor, StormCoolOffset: Single;
begin
  // 1. Sun elevation & azimuth across the 24.6-hour planetary Sol
  if (AEnv.SolHour >= SUNRISE_HOUR) and (AEnv.SolHour <= SUNSET_HOUR) then
  begin
    DayFrac := Single((AEnv.SolHour - SUNRISE_HOUR) / DAYLIGHT_HOURS);
    AEnv.SunElevationDeg := Sin(DayFrac * Pi) * FScenario.SunMaxElevationDeg;
    // East (90 deg) -> South (180 deg) -> West (270 deg)
    AEnv.SunAzimuthDeg := 90.0 + DayFrac * 180.0;
  end
  else
  begin
    // Sun below horizon during planetary night
    if AEnv.SolHour < SUNRISE_HOUR then
      DayFrac := Single(AEnv.SolHour / SUNRISE_HOUR)
    else
      DayFrac := Single((AEnv.SolHour - SUNSET_HOUR) / (SOL_DURATION_HOURS - SUNSET_HOUR));
    AEnv.SunElevationDeg := -Sin(EnsureRange(DayFrac, 0.0, 1.0) * Pi) * 45.0;
    AEnv.SunAzimuthDeg := 270.0 + DayFrac * 180.0;
    if AEnv.SunAzimuthDeg >= 360.0 then
      AEnv.SunAzimuthDeg := AEnv.SunAzimuthDeg - 360.0;
  end;

  // 2. Atmospheric clarity from active weather state
  case AEnv.Weather of
    wsClear:     AEnv.AtmosphericClarity := 1.00;
    wsDusty:     AEnv.AtmosphericClarity := 0.65;
    wsDustStorm: AEnv.AtmosphericClarity := DUST_STORM_SOLAR_MULT;
  else
    AEnv.AtmosphericClarity := 1.00;
  end;

  // 3. Diurnal surface temperature curve: peaks ~14.5h local time, troughs ~05.2h
  TempPhase := Single((AEnv.SolHour - 14.5) * (2.0 * Pi / SOL_DURATION_HOURS));
  DiurnalFactor := 0.5 * (1.0 + Cos(TempPhase)); // [0..1]

  // Dust storms suppress daytime warming while slightly moderating radiative night swings
  case AEnv.Weather of
    wsDustStorm: StormCoolOffset := -10.0 * DiurnalFactor + 2.0 * (1.0 - DiurnalFactor);
    wsDusty:     StormCoolOffset := -4.0 * DiurnalFactor;
  else
    StormCoolOffset := 0.0;
  end;

  AEnv.SurfaceTempC := EnsureRange(
    FScenario.TempNightMinC + (FScenario.TempDayMaxC - FScenario.TempNightMinC) * DiurnalFactor + StormCoolOffset,
    TEMP_ENV_MIN_C,
    TEMP_ENV_MAX_C
  );
end;

procedure TPowerThermalModel.Step(ATerrain: TTerrainMap; var ARover: TRoverTelemetry;
  const AEnv: TEnvTelemetry; AMotorPowerW, AMotorWasteHeatW,
  ASubsystemWorkW, ARadioPowerW, ADtSec: Single;
  out ARes: TPowerThermalStepResult);
var
  DustRateMult, DustDeltaPct: Single;
  SunSin, CleanFactor, SlopeBonus: Single;
  AvionicsW, LidarW, HeaterW, TotalLoadW, NetPowerW: Single;
  DeltaWh, BatPct: Double;
  ConvMult, HeatInW, LouverLossW, HeatLossW, NetHeatW, DeltaTempC: Single;
  SolarHeatW, EffEnvTempC: Single;
  OutOfSafeZone: Boolean;
begin
  FillChar(ARes, SizeOf(TPowerThermalStepResult), 0);
  if ADtSec <= 0.0 then
    Exit;

  // 1. Dust accumulation on solar array (1.5%/Sol clear; 4x during dust storm)
  case AEnv.Weather of
    wsDustStorm: DustRateMult := FSpecs.DustStormAccumMult;
    wsDusty:     DustRateMult := 2.0;
  else
    DustRateMult := 1.0;
  end;
  DustDeltaPct := FSpecs.DustAccumClearPerSol * DustRateMult * (ADtSec * INV_SOL_SEC);
  ARover.DustPct := EnsureRange(ARover.DustPct + DustDeltaPct, 0.0, 100.0);

  // 2. Shadow raymarch (cached) & Solar array power generation
  ARover.InShadow := QueryShadowCached(ATerrain, ARover.Pos, AEnv.SunAzimuthDeg, AEnv.SunElevationDeg);

  if (AEnv.SunElevationDeg > 0.5) and (not ARover.InShadow) then
  begin
    SunSin := Sin(AEnv.SunElevationDeg * DEG_TO_RAD);
    CleanFactor := 1.0 - (FSpecs.DustMaxEffLoss * (ARover.DustPct * 0.01));
    SlopeBonus := ComputeSolarFacingBonus(ATerrain, ARover.Pos, AEnv.SunAzimuthDeg, AEnv.SunElevationDeg);
    ARover.SolarInputW := FSpecs.SolarPeakOutputW * SunSin * AEnv.AtmosphericClarity * CleanFactor * SlopeBonus;
    if ARover.SolarInputW > FSpecs.SolarPeakOutputW then
      ARover.SolarInputW := FSpecs.SolarPeakOutputW;
  end
  else
    ARover.SolarInputW := 0.0;

  // 3. System power loads (Avionics + LiDAR + Heater + Motor + Work + Radio)
  AvionicsW := ComputeAvionicsBaseW(ARover.PowerMode);
  if ARover.LidarEnabled and (ARover.PowerMode in [pmExploration, pmPowerSave]) then
    LidarW := FSpecs.LidarPowerW
  else
    LidarW := 0.0;

  HeaterW := ComputeHeaterDemandW(ARover.HeaterLevel, ARover.PowerMode);

  // If battery is empty and solar cannot sustain heater, resistive heater drops offline
  if (ARover.BatteryWh <= 0.001) and (ARover.SolarInputW < (AvionicsW + HeaterW)) then
    HeaterW := 0.0;

  TotalLoadW := AvionicsW + LidarW + HeaterW + AMotorPowerW + ASubsystemWorkW + ARadioPowerW;
  if TotalLoadW > FSpecs.MaxSystemLoadW then
    TotalLoadW := FSpecs.MaxSystemLoadW;

  ARover.SystemLoadW := TotalLoadW;
  NetPowerW := ARover.SolarInputW - TotalLoadW;

  ARes.AvionicsPowerW := AvionicsW + LidarW;
  ARes.HeaterPowerW := HeaterW;
  ARes.NetPowerW := NetPowerW;

  // 4. Integrate battery state-of-charge (Wh) & deep-discharge chemical aging
  DeltaWh := Double(NetPowerW) * Double(ADtSec) * INV_3600;
  ARover.BatteryWh := ARover.BatteryWh + DeltaWh;

  if ARover.BatteryWh > ARover.BatteryMaxCapWh then
    ARover.BatteryWh := ARover.BatteryMaxCapWh
  else if ARover.BatteryWh <= 0.0 then
  begin
    ARover.BatteryWh := 0.0;
    ARes.BatteryDepleted := True;
    // Re-evaluate heater state immediately upon total depletion
    if ARover.SolarInputW < AvionicsW then
    begin
      HeaterW := 0.0;
      ARes.HeaterPowerW := 0.0;
    end;
  end;

  if ARover.BatteryMaxCapWh > 1.0 then
    BatPct := (ARover.BatteryWh / ARover.BatteryMaxCapWh) * 100.0
  else
    BatPct := 0.0;

  // Every deep discharge below 10% permanently reduces effective battery ceiling by 2%
  if BatPct < FSpecs.BatteryCriticalPct then
  begin
    if not FInDeepDischarge then
    begin
      FInDeepDischarge := True;
      ARes.DeepDischargeEvent := True;
      ARover.BatteryMaxCapWh := Max(
        FSpecs.BatteryCapacityWh * 0.40,
        ARover.BatteryMaxCapWh * (1.0 - FSpecs.BatteryDeepLossPct * 0.01)
      );
      if ARover.BatteryWh > ARover.BatteryMaxCapWh then
        ARover.BatteryWh := ARover.BatteryMaxCapWh;
    end;
  end
  else if BatPct > (FSpecs.BatteryCriticalPct + 5.0) then
    FInDeepDischarge := False;

  // 5. Thermal balance: Waste Heat + Solar Insolation + Heater + Passive RHU vs. Convection/Radiation
  if (AEnv.SunElevationDeg > 0.5) and (not ARover.InShadow) then
    SolarHeatW := SOLAR_RAD_HEAT_PEAK_W * Sin(AEnv.SunElevationDeg * DEG_TO_RAD) * AEnv.AtmosphericClarity
  else
    SolarHeatW := 0.0;

  HeatInW := (AvionicsW + LidarW + ASubsystemWorkW + ARadioPowerW) * AVIONICS_HEAT_FRAC
           + (AMotorWasteHeatW * MOTOR_HEAT_COUPLING)
           + HeaterW
           + FSpecs.PassiveThermalW
           + SolarHeatW;

  // Shadowed canyon floors run noticeably colder than sunlit open plains
  if ARover.InShadow and (AEnv.SunElevationDeg > 0.5) then
    EffEnvTempC := AEnv.SurfaceTempC - 6.0
  else
    EffEnvTempC := AEnv.SurfaceTempC;

  case AEnv.Weather of
    wsDustStorm: ConvMult := FSpecs.StormConvectionMult;
    wsDusty:     ConvMult := 1.35;
  else
    ConvMult := 1.0;
  end;

  HeatLossW := (ARover.CoreTempC - EffEnvTempC) * BASE_HEAT_LOSS_W_C * ConvMult;

  // Passive thermal radiator louver rejects excess heat when core exceeds +28 C
  if ARover.CoreTempC > LOUVER_OPEN_TEMP_C then
  begin
    LouverLossW := (ARover.CoreTempC - LOUVER_OPEN_TEMP_C) * LOUVER_EXTRA_LOSS_W_C;
    HeatLossW := HeatLossW + LouverLossW;
  end;

  NetHeatW := HeatInW - HeatLossW;
  DeltaTempC := (NetHeatW * ADtSec) / THERMAL_CAP_J_PER_C;
  ARover.CoreTempC := EnsureRange(ARover.CoreTempC + DeltaTempC, FSpecs.MinTempC, FSpecs.MaxTempC);

  // 6. Thermal safety zone breach tracking & extreme temperature degradation
  OutOfSafeZone := (ARover.CoreTempC < FSpecs.SafeMinTempC) or
                   (ARover.CoreTempC > FSpecs.SafeMaxTempC);

  if OutOfSafeZone then
  begin
    if not FInTempBreach then
    begin
      FInTempBreach := True;
      ARes.TempBreachIncident := True;
    end;
  end
  else if (ARover.CoreTempC > (FSpecs.SafeMinTempC + 3.0)) and
          (ARover.CoreTempC < (FSpecs.SafeMaxTempC - 3.0)) then
    FInTempBreach := False;

  // Sustained thermal stress below -35 C or above +55 C erodes hardware integrity
  if (ARover.CoreTempC < FSpecs.DamageLowTempC) or (ARover.CoreTempC > FSpecs.DamageHighTempC) then
    ARover.ChassisIntegrityPct := Max(0.0, ARover.ChassisIntegrityPct - THERMAL_DMG_PCT_SEC * ADtSec);

  // 7. Fatal cryogenic freeze exposure (< -55 C for > 2 sim hours = mission loss)
  if ARover.CoreTempC < FSpecs.FatalLowTempC then
  begin
    ARover.FatalColdTimerSec := ARover.FatalColdTimerSec + ADtSec;
    if ARover.FatalColdTimerSec >= FSpecs.FatalExposureSec then
      ARes.ThermalFailure := True;
  end
  else if ARover.FatalColdTimerSec > 0.0 then
  begin
    ARover.FatalColdTimerSec := Max(0.0, ARover.FatalColdTimerSec - ADtSec * 0.5);
  end;
end;

function TPowerThermalModel.ExecuteDustShed(var ARover: TRoverTelemetry): Boolean;
begin
  Result := False;
  if ARover.BatteryWh < FSpecs.DustShedEnergyWh then
    Exit;

  ARover.BatteryWh := Max(0.0, ARover.BatteryWh - FSpecs.DustShedEnergyWh);
  ARover.DustPct := Max(0.0, ARover.DustPct - FSpecs.DustShedCleanPct);
  Result := True;
end;

end.

