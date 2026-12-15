unit uCommOrbiter;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes,
  uTerrainMap;

const
  // Shared nominal orbiter elevation angle so terrain LOS raymarch matches Layer 2 LOS overlay
  ORBITER_NOMINAL_ELEV_DEG = 24.0;

type
  { Deterministic telemetry & event output from a single communications step. }
  TCommStepResult = record
    LinkAvailable: Boolean;           // True when window open, LOS clear, no blackout, signal >= cutoff
    RadioPowerW: Single;              // Active transmitter power load (80 W while uploading, else 0 W)
    UploadedMB: Single;               // Science payload transmitted during this timestep (MB)
    UploadCompleted: Boolean;         // True once onboard science buffer is fully uploaded
    UploadAbortedSignalLoss: Boolean; // True if active upload was interrupted by link/LOS loss
    WindowJustOpened: Boolean;        // Edge trigger when orbiter enters communication pass
    WindowJustClosed: Boolean;        // Edge trigger when orbiter exits communication pass
    SitesUploadedNow: Integer;        // Number of geology sites marked fully uploaded on this step
  end;

  { Orbital communication window scheduler, 2D terrain line-of-sight evaluator,
    RF link budget calculator, and science data uplink controller.
    Zero heap allocation inside simulation ticks for Win32 efficiency. }
  TCommOrbiterModel = class
  private
    FSpecs: TRoverSpecs;
    FScenario: TScenarioConfig;

    // Edge-detection state for orbiter window open/close notifications
    FPrevWindowOpen: Boolean;
    FWindowStateInitialized: Boolean;

    // Spatial LOS raymarch cache (avoids redundant raymarching when stationary)
    FLastLosPos: TVec2f;
    FCachedHasLOS: Boolean;
    FHasLosCache: Boolean;

    function NormalizeAngle360(AAngleDeg: Single): Single; inline;
    function ShortestAngleDiffDeg(AFromDeg, AToDeg: Single): Single; inline;
    function QueryLOSCached(ATerrain: TTerrainMap; const APos: TVec2f): Boolean;
    procedure SlewAntenna(var ACurrentDeg: Single; ATargetDeg, ADtSec: Single); inline;
    procedure SyncUploadedSites(var ASites: array of TScienceSite; ASiteCount: Integer;
      var ARover: TRoverTelemetry; out ANewlyUploaded: Integer);
  public
    constructor Create;

    { Resets LOS/window caches and binds rover specs and scenario orbiter schedule. }
    procedure Reset(const ASpecs: TRoverSpecs; const AScenario: TScenarioConfig);
    { Applies updated hardware specs (e.g., lossless data compressor upgrade). }
    procedure ApplySpecs(const ASpecs: TRoverSpecs);

    { Returns True if current comm telemetry permits command uplink and data transfer. }
    function CanEstablishLink(const AComm: TCommTelemetry): Boolean; inline;

    { Evaluates orbiter pass timing, LOS occlusion, RF signal strength (dBm), antenna
      tracking, and active science data upload for one fixed timestep (ADtSec). }
    procedure Step(ATerrain: TTerrainMap; var ARover: TRoverTelemetry;
      const AEnv: TEnvTelemetry; var AComm: TCommTelemetry;
      var ASites: array of TScienceSite; ASiteCount: Integer;
      AWantUpload: Boolean; ADtSec: Single; out ARes: TCommStepResult);

    { Estimates nominal uplink duration in simulation seconds for a given payload (MB). }
    function EstimateUplinkDurationSec(ADataMB: Single): Single; inline;
    { Estimates nominal radio energy consumption in Wh for a given payload (MB). }
    function EstimateUplinkEnergyWh(ADataMB: Single): Single; inline;
  end;

implementation

const
  LOS_POS_EPS_SQ        = 0.25;  // Re-evaluate LOS raymarch if rover moved > 0.5 m
  ANTENNA_SLEW_RATE_DPS = 48.0;  // High-gain antenna tracking slew speed (deg/sec)
  MIN_UPLOAD_BATTERY_WH = 1.0;   // Minimum battery floor to keep radio transmitter active

{ TCommOrbiterModel }

constructor TCommOrbiterModel.Create;
begin
  inherited Create;
  FillChar(FSpecs, SizeOf(TRoverSpecs), 0);
  FillChar(FScenario, SizeOf(TScenarioConfig), 0);
  FPrevWindowOpen := False;
  FWindowStateInitialized := False;
  FHasLosCache := False;
  FCachedHasLOS := True;
end;

procedure TCommOrbiterModel.Reset(const ASpecs: TRoverSpecs;
  const AScenario: TScenarioConfig);
begin
  FSpecs := ASpecs;
  FScenario := AScenario;
  FPrevWindowOpen := False;
  FWindowStateInitialized := False;
  FHasLosCache := False;
  FCachedHasLOS := True;
  FLastLosPos := Vec2f(-1000.0, -1000.0);
end;

procedure TCommOrbiterModel.ApplySpecs(const ASpecs: TRoverSpecs);
begin
  FSpecs := ASpecs;
end;

function TCommOrbiterModel.NormalizeAngle360(AAngleDeg: Single): Single; inline;
begin
  Result := AAngleDeg;
  while Result < 0.0 do
    Result := Result + 360.0;
  while Result >= 360.0 do
    Result := Result - 360.0;
end;

function TCommOrbiterModel.ShortestAngleDiffDeg(AFromDeg, AToDeg: Single): Single; inline;
begin
  Result := NormalizeAngle360(AToDeg) - NormalizeAngle360(AFromDeg);
  if Result > 180.0 then
    Result := Result - 360.0
  else if Result < -180.0 then
    Result := Result + 360.0;
end;

function TCommOrbiterModel.QueryLOSCached(ATerrain: TTerrainMap;
  const APos: TVec2f): Boolean;
var
  DistSq: Single;
begin
  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
  begin
    Result := True;
    Exit;
  end;

  DistSq := Sqr(APos.X - FLastLosPos.X) + Sqr(APos.Y - FLastLosPos.Y);
  if (not FHasLosCache) or (DistSq >= LOS_POS_EPS_SQ) then
  begin
    FCachedHasLOS := ATerrain.HasLineOfSight(
      APos.X,
      APos.Y,
      FScenario.OrbiterAzimuthDeg,
      ORBITER_NOMINAL_ELEV_DEG
    );
    FLastLosPos := APos;
    FHasLosCache := True;
  end;

  Result := FCachedHasLOS;
end;

procedure TCommOrbiterModel.SlewAntenna(var ACurrentDeg: Single;
  ATargetDeg, ADtSec: Single); inline;
var
  Diff, MaxStep: Single;
begin
  Diff := ShortestAngleDiffDeg(ACurrentDeg, ATargetDeg);
  MaxStep := ANTENNA_SLEW_RATE_DPS * ADtSec;
  if Abs(Diff) <= MaxStep then
    ACurrentDeg := NormalizeAngle360(ATargetDeg)
  else if Diff > 0.0 then
    ACurrentDeg := NormalizeAngle360(ACurrentDeg + MaxStep)
  else
    ACurrentDeg := NormalizeAngle360(ACurrentDeg - MaxStep);
end;

procedure TCommOrbiterModel.SyncUploadedSites(var ASites: array of TScienceSite;
  ASiteCount: Integer; var ARover: TRoverTelemetry; out ANewlyUploaded: Integer);
var
  I, Limit: Integer;
  TotalUnuploadedMB, RemainingAfter: Single;
  PrimUp, PrimTot, BonusUp: Integer;
begin
  ANewlyUploaded := 0;
  Limit := ASiteCount;
  if Limit > Length(ASites) then
    Limit := Length(ASites);

  // Sum buffered data of all collected sites still awaiting uplink confirmation
  TotalUnuploadedMB := 0.0;
  for I := 0 to Limit - 1 do
    if ASites[I].IsCollected and (not ASites[I].IsUploaded) then
      TotalUnuploadedMB := TotalUnuploadedMB + ASites[I].DataSizeMB;

  // Mark sites uploaded in FIFO order as stored memory drains toward zero
  for I := 0 to Limit - 1 do
  begin
    if ASites[I].IsCollected and (not ASites[I].IsUploaded) then
    begin
      RemainingAfter := Max(0.0, TotalUnuploadedMB - ASites[I].DataSizeMB);
      if (ARover.StoredDataMB <= RemainingAfter + 0.01) or (ARover.StoredDataMB <= 0.001) then
      begin
        ASites[I].IsUploaded := True;
        TotalUnuploadedMB := RemainingAfter;
        Inc(ANewlyUploaded);
      end;
    end;
  end;

  // Recompute exact mission progress counters to guarantee zero counter drift
  PrimUp := 0;
  PrimTot := 0;
  BonusUp := 0;
  for I := 0 to Limit - 1 do
  begin
    if ASites[I].IsPrimary then
    begin
      Inc(PrimTot);
      if ASites[I].IsUploaded then
        Inc(PrimUp);
    end
    else if ASites[I].IsUploaded then
      Inc(BonusUp);
  end;

  ARover.PrimaryTotalCount := PrimTot;
  ARover.PrimaryUploadedCount := PrimUp;
  ARover.BonusUploadedCount := BonusUp;
end;

function TCommOrbiterModel.CanEstablishLink(const AComm: TCommTelemetry): Boolean; inline;
begin
  Result := AComm.OrbiterWindowOpen and
            AComm.HasLineOfSight and
            (AComm.SignalDbm >= FSpecs.SignalCutoffDbm) and
            (AComm.UplinkRateMbPerMin > 0.0);
end;

procedure TCommOrbiterModel.Step(ATerrain: TTerrainMap; var ARover: TRoverTelemetry;
  const AEnv: TEnvTelemetry; var AComm: TCommTelemetry;
  var ASites: array of TScienceSite; ASiteCount: Integer;
  AWantUpload: Boolean; ADtSec: Single; out ARes: TCommStepResult);
var
  MissionHours, CycleH, WindowH, FirstH, RelH, CyclePos: Double;
  WindowPhase, PassGain, WeatherLossDb, WearLossDb, SignalDbm, SignalSpan, Quality: Single;
  MaxTransferMB, ActualMB: Single;
  HasPowerForRadio: Boolean;
begin
  FillChar(ARes, SizeOf(TCommStepResult), 0);

  // 1. Evaluate periodic orbiter pass window
  CycleH := Max(1.0, FScenario.OrbiterCycleHours);
  WindowH := EnsureRange(FScenario.OrbiterWindowHours, 0.25, CycleH);
  FirstH := FScenario.OrbiterFirstWindowHour;

  MissionHours := Double(Max(1, AEnv.CurrentSol) - 1) * SOL_DURATION_HOURS + AEnv.SolHour;
  RelH := MissionHours - FirstH;

  AComm.OrbiterAzimuthDeg := FScenario.OrbiterAzimuthDeg;
  AComm.LatencySec := FScenario.CommLatencySec;
  WindowPhase := 0.0;

  if RelH < 0.0 then
  begin
    // Waiting for the very first scheduled orbital pass of the mission
    AComm.OrbiterWindowOpen := False;
    AComm.WindowTimeRemSec := 0.0;
    AComm.NextWindowInSec := Single((-RelH) * 3600.0);
  end
  else
  begin
    CyclePos := RelH - (Floor(RelH / CycleH) * CycleH);
    if CyclePos < WindowH then
    begin
      AComm.OrbiterWindowOpen := True;
      AComm.WindowTimeRemSec := Single((WindowH - CyclePos) * 3600.0);
      AComm.NextWindowInSec := 0.0;
      WindowPhase := Single(CyclePos / WindowH);
    end
    else
    begin
      AComm.OrbiterWindowOpen := False;
      AComm.WindowTimeRemSec := 0.0;
      AComm.NextWindowInSec := Single((CycleH - CyclePos) * 3600.0);
    end;
  end;

  // Detect rising/falling edges of orbital window for tactical event log
  if FWindowStateInitialized then
  begin
    if AComm.OrbiterWindowOpen and (not FPrevWindowOpen) then
      ARes.WindowJustOpened := True
    else if (not AComm.OrbiterWindowOpen) and FPrevWindowOpen then
      ARes.WindowJustClosed := True;
  end
  else
    FWindowStateInitialized := True;
  FPrevWindowOpen := AComm.OrbiterWindowOpen;

  // 2. Evaluate 2D terrain line-of-sight occlusion toward orbiter azimuth (cached)
  AComm.HasLineOfSight := QueryLOSCached(ATerrain, ARover.Pos);

  // 3. Track high-gain dish antenna toward orbiter when pass is open
  if ADtSec > 0.0 then
  begin
    if AComm.OrbiterWindowOpen then
      SlewAntenna(ARover.AntennaAngleDeg, AComm.OrbiterAzimuthDeg, ADtSec)
    else
      SlewAntenna(ARover.AntennaAngleDeg, ARover.HeadingDeg, ADtSec);
  end;

  // 4. Compute RF signal strength (dBm) and achievable uplink throughput (MB/min)
  if AEnv.RadBlackoutActive or (not AComm.OrbiterWindowOpen) or (not AComm.HasLineOfSight) then
  begin
    AComm.SignalDbm := RADIO_SIGNAL_MIN_DBM;
    AComm.UplinkRateMbPerMin := 0.0;
    ARes.LinkAvailable := False;
  end
  else
  begin
    // Smooth pass gain peaking at mid-window (-94 dBm near horizon -> -64 dBm at zenith)
    PassGain := Sin(EnsureRange(WindowPhase, 0.0, 1.0) * Pi);

    case AEnv.Weather of
      wsDustStorm: WeatherLossDb := 12.0;
      wsDusty:     WeatherLossDb := 4.5;
    else
      WeatherLossDb := 0.0;
    end;

    if ARover.ChassisIntegrityPct < FSpecs.DegradedThresholdPct then
      WearLossDb := (FSpecs.DegradedThresholdPct - ARover.ChassisIntegrityPct) * 0.12
    else
      WearLossDb := 0.0;

    SignalDbm := EnsureRange(
      -94.0 + (30.0 * PassGain) - WeatherLossDb - WearLossDb,
      RADIO_SIGNAL_MIN_DBM,
      RADIO_SIGNAL_MAX_DBM
    );
    AComm.SignalDbm := SignalDbm;

    if SignalDbm < FSpecs.SignalCutoffDbm then
    begin
      AComm.UplinkRateMbPerMin := 0.0;
      ARes.LinkAvailable := False;
    end
    else
    begin
      ARes.LinkAvailable := True;
      SignalSpan := Max(5.0, -72.0 - FSpecs.SignalCutoffDbm);
      Quality := EnsureRange(
        (SignalDbm - FSpecs.SignalCutoffDbm) / SignalSpan,
        0.35,
        1.0
      );
      AComm.UplinkRateMbPerMin := Max(0.1, FSpecs.MaxUplinkMbPerMin) * Quality;
    end;
  end;

  // 5. Process active science data upload when requested by the command executor
  AComm.IsTransmitting := False;
  ARes.RadioPowerW := 0.0;

  if not AWantUpload then
    Exit;

  if ARover.StoredDataMB <= 0.001 then
  begin
    ARover.StoredDataMB := 0.0;
    SyncUploadedSites(ASites, ASiteCount, ARover, ARes.SitesUploadedNow);
    ARes.UploadCompleted := True;
    Exit;
  end;

  HasPowerForRadio := (ARover.BatteryWh > MIN_UPLOAD_BATTERY_WH) or
                      (ARover.SolarInputW >= (FSpecs.CommRadioPowerW + FSpecs.AvionicsBaseLoadW));

  if (not ARes.LinkAvailable) or (not HasPowerForRadio) then
  begin
    ARes.UploadAbortedSignalLoss := True;
    Exit;
  end;

  // Active RF transmission: 80 W load, drains StoredDataMB at current uplink throughput
  AComm.IsTransmitting := True;
  ARes.RadioPowerW := FSpecs.CommRadioPowerW;

  if ADtSec > 0.0 then
  begin
    MaxTransferMB := (AComm.UplinkRateMbPerMin / 60.0) * ADtSec;
    ActualMB := Min(ARover.StoredDataMB, MaxTransferMB);
    ARover.StoredDataMB := Max(0.0, ARover.StoredDataMB - ActualMB);
    ARes.UploadedMB := ActualMB;

    SyncUploadedSites(ASites, ASiteCount, ARover, ARes.SitesUploadedNow);

    if ARover.StoredDataMB <= 0.001 then
    begin
      ARover.StoredDataMB := 0.0;
      ARes.UploadCompleted := True;
    end;
  end;
end;

function TCommOrbiterModel.EstimateUplinkDurationSec(ADataMB: Single): Single; inline;
var
  RateMbMin: Single;
begin
  if ADataMB <= 0.0 then
  begin
    Result := 0.0;
    Exit;
  end;
  RateMbMin := Max(0.1, FSpecs.MaxUplinkMbPerMin);
  Result := (ADataMB / RateMbMin) * 60.0;
end;

function TCommOrbiterModel.EstimateUplinkEnergyWh(ADataMB: Single): Single; inline;
var
  DurSec: Single;
begin
  DurSec := EstimateUplinkDurationSec(ADataMB);
  Result := (FSpecs.CommRadioPowerW * DurSec) / 3600.0;
end;

end.
