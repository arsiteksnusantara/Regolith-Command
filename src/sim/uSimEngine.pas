unit uSimEngine;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Math,
  SyncObjs,
  fpjson,
  jsonparser,
  uAppConsts,
  uAppTypes,
  uHighResTimer,
  uRingBuffer,
  uSimSnapshot,
  uCommandQueue,
  uTerrainMap,
  uRoverKinematics,
  uPowerThermal,
  uCommOrbiter,
  uAnomalyManager,
  uMissionScorer;

type
  TSimEngine = class;

  { Dedicated background simulation worker thread running a deterministic
    fixed-timestep (20 Hz) physics loop decoupled from the 60 FPS UI/render thread. }
  TSimWorkerThread = class(TThread)
  private
    FEngine: TSimEngine;
  protected
    procedure Execute; override;
  public
    constructor Create(AEngine: TSimEngine);
  end;

  { Master simulation orchestrator owning the planetary terrain, physics/thermal/comm
    subsystems, anomaly generator, scoring engine, command pipeline, and triple-buffered
    snapshot publisher. Designed for zero heap allocation during active ticks on Win32. }
  TSimEngine = class
  private
    FStateLock: TCriticalSection;
    FWorker: TSimWorkerThread;
    FIsRunning: Boolean;
    FMissionLoaded: Boolean;

    // Owned simulation modules
    FTerrain: TTerrainMap;
    FKinematics: TRoverKinematics;
    FPowerThermal: TPowerThermalModel;
    FComm: TCommOrbiterModel;
    FAnomalies: TAnomalyManager;
    FScorer: TMissionScorer;
    FCommandQueue: TRoverCommandQueue;
    FSnapshotBuf: TSimSnapshotBuffer;

    // Active configuration & simulation state
    FSpecs: TRoverSpecs;
    FScenario: TScenarioConfig;
    FRover: TRoverTelemetry;
    FEnv: TEnvTelemetry;
    FCommState: TCommTelemetry;
    FScore: TMissionScoreBreakdown;
    FOutcome: TMissionOutcome;
    FAlerts: TAlertFlags;

    FSiteCount: Integer;
    FSites: array[0..MAX_SCIENCE_SITES - 1] of TScienceSite;

    FTelemetryHistory: TTelemetryRingBuffer;
    FTelemetrySampleAccumSec: Single;
    FScoreEvalAccumSec: Single;

    // Pre-allocated dust particle pool (capped by MAX_DUST_PARTICLES for Win32 CPU)
    FMaxDustParticles: Integer;
    FParticleCount: Integer;
    FParticles: array[0..MAX_DUST_PARTICLES - 1] of TDustParticle;
    FParticleRng: Cardinal;

    // Active continuous command execution tracking
    FActiveCmdId: Integer;
    FActiveCmdElapsedSec: Single;
    FActiveCmdStartDistM: Single;
    FActiveCmdStartDataMB: Single;
    FActiveCmdSiteIdx: Integer;

    // Fixed-timestep pacing & thread-safe UI control targets
    FAccumulatorSec: Double;
    FFixedStepSec: Double;
    FMaxSubsteps: Integer;
    FTargetPaused: Boolean;
    FTargetTimeWarp: Integer;
    FDirtySnapshot: Boolean;
    FHasPendingAutosave: Boolean;

    // Private deterministic Xorshift32 PRNG for particle motion (thread-safe)
    function NextParticleRand: Cardinal; inline;
    function ParticleRandFloat: Single; inline;

    procedure EmitLog(ASev: TLogSeverity; const AMsg: string);
    procedure RecomputeSiteCounters;
    function FindNearestSite(const APos: TVec2f; AMaxDistM: Single;
      AUncollectedOnly: Boolean): Integer;
    procedure ResetActiveCommandTracking; inline;
    procedure InitDustParticles;
    procedure UpdateDustParticles(ADtSec: Single);
    procedure RecordTelemetrySample; inline;
    procedure EvaluateAlerts(ALinkAvailable: Boolean);
    procedure TriggerTerminalOutcome(AOutcome: TMissionOutcome; const AReasonMsg: string);

    procedure StepFixed(ADtSec: Single);
    procedure PublishSnapshot(AInterpAlpha: Single);
    procedure RunWorkerIteration(var ATimer: THighResTimer; var AIdleAccumSec: Double);
  public
    constructor Create;
    destructor Destroy; override;

    { Configures fixed-timestep and particle limits from app_settings.ini. }
    procedure Configure(AFixedStepSec: Double; AMaxSubsteps, AMaxDustParticles: Integer);

    { Loads a scenario, procedurally generates its 2048x2048 terrain, resets all
      subsystems, and publishes the initial frame-0 snapshot. }
    procedure LoadMission(const AScenario: TScenarioConfig; const ASpecs: TRoverSpecs);

    { Hot-applies updated rover specifications (e.g., after installing upgrades). }
    procedure ApplySpecs(const ASpecs: TRoverSpecs);

    { Starts or cleanly stops the background simulation worker thread. }
    procedure StartSimulation;
    procedure StopSimulation;

    { Non-blocking playback controls invoked by Main Thread UI widgets. }
    procedure SetPaused(APaused: Boolean);
    procedure SetTimeWarp(AWarp: Integer);
    procedure RequestSnapshotRefresh;

    { Consumes and resets the periodic/Sol-transition autosave trigger flag. }
    function ConsumeAutosaveTrigger: Boolean;

    { Serializes the full mutable simulation state into compact JSON for SQLite save slots. }
    function SerializeStateToJson: string;
    { Restores simulation state from a previously serialized JSON save slot.
      Requires LoadMission to have already generated the matching scenario terrain. }
    function DeserializeStateFromJson(const AJson: string): Boolean;

    { Computes persistent Research Points earned for the current mission outcome. }
    function ComputeEarnedResearchPoints: Integer;

    property Terrain: TTerrainMap read FTerrain;
    property Kinematics: TRoverKinematics read FKinematics;
    property CommModel: TCommOrbiterModel read FComm;
    property Scorer: TMissionScorer read FScorer;
    property CommandQueue: TRoverCommandQueue read FCommandQueue;
    property SnapshotBuffer: TSimSnapshotBuffer read FSnapshotBuf;
    property ActiveScenario: TScenarioConfig read FScenario;
    property ActiveSpecs: TRoverSpecs read FSpecs;
    property IsRunning: Boolean read FIsRunning;
    property MissionLoaded: Boolean read FMissionLoaded;
  end;

implementation

const
  PARTICLE_VIEW_RADIUS_M = 460.0;
  SCORE_EVAL_STEP_SEC    = 10.0;
  RECAL_POWER_W          = 25.0;
  IDLE_PUBLISH_SEC       = 0.033; // ~30 Hz UI draft sync when simulation is paused

{ TSimWorkerThread }

constructor TSimWorkerThread.Create(AEngine: TSimEngine);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FEngine := AEngine;
end;

procedure TSimWorkerThread.Execute;
var
  Timer: THighResTimer;
  IdleAccumSec: Double;
begin
  SetWinTimerResolution1ms(True);
  try
    Timer.Start;
    IdleAccumSec := 0.0;

    while not Terminated do
      FEngine.RunWorkerIteration(Timer, IdleAccumSec);
  finally
    SetWinTimerResolution1ms(False);
  end;
end;

{ TSimEngine }

constructor TSimEngine.Create;
begin
  inherited Create;
  FStateLock := TCriticalSection.Create;
  FWorker := nil;
  FIsRunning := False;
  FMissionLoaded := False;

  FTerrain := TTerrainMap.Create;
  FKinematics := TRoverKinematics.Create;
  FPowerThermal := TPowerThermalModel.Create;
  FComm := TCommOrbiterModel.Create;
  FAnomalies := TAnomalyManager.Create;
  FScorer := TMissionScorer.Create;
  FCommandQueue := TRoverCommandQueue.Create;
  FSnapshotBuf := TSimSnapshotBuffer.Create;

  FFixedStepSec := FIXED_TIMESTEP_SEC;
  FMaxSubsteps := MAX_SUBSTEPS_PER_TICK;
  FMaxDustParticles := MAX_DUST_PARTICLES;
  FParticleRng := $2468ACE1;
  FTargetPaused := True;
  FTargetTimeWarp := 1;
  FDirtySnapshot := False;
  FHasPendingAutosave := False;

  ResetActiveCommandTracking;
end;

destructor TSimEngine.Destroy;
begin
  StopSimulation;

  FSnapshotBuf.Free;
  FCommandQueue.Free;
  FScorer.Free;
  FAnomalies.Free;
  FComm.Free;
  FPowerThermal.Free;
  FKinematics.Free;
  FTerrain.Free;
  FStateLock.Free;

  inherited Destroy;
end;

procedure TSimEngine.Configure(AFixedStepSec: Double; AMaxSubsteps,
  AMaxDustParticles: Integer);
begin
  FStateLock.Enter;
  try
    FFixedStepSec := EnsureRange(AFixedStepSec, 0.01, 0.25);
    FMaxSubsteps := EnsureRange(AMaxSubsteps, 1, 120);
    FMaxDustParticles := EnsureRange(AMaxDustParticles, 0, MAX_DUST_PARTICLES);
  finally
    FStateLock.Leave;
  end;
end;

function TSimEngine.NextParticleRand: Cardinal; inline;
var
  X: Cardinal;
begin
  X := FParticleRng;
  X := X xor (X shl 13);
  X := X xor (X shr 17);
  X := X xor (X shl 5);
  FParticleRng := X;
  Result := X;
end;

function TSimEngine.ParticleRandFloat: Single; inline;
begin
  Result := Single(NextParticleRand and $00FFFFFF) * (1.0 / 16777216.0);
end;

procedure TSimEngine.EmitLog(ASev: TLogSeverity; const AMsg: string);
var
  Entry: TLogEntry;
begin
  Entry.Sol := FEnv.CurrentSol;
  Entry.MissionHour := FEnv.SolHour;
  Entry.Severity := ASev;
  Entry.Message := AMsg;
  FSnapshotBuf.PushLog(Entry);
end;

procedure TSimEngine.RecomputeSiteCounters;
var
  I, PrimTot, PrimUp, BonusUp: Integer;
begin
  PrimTot := 0;
  PrimUp := 0;
  BonusUp := 0;

  for I := 0 to FSiteCount - 1 do
  begin
    if FSites[I].IsPrimary then
    begin
      Inc(PrimTot);
      if FSites[I].IsUploaded then
        Inc(PrimUp);
    end
    else if FSites[I].IsUploaded then
      Inc(BonusUp);
  end;

  FRover.PrimaryTotalCount := PrimTot;
  FRover.PrimaryUploadedCount := PrimUp;
  FRover.BonusUploadedCount := BonusUp;
end;

function TSimEngine.FindNearestSite(const APos: TVec2f; AMaxDistM: Single;
  AUncollectedOnly: Boolean): Integer;
var
  I, BestIdx: Integer;
  D, BestDist: Single;
begin
  BestIdx := -1;
  BestDist := AMaxDistM;

  for I := 0 to FSiteCount - 1 do
  begin
    if AUncollectedOnly and FSites[I].IsCollected then
      Continue;

    D := Vec2fDist(APos, FSites[I].Pos);
    if D <= BestDist then
    begin
      BestDist := D;
      BestIdx := I;
    end;
  end;

  Result := BestIdx;
end;

procedure TSimEngine.ResetActiveCommandTracking; inline;
begin
  FActiveCmdId := 0;
  FActiveCmdElapsedSec := 0.0;
  FActiveCmdStartDistM := 0.0;
  FActiveCmdStartDataMB := 0.0;
  FActiveCmdSiteIdx := -1;
end;

procedure TSimEngine.InitDustParticles;
var
  I: Integer;
begin
  FillChar(FParticles, SizeOf(FParticles), 0);
  FParticleCount := FMaxDustParticles;
  for I := 0 to FParticleCount - 1 do
  begin
    FParticles[I].Pos.X := FRover.Pos.X + (ParticleRandFloat * 2.0 - 1.0) * PARTICLE_VIEW_RADIUS_M;
    FParticles[I].Pos.Y := FRover.Pos.Y + (ParticleRandFloat * 2.0 - 1.0) * PARTICLE_VIEW_RADIUS_M;
    FParticles[I].Vel := Vec2f(0.0, 0.0);
    FParticles[I].LifeSec := ParticleRandFloat * 4.0;
    FParticles[I].MaxLifeSec := 2.5 + ParticleRandFloat * 3.0;
    FParticles[I].SizePx := 1.5 + ParticleRandFloat * 2.5;
    FParticles[I].Active := False;
  end;
end;

procedure TSimEngine.UpdateDustParticles(ADtSec: Single);
var
  I, DesiredActive: Integer;
  WindX, WindY, Spd: Single;
  P: ^TDustParticle;
begin
  case FEnv.Weather of
    wsDustStorm:
      begin
        DesiredActive := FMaxDustParticles;
        WindX := 28.0;
        WindY := -11.0;
      end;
    wsDusty:
      begin
        DesiredActive := Min(FMaxDustParticles, 14);
        WindX := 11.0;
        WindY := -4.0;
      end;
  else
    begin
      if (FRover.State = rsMoving) and (FRover.ActualSpeedMps > 0.02) then
        DesiredActive := Min(FMaxDustParticles, 6)
      else
        DesiredActive := 0;
      WindX := 3.5;
      WindY := -1.2;
    end;
  end;

  FParticleCount := DesiredActive;
  for I := 0 to DesiredActive - 1 do
  begin
    P := @FParticles[I];
    if not P^.Active then
    begin
      P^.Active := True;
      if FEnv.Weather = wsClear then
      begin
        // Spawn wheel dust plume directly around the moving chassis
        P^.Pos.X := FRover.Pos.X + (ParticleRandFloat * 2.0 - 1.0) * 6.0;
        P^.Pos.Y := FRover.Pos.Y + (ParticleRandFloat * 2.0 - 1.0) * 6.0;
        P^.MaxLifeSec := 1.2 + ParticleRandFloat * 1.4;
      end
      else
      begin
        P^.Pos.X := FRover.Pos.X + (ParticleRandFloat * 2.0 - 1.0) * PARTICLE_VIEW_RADIUS_M;
        P^.Pos.Y := FRover.Pos.Y + (ParticleRandFloat * 2.0 - 1.0) * PARTICLE_VIEW_RADIUS_M;
        P^.MaxLifeSec := 2.0 + ParticleRandFloat * 3.0;
      end;
      P^.LifeSec := 0.0;
      Spd := 0.75 + ParticleRandFloat * 0.65;
      P^.Vel.X := WindX * Spd;
      P^.Vel.Y := WindY * Spd;
      P^.SizePx := 1.5 + ParticleRandFloat * 2.5;
    end
    else
    begin
      P^.Pos.X := P^.Pos.X + P^.Vel.X * ADtSec;
      P^.Pos.Y := P^.Pos.Y + P^.Vel.Y * ADtSec;
      P^.LifeSec := P^.LifeSec + ADtSec;

      if (P^.LifeSec >= P^.MaxLifeSec) or
         (Abs(P^.Pos.X - FRover.Pos.X) > PARTICLE_VIEW_RADIUS_M * 1.15) or
         (Abs(P^.Pos.Y - FRover.Pos.Y) > PARTICLE_VIEW_RADIUS_M * 1.15) then
        P^.Active := False;
    end;
  end;

  for I := DesiredActive to FMaxDustParticles - 1 do
    FParticles[I].Active := False;
end;

procedure TSimEngine.RecordTelemetrySample; inline;
var
  Pt: TTelemetryPoint;
begin
  Pt.SimHours := FEnv.TotalSimSec / 3600.0;
  Pt.BatteryWh := Single(FRover.BatteryWh);
  Pt.CoreTempC := FRover.CoreTempC;
  Pt.SlopeDeg := FRover.SlopeDeg;
  FTelemetryHistory.Push(Pt);
end;

procedure TSimEngine.EvaluateAlerts(ALinkAvailable: Boolean);
var
  Flags: TAlertFlags;
  BatPct: Double;
begin
  Flags := [];

  if FRover.BatteryMaxCapWh > 1.0 then
    BatPct := (FRover.BatteryWh / FRover.BatteryMaxCapWh) * 100.0
  else
    BatPct := 0.0;

  if BatPct < BATTERY_WARN_PCT then
    Include(Flags, afLowBattery);

  if FRover.SlipPct >= SLIP_WARN_PCT then
    Include(Flags, afHighSlip);

  if (FRover.CoreTempC < FSpecs.DamageLowTempC) or (FRover.CoreTempC > FSpecs.DamageHighTempC) then
    Include(Flags, afTempCrit)
  else if (FRover.CoreTempC < FSpecs.SafeMinTempC) or (FRover.CoreTempC > FSpecs.SafeMaxTempC) then
    Include(Flags, afTempWarn);

  if FEnv.Weather = wsDustStorm then
    Include(Flags, afDustStorm);

  if FEnv.RadWarningActive then
    Include(Flags, afRadWarning);

  if FEnv.RadBlackoutActive then
    Include(Flags, afRadBlackout);

  if FRover.ActuatorJammed then
    Include(Flags, afActuatorJam);

  if FRover.StoredDataMB >= (FRover.MaxDataMB - 1.0) then
    Include(Flags, afStorageFull);

  if not ALinkAvailable then
    Include(Flags, afNoSignal);

  if FRover.SlopeDeg >= FSpecs.HighSlipSlopeMinDeg then
    Include(Flags, afSteepSlope);

  FAlerts := Flags;
end;

procedure TSimEngine.TriggerTerminalOutcome(AOutcome: TMissionOutcome;
  const AReasonMsg: string);
begin
  if FOutcome <> moInProgress then
    Exit;

  FOutcome := AOutcome;
  FTargetPaused := True;
  FEnv.IsPaused := True;

  if AOutcome = moVictory then
  begin
    FRover.State := rsIdle;
    EmitLog(lsSci, AReasonMsg);
  end
  else
  begin
    FRover.State := rsFailed;
    FRover.ActualSpeedMps := 0.0;
    FCommandQueue.CancelAllActiveAndQueued;
    ResetActiveCommandTracking;
    EmitLog(lsCrit, AReasonMsg);
  end;

  FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);
  FDirtySnapshot := True;
end;

procedure TSimEngine.LoadMission(const AScenario: TScenarioConfig;
  const ASpecs: TRoverSpecs);
var
  WasRunning: Boolean;
  InitCommRes: TCommStepResult;
begin
  WasRunning := FIsRunning;
  if WasRunning then
    StopSimulation;

  FStateLock.Enter;
  try
    FScenario := AScenario;
    FSpecs := ASpecs;

    // 1. Generate deterministic 2048x2048 terrain for this sector
    FTerrain.Generate(FScenario);

    // 2. Reset subsystems and clear buffers
    FKinematics.Reset(FSpecs);
    FPowerThermal.Reset(FSpecs, FScenario);
    FComm.Reset(FSpecs, FScenario);
    FAnomalies.Reset(FTerrain, FSpecs, FScenario);
    FScorer.Reset(FSpecs, FScenario);
    FCommandQueue.ClearAll;
    FSnapshotBuf.Reset;
    FTelemetryHistory.Clear;
    ResetActiveCommandTracking;

    // 3. Initialize planetary clock and environment
    FillChar(FEnv, SizeOf(TEnvTelemetry), 0);
    FEnv.CurrentSol := Max(1, FScenario.StartSol);
    FEnv.MaxSols := Max(1, FScenario.MaxSols);
    FEnv.SolHour := EnsureRange(FScenario.StartHour, 0.0, SOL_DURATION_HOURS - 0.01);
    FEnv.TotalSimSec := 0.0;
    FEnv.TimeWarp := 1;
    FEnv.IsPaused := False;
    FEnv.Weather := wsClear;
    FEnv.AtmosphericClarity := 1.0;

    FPowerThermal.UpdateEnvironment(FEnv);

    // 4. Initialize rover state
    FillChar(FRover, SizeOf(TRoverTelemetry), 0);
    FRover.Pos := FScenario.InitPos;
    FRover.PrevPos := FScenario.InitPos;
    FRover.HeadingDeg := FScenario.InitHeadingDeg;
    FRover.PrevHeadingDeg := FScenario.InitHeadingDeg;
    FRover.AntennaAngleDeg := FScenario.InitHeadingDeg;
    FRover.State := rsIdle;
    FRover.PowerMode := pmExploration;
    FRover.HeaterLevel := hlOff;
    FRover.LidarEnabled := False;
    FRover.ActuatorJammed := False;
    FRover.TargetSpeedMps := EnsureRange(0.15, FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps);
    FRover.BatteryMaxCapWh := FSpecs.BatteryCapacityWh;
    FRover.BatteryWh := EnsureRange(FScenario.InitBatteryWh, 0.0, FRover.BatteryMaxCapWh);
    FRover.DustPct := EnsureRange(FScenario.InitDustPct, 0.0, 100.0);
    FRover.ChassisIntegrityPct := EnsureRange(FScenario.InitChassisIntegrityPct, 10.0, 100.0);
    FRover.CoreTempC := EnsureRange(FScenario.InitCoreTempC, FSpecs.MinTempC, FSpecs.MaxTempC);
    FRover.MaxDataMB := FSpecs.MaxScienceMemoryMb;
    FRover.StoredDataMB := 0.0;
    FRover.InShadow := FTerrain.IsPointInShadow(
      FRover.Pos.X, FRover.Pos.Y, FEnv.SunAzimuthDeg, FEnv.SunElevationDeg
    );

    FKinematics.SampleStaticFootprint(FTerrain, FRover);

    // 5. Copy science target sites and counters
    FSiteCount := Min(FScenario.SiteCount, MAX_SCIENCE_SITES);
    FillChar(FSites, SizeOf(FSites), 0);
    if FSiteCount > 0 then
      Move(FScenario.Sites[0], FSites[0], FSiteCount * SizeOf(TScienceSite));
    RecomputeSiteCounters;

    // 6. Initialize communication telemetry for frame 0
    FillChar(FCommState, SizeOf(TCommTelemetry), 0);
    FComm.Step(FTerrain, FRover, FEnv, FCommState, FSites, FSiteCount, False, 0.0, InitCommRes);

    // 7. Reset mission outcome, alerts, score, particles, and initial history sample
    FOutcome := moInProgress;
    EvaluateAlerts(InitCommRes.LinkAvailable);
    FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);

    FParticleRng := FScenario.TerrainSeed xor $55AA33CC;
    if FParticleRng = 0 then
      FParticleRng := $2468ACE1;
    InitDustParticles;

    FTelemetrySampleAccumSec := 0.0;
    FScoreEvalAccumSec := 0.0;
    RecordTelemetrySample;

    FAccumulatorSec := 0.0;
    FTargetPaused := False;
    FTargetTimeWarp := 1;
    FHasPendingAutosave := False;
    FMissionLoaded := True;

    EmitLog(lsInfo, Format('Mission initialized: %s (Sol %d / %d).',
      [FScenario.Title, FEnv.CurrentSol, FEnv.MaxSols]));

    PublishSnapshot(1.0);
  finally
    FStateLock.Leave;
  end;

  if WasRunning then
    StartSimulation;
end;

procedure TSimEngine.ApplySpecs(const ASpecs: TRoverSpecs);
var
  OldCap, CapDelta: Double;
begin
  FStateLock.Enter;
  try
    OldCap := FSpecs.BatteryCapacityWh;
    FSpecs := ASpecs;
    FKinematics.ApplySpecs(FSpecs);
    FPowerThermal.ApplySpecs(FSpecs);
    FComm.ApplySpecs(FSpecs);
    FAnomalies.ApplySpecs(FSpecs);

    // Expand current battery ceiling cleanly if high-density battery pack was unlocked
    CapDelta := Double(FSpecs.BatteryCapacityWh) - OldCap;
    if CapDelta > 0.0 then
    begin
      FRover.BatteryMaxCapWh := FRover.BatteryMaxCapWh + CapDelta;
      FRover.BatteryWh := Min(FRover.BatteryMaxCapWh, FRover.BatteryWh + CapDelta);
    end;
    FRover.MaxDataMB := FSpecs.MaxScienceMemoryMb;
    FDirtySnapshot := True;
  finally
    FStateLock.Leave;
  end;
end;

procedure TSimEngine.StartSimulation;
begin
  if FIsRunning then
    Exit;

  FWorker := TSimWorkerThread.Create(Self);
  FIsRunning := True;
  FWorker.Start;
end;

procedure TSimEngine.StopSimulation;
begin
  if not FIsRunning then
    Exit;

  if FWorker <> nil then
  begin
    FWorker.Terminate;
    FWorker.WaitFor;
    FreeAndNil(FWorker);
  end;
  FIsRunning := False;
end;

procedure TSimEngine.SetPaused(APaused: Boolean);
begin
  FTargetPaused := APaused;
  if (not APaused) and (FTargetTimeWarp <= 0) then
    FTargetTimeWarp := 1;
  FDirtySnapshot := True;
end;

procedure TSimEngine.SetTimeWarp(AWarp: Integer);
begin
  if AWarp <= 0 then
  begin
    FTargetPaused := True;
    FTargetTimeWarp := 0;
  end
  else
  begin
    FTargetPaused := False;
    FTargetTimeWarp := EnsureRange(AWarp, 1, 60);
  end;
  FDirtySnapshot := True;
end;

procedure TSimEngine.RequestSnapshotRefresh;
begin
  FDirtySnapshot := True;
end;

function TSimEngine.ConsumeAutosaveTrigger: Boolean;
begin
  FStateLock.Enter;
  try
    Result := FHasPendingAutosave;
    FHasPendingAutosave := False;
  finally
    FStateLock.Leave;
  end;
end;

procedure TSimEngine.StepFixed(ADtSec: Single);
var
  Cmd: TRoverCommand;
  HasCmd, IsNewCmd, WantUpload: Boolean;
  MotorPowerW, MotorWasteHeatW, SubsystemWorkW: Single;
  KinRes: TKinematicsStepResult;
  PTRes: TPowerThermalStepResult;
  CommRes: TCommStepResult;
  AnomRes: TAnomalyStepResult;
  TrackStamp: TWheelTrackStamp;
  RemDist, ProgPct, NeedMB: Single;
  SiteIdx, CorruptedCmds: Integer;
begin
  if (not FMissionLoaded) or (FOutcome <> moInProgress) then
    Exit;

  // 1. Advance planetary Sol clock
  FEnv.TotalSimSec := FEnv.TotalSimSec + Double(ADtSec);
  FEnv.SolHour := FEnv.SolHour + (Double(ADtSec) / 3600.0);
  while FEnv.SolHour >= SOL_DURATION_HOURS do
  begin
    FEnv.SolHour := FEnv.SolHour - SOL_DURATION_HOURS;
    Inc(FEnv.CurrentSol);
    if FEnv.CurrentSol > FEnv.MaxSols then
    begin
      FEnv.CurrentSol := FEnv.MaxSols;
      TriggerTerminalOutcome(moFailTimeout, 'Mission deadline expired: Maximum Sol limit exceeded.');
      Exit;
    end;
    FHasPendingAutosave := True;
    EmitLog(lsInfo, Format('Sol %d dawn transition. Autosave checkpoint queued.', [FEnv.CurrentSol]));
  end;

  // 2. Update sun angles & diurnal surface temperature
  FPowerThermal.UpdateEnvironment(FEnv);

  // 3. Advance command uplink latency countdown (pauses only during solar radiation blackout)
  FCommandQueue.TickUplinkLatency(ADtSec, not FEnv.RadBlackoutActive);

  // 4. Execute active rover command
  MotorPowerW := 0.0;
  MotorWasteHeatW := 0.0;
  SubsystemWorkW := 0.0;
  WantUpload := False;
  FillChar(KinRes, SizeOf(TKinematicsStepResult), 0);

  HasCmd := FCommandQueue.AcquireCurrentCommand(Cmd);
  if not HasCmd then
  begin
    ResetActiveCommandTracking;
    if FRover.PowerMode = pmThermalHibernate then
      FRover.State := rsHibernating
    else if FRover.State <> rsEmergencyHalt then
      FRover.State := rsIdle;
    FKinematics.SampleStaticFootprint(FTerrain, FRover);
  end
  else
  begin
    IsNewCmd := (Cmd.CmdId <> FActiveCmdId);
    if IsNewCmd then
    begin
      FActiveCmdId := Cmd.CmdId;
      FActiveCmdElapsedSec := 0.0;
      FActiveCmdStartDistM := Max(1.0, Vec2fDist(FRover.Pos, Cmd.TargetPos));
      FActiveCmdStartDataMB := Max(0.1, FRover.StoredDataMB);
      FActiveCmdSiteIdx := -1;
    end;

    case Cmd.CmdType of
      // --- Instantaneous Configuration & Safety Directives ---
      cmdSetPowerMode:
        begin
          FRover.PowerMode := TPowerMode(EnsureRange(Cmd.ParamInt, Ord(Low(TPowerMode)), Ord(High(TPowerMode))));
          if FRover.PowerMode in [pmThermalHibernate, pmSafeMode] then
            FRover.LidarEnabled := False;
          if FRover.PowerMode = pmThermalHibernate then
            FRover.State := rsHibernating
          else if FRover.State = rsHibernating then
            FRover.State := rsIdle;
          EmitLog(lsInfo, 'Power mode set to ' + PowerModeToStr(FRover.PowerMode) + '.');
          FCommandQueue.FinishActiveCommand(True);
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
        end;

      cmdSetHeater:
        begin
          FRover.HeaterLevel := THeaterLevel(EnsureRange(Cmd.ParamInt, Ord(Low(THeaterLevel)), Ord(High(THeaterLevel))));
          case FRover.HeaterLevel of
            hlOff:    EmitLog(lsInfo, 'Thermal heater switched OFF.');
            hlLevel1: EmitLog(lsInfo, Format('Thermal heater set to LEVEL 1 (%.0f W).', [FSpecs.HeaterL1W]));
            hlLevel2: EmitLog(lsInfo, Format('Thermal heater set to LEVEL 2 (%.0f W).', [FSpecs.HeaterL2W]));
          end;
          FCommandQueue.FinishActiveCommand(True);
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
        end;

      cmdSetLidar:
        begin
          FRover.LidarEnabled := (Cmd.ParamInt <> 0);
          if FRover.LidarEnabled then
            EmitLog(lsInfo, Format('Hazard LiDAR scanner ON (Range %.0f m).', [FSpecs.LidarRangeM]))
          else
            EmitLog(lsInfo, 'Hazard LiDAR scanner OFF.');
          FCommandQueue.FinishActiveCommand(True);
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
        end;

      cmdSetSpeed:
        begin
          FRover.TargetSpeedMps := EnsureRange(Cmd.ParamFloat, FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps);
          EmitLog(lsInfo, Format('Target drive speed set to %.2f m/s.', [FRover.TargetSpeedMps]));
          FCommandQueue.FinishActiveCommand(True);
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
        end;

      cmdEmergencyHalt:
        begin
          FRover.State := rsEmergencyHalt;
          FRover.ActualSpeedMps := 0.0;
          FScorer.RecordEmergencyHalt;
          FCommandQueue.FinishActiveCommand(True);
          FCommandQueue.CancelAllActiveAndQueued;
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          EmitLog(lsWarn, 'EMERGENCY HALT executed. All motors locked and queue purged.');
        end;

      cmdClearQueue:
        begin
          FRover.State := rsIdle;
          FRover.ActualSpeedMps := 0.0;
          FCommandQueue.FinishActiveCommand(True);
          FCommandQueue.CancelAllActiveAndQueued;
          ResetActiveCommandTracking;
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          EmitLog(lsInfo, 'Remote command queue cleared.');
        end;

      // --- Waypoint Navigation ---
      cmdMoveTo:
        begin
          if FRover.PowerMode in [pmThermalHibernate, pmSafeMode] then
          begin
            EmitLog(lsWarn, 'Navigation rejected: Exit Hibernation/Safe Mode first.');
            FCommandQueue.FinishActiveCommand(False);
            ResetActiveCommandTracking;
            FKinematics.SampleStaticFootprint(FTerrain, FRover);
          end
          else if (FRover.BatteryWh <= 0.1) and (FRover.SolarInputW < (FSpecs.AvionicsBaseLoadW + 15.0)) then
          begin
            FRover.State := rsIdle;
            FRover.ActualSpeedMps := 0.0;
            FKinematics.SampleStaticFootprint(FTerrain, FRover);
          end
          else
          begin
            FRover.State := rsMoving;
            if Cmd.TargetSpeedMps >= FSpecs.MinTargetSpeedMps then
              FRover.TargetSpeedMps := EnsureRange(Cmd.TargetSpeedMps, FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps);

            if not FKinematics.StepNavigation(FTerrain, FRover, Cmd.TargetPos,
              FRover.TargetSpeedMps, ADtSec, KinRes) then
            begin
              if KinRes.RolledOver then
              begin
                TriggerTerminalOutcome(moFailRollover,
                  Format('CRITICAL ROLLOVER: Chassis overturned on %.1f deg slope.', [FRover.SlopeDeg]));
                Exit;
              end
              else if KinRes.Immobilized then
              begin
                TriggerTerminalOutcome(moFailImmobilized,
                  'CRITICAL IMMOBILIZATION: 100% loose-sand slip with depleted escape energy.');
                Exit;
              end;
            end;

            MotorPowerW := KinRes.MotorPowerW;
            MotorWasteHeatW := KinRes.MotorWasteHeatW;

            if KinRes.SlipIncident then
            begin
              FScorer.RecordHighSlipIncident;
              EmitLog(lsWarn, Format('High wheel slip detected (%.0f%%) on %s.',
                [FRover.SlipPct, SurfaceTypeToStr(FRover.Surface)]));
            end;

            if KinRes.ShouldEmitTrack then
            begin
              TrackStamp.PrevPos := FRover.PrevPos;
              TrackStamp.Pos := FRover.Pos;
              TrackStamp.HeadingDeg := FRover.HeadingDeg;
              TrackStamp.SlipPct := FRover.SlipPct;
              TrackStamp.Surface := FRover.Surface;
              FSnapshotBuf.PushWheelTrack(TrackStamp);
            end;

            RemDist := Vec2fDist(FRover.Pos, Cmd.TargetPos);
            ProgPct := EnsureRange((1.0 - (RemDist / FActiveCmdStartDistM)) * 100.0, 0.0, 99.0);
            FCommandQueue.UpdateActiveProgress(ProgPct);

            if KinRes.Arrived then
            begin
              FRover.State := rsIdle;
              FCommandQueue.FinishActiveCommand(True);
              ResetActiveCommandTracking;
              EmitLog(lsInfo, Format('Waypoint reached at (%.0f, %.0f).', [FRover.Pos.X, FRover.Pos.Y]));
            end;
          end;
        end;

      // --- Core Sample Drilling (65 W, 30 sim mins, slope <= 12 deg) ---
      cmdCoreDrill:
        begin
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          if IsNewCmd then
          begin
            if FRover.PowerMode in [pmThermalHibernate, pmSafeMode] then
            begin
              EmitLog(lsWarn, 'Core drill rejected: Exit Hibernation/Safe Mode first.');
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else if FRover.SlopeDeg > FSpecs.MaxDrillSlopeDeg then
            begin
              EmitLog(lsWarn, Format('Core drill aborted: Slope %.1f deg exceeds %.0f deg limit.',
                [FRover.SlopeDeg, FSpecs.MaxDrillSlopeDeg]));
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else
            begin
              SiteIdx := FindNearestSite(FRover.Pos, SITE_INTERACT_RADIUS_M, True);
              if SiteIdx < 0 then
              begin
                EmitLog(lsWarn, 'Core drill aborted: No uncollected geology target within 12 m.');
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else if not FSites[SiteIdx].DrillRequired then
              begin
                EmitLog(lsWarn, Format('%s requires Spectrometer Scan, not Core Drill.', [FSites[SiteIdx].Name]));
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else if (FRover.StoredDataMB + FSites[SiteIdx].DataSizeMB) > (FRover.MaxDataMB + 0.01) then
              begin
                EmitLog(lsWarn, 'Core drill aborted: Insufficient onboard science memory. Upload data first.');
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else
              begin
                FActiveCmdSiteIdx := SiteIdx;
                // Resume partial drilling progress if previously interrupted by power loss
                FActiveCmdElapsedSec := EnsureRange(FSites[SiteIdx].CollectProgressPct / 100.0, 0.0, 0.99) * FSpecs.DrillDurationSec;
                EmitLog(lsInfo, Format('Core drilling started at %s (%.0f min).',
                  [FSites[SiteIdx].Name, (FSpecs.DrillDurationSec - FActiveCmdElapsedSec) / 60.0]));
              end;
            end;
          end;

          if FActiveCmdSiteIdx >= 0 then
          begin
            if (FRover.BatteryWh <= 0.1) and (FRover.SolarInputW < (FSpecs.DrillPowerW + FSpecs.AvionicsBaseLoadW)) then
            begin
              EmitLog(lsWarn, 'Core drill interrupted: Insufficient battery power.');
              FRover.State := rsIdle;
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else
            begin
              FRover.State := rsDrilling;
              SubsystemWorkW := FSpecs.DrillPowerW;
              FActiveCmdElapsedSec := FActiveCmdElapsedSec + ADtSec;
              ProgPct := EnsureRange((FActiveCmdElapsedSec / Max(1.0, FSpecs.DrillDurationSec)) * 100.0, 0.0, 100.0);
              FSites[FActiveCmdSiteIdx].CollectProgressPct := ProgPct;
              FCommandQueue.UpdateActiveProgress(ProgPct);

              if FActiveCmdElapsedSec >= FSpecs.DrillDurationSec then
              begin
                FSites[FActiveCmdSiteIdx].IsCollected := True;
                FSites[FActiveCmdSiteIdx].CollectProgressPct := 100.0;
                FRover.StoredDataMB := Min(FRover.MaxDataMB, FRover.StoredDataMB + FSites[FActiveCmdSiteIdx].DataSizeMB);
                FRover.State := rsIdle;
                EmitLog(lsSci, Format('Core sample secured: %s (+%.0f MB).',
                  [FSites[FActiveCmdSiteIdx].Name, FSites[FActiveCmdSiteIdx].DataSizeMB]));
                FCommandQueue.FinishActiveCommand(True);
                ResetActiveCommandTracking;
              end;
            end;
          end;
        end;

      // --- Spectrometer Scan (35 W, 15 sim mins) ---
      cmdSpecScan:
        begin
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          if IsNewCmd then
          begin
            if FRover.PowerMode in [pmThermalHibernate, pmSafeMode] then
            begin
              EmitLog(lsWarn, 'Spectrometer scan rejected: Exit Hibernation/Safe Mode first.');
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else
            begin
              SiteIdx := FindNearestSite(FRover.Pos, SITE_INTERACT_RADIUS_M, True);
              if SiteIdx < 0 then
              begin
                EmitLog(lsWarn, 'Spectrometer scan aborted: No uncollected geology target within 12 m.');
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else if FSites[SiteIdx].DrillRequired then
              begin
                EmitLog(lsWarn, Format('%s requires Core Drill extraction.', [FSites[SiteIdx].Name]));
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else if (FRover.StoredDataMB + FSites[SiteIdx].DataSizeMB) > (FRover.MaxDataMB + 0.01) then
              begin
                EmitLog(lsWarn, 'Spectrometer scan aborted: Science storage full.');
                FCommandQueue.FinishActiveCommand(False);
                ResetActiveCommandTracking;
              end
              else
              begin
                FActiveCmdSiteIdx := SiteIdx;
                // Resume partial scan progress if previously interrupted by power loss
                FActiveCmdElapsedSec := EnsureRange(FSites[SiteIdx].CollectProgressPct / 100.0, 0.0, 0.99) * FSpecs.SpecDurationSec;
                EmitLog(lsInfo, Format('Spectrometer scan started at %s (%.0f min).',
                  [FSites[SiteIdx].Name, (FSpecs.SpecDurationSec - FActiveCmdElapsedSec) / 60.0]));
              end;
            end;
          end;

          if FActiveCmdSiteIdx >= 0 then
          begin
            if (FRover.BatteryWh <= 0.1) and (FRover.SolarInputW < (FSpecs.SpecPowerW + FSpecs.AvionicsBaseLoadW)) then
            begin
              EmitLog(lsWarn, 'Spectrometer scan interrupted: Insufficient battery power.');
              FRover.State := rsIdle;
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else
            begin
              FRover.State := rsScanning;
              SubsystemWorkW := FSpecs.SpecPowerW;
              FActiveCmdElapsedSec := FActiveCmdElapsedSec + ADtSec;
              ProgPct := EnsureRange((FActiveCmdElapsedSec / Max(1.0, FSpecs.SpecDurationSec)) * 100.0, 0.0, 100.0);
              FSites[FActiveCmdSiteIdx].CollectProgressPct := ProgPct;
              FCommandQueue.UpdateActiveProgress(ProgPct);

              if FActiveCmdElapsedSec >= FSpecs.SpecDurationSec then
              begin
                FSites[FActiveCmdSiteIdx].IsCollected := True;
                FSites[FActiveCmdSiteIdx].CollectProgressPct := 100.0;
                FRover.StoredDataMB := Min(FRover.MaxDataMB, FRover.StoredDataMB + FSites[FActiveCmdSiteIdx].DataSizeMB);
                FRover.State := rsIdle;
                EmitLog(lsSci, Format('Spectrometer assay logged: %s (+%.0f MB).',
                  [FSites[FActiveCmdSiteIdx].Name, FSites[FActiveCmdSiteIdx].DataSizeMB]));
                FCommandQueue.FinishActiveCommand(True);
                ResetActiveCommandTracking;
              end;
            end;
          end;
        end;

      // --- Orbiter Science Data Uplink (80 W while transmitting) ---
      cmdUplinkData:
        begin
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          if FRover.StoredDataMB <= 0.001 then
          begin
            EmitLog(lsInfo, 'Science memory empty: No payload pending uplink.');
            FRover.State := rsIdle;
            FCommandQueue.FinishActiveCommand(True);
            ResetActiveCommandTracking;
          end
          else if FRover.PowerMode in [pmThermalHibernate, pmSafeMode] then
          begin
            EmitLog(lsWarn, 'Uplink rejected: Exit Hibernation/Safe Mode first.');
            FCommandQueue.FinishActiveCommand(False);
            ResetActiveCommandTracking;
          end
          else
          begin
            if IsNewCmd then
              EmitLog(lsInfo, Format('Initiating high-gain orbiter uplink (%.0f MB queued).', [FRover.StoredDataMB]));
            FRover.State := rsUploading;
            WantUpload := True;
          end;
        end;

      // --- Solar Array Vibration Dust Shedding (15 Wh, 10 sim mins -> -25% dust) ---
      cmdShedDust:
        begin
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          if IsNewCmd then
          begin
            if FRover.BatteryWh < FSpecs.DustShedEnergyWh then
            begin
              EmitLog(lsWarn, Format('Dust shedding aborted: Requires at least %.0f Wh battery.',
                [FSpecs.DustShedEnergyWh]));
              FCommandQueue.FinishActiveCommand(False);
              ResetActiveCommandTracking;
            end
            else
              EmitLog(lsInfo, 'Solar array piezoelectric dust shedding initiated (10 min).');
          end;

          if FActiveCmdId = Cmd.CmdId then
          begin
            FRover.State := rsSheddingDust;
            FActiveCmdElapsedSec := FActiveCmdElapsedSec + ADtSec;
            ProgPct := EnsureRange((FActiveCmdElapsedSec / Max(1.0, FSpecs.DustShedDurationSec)) * 100.0, 0.0, 100.0);
            FCommandQueue.UpdateActiveProgress(ProgPct);

            if FActiveCmdElapsedSec >= FSpecs.DustShedDurationSec then
            begin
              if FPowerThermal.ExecuteDustShed(FRover) then
              begin
                EmitLog(lsInfo, Format('Dust shedding complete. Panel dust reduced to %.1f%%.', [FRover.DustPct]));
                FCommandQueue.FinishActiveCommand(True);
              end
              else
              begin
                EmitLog(lsWarn, 'Dust shedding failed: Battery dropped below 15 Wh.');
                FCommandQueue.FinishActiveCommand(False);
              end;
              FRover.State := rsIdle;
              ResetActiveCommandTracking;
            end;
          end;
        end;

      // --- Steering Actuator Recalibration (15 sim mins) ---
      cmdRecalibrate:
        begin
          FKinematics.SampleStaticFootprint(FTerrain, FRover);
          if IsNewCmd then
            EmitLog(lsInfo, 'Steering actuator recalibration started (15 min).');

          FRover.State := rsRecalibrating;
          SubsystemWorkW := RECAL_POWER_W;
          FActiveCmdElapsedSec := FActiveCmdElapsedSec + ADtSec;
          ProgPct := EnsureRange((FActiveCmdElapsedSec / Max(1.0, FSpecs.ActuatorRecalSec)) * 100.0, 0.0, 100.0);
          FCommandQueue.UpdateActiveProgress(ProgPct);

          if FActiveCmdElapsedSec >= FSpecs.ActuatorRecalSec then
          begin
            FAnomalies.NotifyActuatorRecalibrated(FRover);
            FKinematics.SetActuatorJam(False);
            FRover.State := rsIdle;
            EmitLog(lsInfo, 'Steering actuator recalibrated and restored to nominal control.');
            FCommandQueue.FinishActiveCommand(True);
            ResetActiveCommandTracking;
          end;
        end;
    end;
  end;

  // 5. Evaluate Orbital Comm Window, LOS Occlusion, Signal dBm & Active Uplink
  FComm.Step(FTerrain, FRover, FEnv, FCommState, FSites, FSiteCount, WantUpload, ADtSec, CommRes);

  if CommRes.WindowJustOpened then
    EmitLog(lsInfo, Format('Orbiter relay window OPEN (Rem %s).',
      [FormatDurationMMSS(FCommState.WindowTimeRemSec)]))
  else if CommRes.WindowJustClosed then
    EmitLog(lsInfo, Format('Orbiter relay window CLOSED (Next pass in %s).',
      [FormatDurationMMSS(FCommState.NextWindowInSec)]));

  if CommRes.SitesUploadedNow > 0 then
  begin
    EmitLog(lsSci, Format('Science telemetry confirmed at Earth (%d/%d primary sites uploaded).',
      [FRover.PrimaryUploadedCount, FRover.PrimaryTotalCount]));
    FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);
  end;

  if WantUpload then
  begin
    if CommRes.UploadCompleted then
    begin
      FRover.State := rsIdle;
      EmitLog(lsSci, 'All buffered science data uploaded successfully.');
      FCommandQueue.FinishActiveCommand(True);
      ResetActiveCommandTracking;
    end
    else if CommRes.UploadAbortedSignalLoss then
    begin
      FRover.State := rsIdle;
      EmitLog(lsWarn, 'Data uplink halted: Orbiter link lost or insufficient radio power.');
      FCommandQueue.FinishActiveCommand(False);
      ResetActiveCommandTracking;
    end
    else
    begin
      NeedMB := Max(0.1, FActiveCmdStartDataMB);
      ProgPct := EnsureRange((1.0 - (FRover.StoredDataMB / NeedMB)) * 100.0, 0.0, 99.0);
      FCommandQueue.UpdateActiveProgress(ProgPct);
    end;
  end;

  // 6. Step Power, Solar, Dust & Thermal Model
  FPowerThermal.Step(
    FTerrain, FRover, FEnv,
    MotorPowerW, MotorWasteHeatW, SubsystemWorkW, CommRes.RadioPowerW,
    ADtSec, PTRes
  );

  if PTRes.DeepDischargeEvent then
    EmitLog(lsWarn, Format('Battery dropped below 10%%! Permanent capacity reduced to %.0f Wh.',
      [FRover.BatteryMaxCapWh]));

  if PTRes.TempBreachIncident then
  begin
    FScorer.RecordTempBreachIncident;
    EmitLog(lsWarn, Format('Avionics thermal breach (%.1f C outside safe band).', [FRover.CoreTempC]));
  end;

  if PTRes.ThermalFailure then
  begin
    TriggerTerminalOutcome(moFailThermal,
      'CRITICAL THERMAL FAILURE: Avionics frozen below -55 C for over 2 hours.');
    Exit;
  end;

  // 7. Step Operational Anomalies, Weather Storms & LiDAR Micro-Hazards
  FAnomalies.Step(FRover, FEnv, ADtSec, AnomRes);

  if AnomRes.DustStormStarted then
    EmitLog(lsWarn, Format('REGIONAL DUST STORM ACTIVE (-75%% solar, est %s).',
      [FormatDurationMMSS(FEnv.DustStormRemSec)]));
  if AnomRes.DustStormEnded then
    EmitLog(lsInfo, 'Regional dust storm subsiding. Atmospheric clarity recovering.');

  if AnomRes.RadWarningStarted then
    EmitLog(lsWarn, 'SOLAR RADIATION WARNING: Blackout in 20 min! Switch to SAFE MODE.');
  if AnomRes.RadBlackoutStarted then
    EmitLog(lsCrit, Format('SOLAR RADIATION BLACKOUT: All RF links offline for %s.',
      [FormatDurationMMSS(FEnv.RadEventRemSec)]));
  if AnomRes.RadDataCorrupted then
  begin
    CorruptedCmds := FCommandQueue.CorruptRandomQueued(AnomRes.RadCommandDropChance);
    EmitLog(lsCrit, Format('RADIATION CORRUPTION (Not in Safe Mode): Lost %.1f MB & %d queued cmds.',
      [AnomRes.RadCorruptedMB, CorruptedCmds]));
  end;
  if AnomRes.RadBlackoutEnded then
    EmitLog(lsInfo, 'Solar radiation storm cleared. Communications restored.');

  if AnomRes.ActuatorJammedNow then
  begin
    FKinematics.SetActuatorJam(True, AnomRes.ActuatorJamDirSign);
    EmitLog(lsCrit, 'STEERING ACTUATOR JAMMED (Cold & Worn)! Execute Recalibration.');
  end;

  if AnomRes.HazardsDetectedNow > 0 then
  begin
    if AnomRes.LastDetectedKind = htHiddenRock then
      EmitLog(lsInfo, 'LiDAR detected hidden subsurface boulder ahead.')
    else
      EmitLog(lsInfo, 'LiDAR mapped soft aeolian sand pocket ahead.');
  end;

  if AnomRes.HitHiddenRock then
    EmitLog(lsCrit, Format('UNDETECTED ROCK IMPACT: Chassis integrity -%.0f%% (Now %.1f%%).',
      [AnomRes.RockDamagePct, FRover.ChassisIntegrityPct]));

  if AnomRes.HitSoftSand then
  begin
    FKinematics.InjectSlipSpike(AnomRes.SandSlipSpikePct);
    EmitLog(lsWarn, 'UNDETECTED SOFT SAND POCKET: Wheel slip spiked!');
  end;

  // 8. Check Structural Integrity Failure & Mission Victory
  if FRover.ChassisIntegrityPct <= 0.0 then
  begin
    TriggerTerminalOutcome(moFailStructural,
      'CRITICAL STRUCTURAL FAILURE: Chassis & suspension integrity reached 0%.');
    Exit;
  end;

  if (FRover.PrimaryTotalCount > 0) and (FRover.PrimaryUploadedCount >= FRover.PrimaryTotalCount) then
  begin
    TriggerTerminalOutcome(moVictory,
      Format('MISSION ACCOMPLISHED: All %d primary science targets uploaded to Earth!',
        [FRover.PrimaryTotalCount]));
    Exit;
  end;

  // 9. Update Score Tracking, Alerts, Particles & Telemetry Ring Buffer
  FScorer.StepTrack(FRover, ADtSec);
  FScoreEvalAccumSec := FScoreEvalAccumSec + ADtSec;
  if FScoreEvalAccumSec >= SCORE_EVAL_STEP_SEC then
  begin
    FScoreEvalAccumSec := FScoreEvalAccumSec - SCORE_EVAL_STEP_SEC;
    FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);
  end;

  EvaluateAlerts(CommRes.LinkAvailable);
  UpdateDustParticles(ADtSec);

  FTelemetrySampleAccumSec := FTelemetrySampleAccumSec + ADtSec;
  if FTelemetrySampleAccumSec >= TELEMETRY_SAMPLE_SEC then
  begin
    FTelemetrySampleAccumSec := FTelemetrySampleAccumSec - TELEMETRY_SAMPLE_SEC;
    RecordTelemetrySample;
  end;
end;

procedure TSimEngine.PublishSnapshot(AInterpAlpha: Single);
var
  Snap: PSimSnapshot;
begin
  Snap := FSnapshotBuf.BeginWrite;

  Snap^.InterpAlpha := EnsureRange(AInterpAlpha, 0.0, 1.0);
  Snap^.ScenarioId := FScenario.Id;
  Snap^.ScenarioTitle := FScenario.Title;
  Snap^.Outcome := FOutcome;
  Snap^.Alerts := FAlerts;

  Snap^.Rover := FRover;
  Snap^.Env := FEnv;
  Snap^.Comm := FCommState;
  Snap^.Score := FScore;

  Snap^.SiteCount := FSiteCount;
  if FSiteCount > 0 then
    Move(FSites[0], Snap^.Sites[0], FSiteCount * SizeOf(TScienceSite));

  FAnomalies.ExportToSnapshot(Snap^);
  FCommandQueue.ExportToSnapshot(Snap^);

  Snap^.ParticleCount := FParticleCount;
  if FParticleCount > 0 then
    Move(FParticles[0], Snap^.Particles[0], FParticleCount * SizeOf(TDustParticle));

  Snap^.TelemetryHistory := FTelemetryHistory;

  FSnapshotBuf.EndWrite;
end;

procedure TSimEngine.RunWorkerIteration(var ATimer: THighResTimer;
  var AIdleAccumSec: Double);
var
  RealDt, SimDt: Double;
  Steps: Integer;
  DidStep, NeedPublish: Boolean;
begin
  RealDt := ATimer.TickDeltaSecClamped(MAX_REAL_DT_SEC);
  DidStep := False;
  NeedPublish := False;

  FStateLock.Enter;
  try
    if FMissionLoaded then
    begin
      FEnv.IsPaused := FTargetPaused or (FOutcome <> moInProgress);
      FEnv.TimeWarp := FTargetTimeWarp;

      if (not FEnv.IsPaused) and (FEnv.TimeWarp > 0) and (FOutcome = moInProgress) then
      begin
        SimDt := RealDt * Double(FEnv.TimeWarp);
        FAccumulatorSec := FAccumulatorSec + SimDt;

        Steps := 0;
        while (FAccumulatorSec >= FFixedStepSec) and (Steps < FMaxSubsteps) do
        begin
          StepFixed(Single(FFixedStepSec));
          FAccumulatorSec := FAccumulatorSec - FFixedStepSec;
          Inc(Steps);
          DidStep := True;
          if FOutcome <> moInProgress then
          begin
            FAccumulatorSec := 0.0;
            Break;
          end;
        end;

        // Prevent spiral of death if CPU lagged behind high time-warp
        if FAccumulatorSec > (FFixedStepSec * 4.0) then
          FAccumulatorSec := FFixedStepSec;

        NeedPublish := DidStep or FDirtySnapshot;
      end
      else
      begin
        AIdleAccumSec := AIdleAccumSec + RealDt;
        if FDirtySnapshot or (AIdleAccumSec >= IDLE_PUBLISH_SEC) then
        begin
          AIdleAccumSec := 0.0;
          NeedPublish := True;
        end;
      end;

      if NeedPublish then
      begin
        FDirtySnapshot := False;
        if FEnv.IsPaused then
          PublishSnapshot(1.0)
        else
          PublishSnapshot(Single(FAccumulatorSec / FFixedStepSec));
      end;
    end;
  finally
    FStateLock.Leave;
  end;

  // Yield CPU slice cleanly: short 2ms cadence when active, 12ms when paused/idle
  if DidStep then
    Sleep(2)
  else
    Sleep(12);
end;

function TSimEngine.SerializeStateToJson: string;
var
  Root, RoverObj, EnvObj, ScoreObj, SiteObj: TJSONObject;
  SitesArr: TJSONArray;
  I: Integer;
begin
  Result := '{}';
  FStateLock.Enter;
  try
    Root := TJSONObject.Create;
    try
      Root.Add('schema_version', '1.0');
      Root.Add('scenario_id', string(FScenario.Id));
      Root.Add('outcome', Ord(FOutcome));

      RoverObj := TJSONObject.Create;
      RoverObj.Add('x', FRover.Pos.X);
      RoverObj.Add('y', FRover.Pos.Y);
      RoverObj.Add('heading_deg', FRover.HeadingDeg);
      RoverObj.Add('antenna_deg', FRover.AntennaAngleDeg);
      RoverObj.Add('state', Ord(FRover.State));
      RoverObj.Add('power_mode', Ord(FRover.PowerMode));
      RoverObj.Add('heater_level', Ord(FRover.HeaterLevel));
      RoverObj.Add('lidar_enabled', FRover.LidarEnabled);
      RoverObj.Add('actuator_jammed', FRover.ActuatorJammed);
      RoverObj.Add('target_speed_mps', FRover.TargetSpeedMps);
      RoverObj.Add('battery_wh', FRover.BatteryWh);
      RoverObj.Add('battery_max_wh', FRover.BatteryMaxCapWh);
      RoverObj.Add('dust_pct', FRover.DustPct);
      RoverObj.Add('chassis_integrity_pct', FRover.ChassisIntegrityPct);
      RoverObj.Add('core_temp_c', FRover.CoreTempC);
      RoverObj.Add('fatal_cold_timer_sec', FRover.FatalColdTimerSec);
      RoverObj.Add('stored_data_mb', FRover.StoredDataMB);
      Root.Add('rover', RoverObj);

      EnvObj := TJSONObject.Create;
      EnvObj.Add('current_sol', FEnv.CurrentSol);
      EnvObj.Add('sol_hour', FEnv.SolHour);
      EnvObj.Add('total_sim_sec', FEnv.TotalSimSec);
      EnvObj.Add('weather', Ord(FEnv.Weather));
      EnvObj.Add('dust_storm_rem_sec', FEnv.DustStormRemSec);
      EnvObj.Add('rad_warning', FEnv.RadWarningActive);
      EnvObj.Add('rad_blackout', FEnv.RadBlackoutActive);
      EnvObj.Add('rad_event_rem_sec', FEnv.RadEventRemSec);
      Root.Add('env', EnvObj);

      ScoreObj := TJSONObject.Create;
      ScoreObj.Add('tracked_time_sec', FScorer.TrackedTimeSec);
      ScoreObj.Add('bat_above20_sec', FScorer.BatAbove20Sec);
      ScoreObj.Add('high_slip_incidents', FScorer.HighSlipIncidents);
      ScoreObj.Add('temp_breach_incidents', FScorer.TempBreachIncidents);
      ScoreObj.Add('emergency_halt_count', FScorer.EmergencyHaltCount);
      Root.Add('scorer', ScoreObj);

      SitesArr := TJSONArray.Create;
      for I := 0 to FSiteCount - 1 do
      begin
        SiteObj := TJSONObject.Create;
        SiteObj.Add('id', string(FSites[I].Id));
        SiteObj.Add('is_collected', FSites[I].IsCollected);
        SiteObj.Add('is_uploaded', FSites[I].IsUploaded);
        SiteObj.Add('progress_pct', FSites[I].CollectProgressPct);
        SitesArr.Add(SiteObj);
      end;
      Root.Add('sites', SitesArr);

      Result := Root.AsJSON;
    finally
      Root.Free;
    end;
  finally
    FStateLock.Leave;
  end;
end;

function TSimEngine.DeserializeStateFromJson(const AJson: string): Boolean;
var
  Data: TJSONData;
  Root, RoverObj, EnvObj, ScoreObj, SiteObj: TJSONObject;
  SitesArr: TJSONArray;
  I, J: Integer;
  SiteId: string;
  CommRes: TCommStepResult;

  function GetFloatDef(AObj: TJSONObject; const AKey: string; ADef: Double): Double;
  var
    N: TJSONData;
  begin
    Result := ADef;
    if AObj = nil then
      Exit;
    N := AObj.Find(AKey);
    if (N <> nil) and (N.JSONType = jtNumber) then
      Result := N.AsFloat;
  end;

  function GetIntDef(AObj: TJSONObject; const AKey: string; ADef: Integer): Integer;
  var
    N: TJSONData;
  begin
    Result := ADef;
    if AObj = nil then
      Exit;
    N := AObj.Find(AKey);
    if (N <> nil) and (N.JSONType = jtNumber) then
      Result := Round(N.AsFloat);
  end;

  function GetBoolDef(AObj: TJSONObject; const AKey: string; ADef: Boolean): Boolean;
  var
    N: TJSONData;
  begin
    Result := ADef;
    if AObj = nil then
      Exit;
    N := AObj.Find(AKey);
    if (N <> nil) and (N.JSONType = jtBoolean) then
      Result := N.AsBoolean;
  end;

begin
  Result := False;
  if (not FMissionLoaded) or (Trim(AJson) = '') then
    Exit;

  try
    Data := GetJSON(AJson);
  except
    Exit;
  end;

  if (Data = nil) or (Data.JSONType <> jtObject) then
  begin
    Data.Free;
    Exit;
  end;

  FStateLock.Enter;
  try
    try
      Root := TJSONObject(Data);
      FOutcome := TMissionOutcome(EnsureRange(GetIntDef(Root, 'outcome', 0),
        Ord(Low(TMissionOutcome)), Ord(High(TMissionOutcome))));

      if Root.Find('rover') is TJSONObject then
      begin
        RoverObj := TJSONObject(Root.Find('rover'));
        FRover.Pos.X := Single(EnsureRange(GetFloatDef(RoverObj, 'x', FRover.Pos.X), 4.0, MAP_MAX_COORD - 4.0));
        FRover.Pos.Y := Single(EnsureRange(GetFloatDef(RoverObj, 'y', FRover.Pos.Y), 4.0, MAP_MAX_COORD - 4.0));
        FRover.PrevPos := FRover.Pos;
        FRover.HeadingDeg := Single(GetFloatDef(RoverObj, 'heading_deg', FRover.HeadingDeg));
        FRover.PrevHeadingDeg := FRover.HeadingDeg;
        FRover.AntennaAngleDeg := Single(GetFloatDef(RoverObj, 'antenna_deg', FRover.HeadingDeg));
        FRover.State := rsIdle;
        FRover.PowerMode := TPowerMode(EnsureRange(GetIntDef(RoverObj, 'power_mode', 0),
          Ord(Low(TPowerMode)), Ord(High(TPowerMode))));
        FRover.HeaterLevel := THeaterLevel(EnsureRange(GetIntDef(RoverObj, 'heater_level', 0),
          Ord(Low(THeaterLevel)), Ord(High(THeaterLevel))));
        FRover.LidarEnabled := GetBoolDef(RoverObj, 'lidar_enabled', False);
        FRover.ActuatorJammed := GetBoolDef(RoverObj, 'actuator_jammed', False);
        FRover.TargetSpeedMps := Single(EnsureRange(GetFloatDef(RoverObj, 'target_speed_mps', 0.15),
          FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps));
        FRover.BatteryMaxCapWh := EnsureRange(GetFloatDef(RoverObj, 'battery_max_wh', FSpecs.BatteryCapacityWh),
          100.0, 5000.0);
        FRover.BatteryWh := EnsureRange(GetFloatDef(RoverObj, 'battery_wh', FRover.BatteryMaxCapWh),
          0.0, FRover.BatteryMaxCapWh);
        FRover.DustPct := Single(EnsureRange(GetFloatDef(RoverObj, 'dust_pct', 0.0), 0.0, 100.0));
        FRover.ChassisIntegrityPct := Single(EnsureRange(GetFloatDef(RoverObj, 'chassis_integrity_pct', 100.0), 0.0, 100.0));
        FRover.CoreTempC := Single(EnsureRange(GetFloatDef(RoverObj, 'core_temp_c', 15.0), FSpecs.MinTempC, FSpecs.MaxTempC));
        FRover.FatalColdTimerSec := Single(Max(0.0, GetFloatDef(RoverObj, 'fatal_cold_timer_sec', 0.0)));
        FRover.StoredDataMB := Single(EnsureRange(GetFloatDef(RoverObj, 'stored_data_mb', 0.0), 0.0, FRover.MaxDataMB));
        FKinematics.SetActuatorJam(FRover.ActuatorJammed, 1.0);
      end;

      if Root.Find('env') is TJSONObject then
      begin
        EnvObj := TJSONObject(Root.Find('env'));
        FEnv.CurrentSol := Max(1, GetIntDef(EnvObj, 'current_sol', FEnv.CurrentSol));
        FEnv.SolHour := EnsureRange(GetFloatDef(EnvObj, 'sol_hour', FEnv.SolHour), 0.0, SOL_DURATION_HOURS - 0.01);
        FEnv.TotalSimSec := Max(0.0, GetFloatDef(EnvObj, 'total_sim_sec', 0.0));
        FEnv.Weather := TWeatherState(EnsureRange(GetIntDef(EnvObj, 'weather', 0),
          Ord(Low(TWeatherState)), Ord(High(TWeatherState))));
        FEnv.DustStormRemSec := Single(Max(0.0, GetFloatDef(EnvObj, 'dust_storm_rem_sec', 0.0)));
        FEnv.RadWarningActive := GetBoolDef(EnvObj, 'rad_warning', False);
        FEnv.RadBlackoutActive := GetBoolDef(EnvObj, 'rad_blackout', False);
        FEnv.RadEventRemSec := Single(Max(0.0, GetFloatDef(EnvObj, 'rad_event_rem_sec', 0.0)));

        case FEnv.Weather of
          wsDustStorm: FEnv.AtmosphericClarity := DUST_STORM_SOLAR_MULT;
          wsDusty:     FEnv.AtmosphericClarity := 0.72;
        else
          FEnv.AtmosphericClarity := 1.0;
        end;
      end;

      if Root.Find('scorer') is TJSONObject then
      begin
        ScoreObj := TJSONObject(Root.Find('scorer'));
        FScorer.RestoreMetrics(
          GetFloatDef(ScoreObj, 'tracked_time_sec', 0.0),
          GetFloatDef(ScoreObj, 'bat_above20_sec', 0.0),
          GetIntDef(ScoreObj, 'high_slip_incidents', 0),
          GetIntDef(ScoreObj, 'temp_breach_incidents', 0),
          GetIntDef(ScoreObj, 'emergency_halt_count', 0)
        );
      end;

      if Root.Find('sites') is TJSONArray then
      begin
        SitesArr := TJSONArray(Root.Find('sites'));
        for I := 0 to SitesArr.Count - 1 do
        begin
          if not (SitesArr.Items[I] is TJSONObject) then
            Continue;
          SiteObj := TJSONObject(SitesArr.Items[I]);
          SiteId := SiteObj.Get('id', '');
          for J := 0 to FSiteCount - 1 do
          begin
            if SameText(FSites[J].Id, SiteId) then
            begin
              FSites[J].IsCollected := GetBoolDef(SiteObj, 'is_collected', False);
              FSites[J].IsUploaded := GetBoolDef(SiteObj, 'is_uploaded', False);
              FSites[J].CollectProgressPct := Single(EnsureRange(GetFloatDef(SiteObj, 'progress_pct', 0.0), 0.0, 100.0));
              Break;
            end;
          end;
        end;
      end;

      // Re-sync derived state cleanly
      FCommandQueue.ClearAll;
      ResetActiveCommandTracking;
      RecomputeSiteCounters;
      FPowerThermal.UpdateEnvironment(FEnv);
      FKinematics.SampleStaticFootprint(FTerrain, FRover);
      FRover.InShadow := FTerrain.IsPointInShadow(
        FRover.Pos.X, FRover.Pos.Y, FEnv.SunAzimuthDeg, FEnv.SunElevationDeg
      );
      FComm.Step(FTerrain, FRover, FEnv, FCommState, FSites, FSiteCount, False, 0.0, CommRes);
      EvaluateAlerts(CommRes.LinkAvailable);
      FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);

      FTelemetryHistory.Clear;
      RecordTelemetrySample;

      FAccumulatorSec := 0.0;
      FTargetPaused := True;
      FEnv.IsPaused := True;
      FDirtySnapshot := True;

      EmitLog(lsInfo, Format('Mission checkpoint restored (Sol %d, %s).',
        [FEnv.CurrentSol, FormatSolTime(FEnv.SolHour)]));
      PublishSnapshot(1.0);
      Result := True;
    finally
      Data.Free;
    end;
  finally
    FStateLock.Leave;
  end;
end;

function TSimEngine.ComputeEarnedResearchPoints: Integer;
begin
  FStateLock.Enter;
  try
    FScorer.Evaluate(FRover, FEnv, FSites, FSiteCount, FOutcome, FScore);
    Result := FScorer.ComputeResearchPoints(FScore, FSites, FSiteCount, FOutcome);
  finally
    FStateLock.Leave;
  end;
end;

end.
