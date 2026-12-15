unit uSimThread;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Math,
  SyncObjs,
  uAppConsts,
  uAppTypes,
  uHighResTimer,
  uSimEngine;

type
  TSimThreadState = (
    stsIdle,
    stsLoadingMission,
    stsRunning,
    stsPaused,
    stsError
  );

  TSimStepCallback    = procedure(ADtSec: Single) of object;
  TSimPublishCallback = procedure(AInterpAlpha: Single) of object;

  { Zero-allocation POD runtime metrics exported to HUD/diagnostics. }
  TSimLoopStats = record
    State: TSimThreadState;
    TicksPerSec: Single;
    AvgStepMs: Single;
    LastLoadMs: Double;
    MissionGeneration: Cardinal; // Increments after each completed async LoadMission
    TotalSteps: Int64;
    HasError: Boolean;
    LastError: string[127];
  end;

  { Dedicated Win32 simulation lifecycle & fixed-timestep coordinator thread.
    Supports two zero-allocation operating modes:
      1. Engine Mode (Create(AEngine)): Offloads heavy 2048x2048 terrain generation
         and mission resets off the Main UI Thread using an event-driven wake loop
         (0% idle CPU) while coordinating TSimEngine's 20 Hz simulation worker.
      2. Custom Callback Mode (CreateCustom): Runs a standalone QPC fixed-timestep
         accumulator loop with 1ms Win32 timer pacing. }
  TSimThread = class(TThread)
  private
    FLock: TCriticalSection;
    FWakeEvent: TEvent;

    FEngine: TSimEngine;
    FOnStep: TSimStepCallback;
    FOnPublish: TSimPublishCallback;

    FThreadStarted: Boolean;
    FAutoRunEngine: Boolean;
    FFixedStepSec: Double;
    FMaxSubsteps: Integer;
    FPaused: Boolean;
    FTimeWarp: Integer;
    FDirtyPublish: Boolean;

    // Pending asynchronous mission/spec jobs for non-blocking Win32 UI transitions
    FHasPendingLoad: Boolean;
    FPendingScenario: TScenarioConfig;
    FPendingSpecs: TRoverSpecs;
    FPendingStartPaused: Boolean;

    FHasPendingSpecs: Boolean;
    FPendingHotSpecs: TRoverSpecs;

    // Thread-safe runtime telemetry
    FStats: TSimLoopStats;

    procedure ExecuteEngineCoordinator;
    procedure ExecuteCustomLoop;
    procedure RecordError(const AMsg: string);
    function GetState: TSimThreadState;
  protected
    procedure Execute; override;
  public
    { Binds coordinator to a TSimEngine instance (thread starts suspended until StartLoop). }
    constructor Create(AEngine: TSimEngine);
    { Creates a standalone fixed-timestep simulation thread driven by callbacks. }
    constructor CreateCustom(AOnStep: TSimStepCallback; AOnPublish: TSimPublishCallback;
      AFixedStepSec: Double = FIXED_TIMESTEP_SEC;
      AMaxSubsteps: Integer = MAX_SUBSTEPS_PER_TICK);
    destructor Destroy; override;

    { Starts the thread and enables simulation execution. }
    procedure StartLoop;
    { Cleanly stops simulation execution, wakes and joins the thread without deadlock. }
    procedure StopLoop;

    { Queues asynchronous terrain generation & mission initialization so the UI
      remains responsive during 2048x2048 map builds. Poll GetStats.MissionGeneration
      from the Main Thread to detect completion and rebuild Layer 1 map cache. }
    procedure RequestLoadMission(const AScenario: TScenarioConfig;
      const ASpecs: TRoverSpecs; AStartPaused: Boolean = False);

    { Queues a thread-safe hot-update of rover hardware specifications. }
    procedure RequestApplySpecs(const ASpecs: TRoverSpecs);

    { Thread-safe playback controls. }
    procedure SetPaused(APaused: Boolean);
    procedure SetTimeWarp(AWarp: Integer);
    procedure RequestRefresh;

    { Copies current thread state, load duration, and tick metrics into AStats. }
    procedure GetStats(out AStats: TSimLoopStats);
    { Returns True while an asynchronous LoadMission terrain build is active. }
    function IsLoadingMission: Boolean;

    property Engine: TSimEngine read FEngine;
    property State: TSimThreadState read GetState;
  end;

implementation

const
  ENGINE_WAIT_MS = 100;  // Wake timeout in Engine Coordinator mode (near-zero CPU)
  PAUSED_WAIT_MS = 30;   // Wake timeout when custom loop is paused

{ TSimThread }

constructor TSimThread.Create(AEngine: TSimEngine);
begin
  inherited Create(True);
  FreeOnTerminate := False;

  FLock := TCriticalSection.Create;
  FWakeEvent := TEvent.Create(nil, False, False, '');

  FEngine := AEngine;
  FOnStep := nil;
  FOnPublish := nil;

  FThreadStarted := False;
  FAutoRunEngine := False;
  FFixedStepSec := FIXED_TIMESTEP_SEC;
  FMaxSubsteps := MAX_SUBSTEPS_PER_TICK;
  FPaused := True;
  FTimeWarp := 1;
  FDirtyPublish := False;

  FHasPendingLoad := False;
  FHasPendingSpecs := False;
  FillChar(FStats, SizeOf(TSimLoopStats), 0);
  FStats.State := stsIdle;
end;

constructor TSimThread.CreateCustom(AOnStep: TSimStepCallback;
  AOnPublish: TSimPublishCallback; AFixedStepSec: Double; AMaxSubsteps: Integer);
begin
  Create(nil);
  FOnStep := AOnStep;
  FOnPublish := AOnPublish;
  FFixedStepSec := EnsureRange(AFixedStepSec, 0.01, 0.25);
  FMaxSubsteps := EnsureRange(AMaxSubsteps, 1, 120);
end;

destructor TSimThread.Destroy;
begin
  StopLoop;
  FWakeEvent.Free;
  FLock.Free;
  inherited Destroy;
end;

procedure TSimThread.RecordError(const AMsg: string);
begin
  FLock.Enter;
  try
    FStats.State := stsError;
    FStats.HasError := True;
    FStats.LastError := Copy(AMsg, 1, 127);
  finally
    FLock.Leave;
  end;
end;

function TSimThread.GetState: TSimThreadState;
begin
  FLock.Enter;
  try
    Result := FStats.State;
  finally
    FLock.Leave;
  end;
end;

procedure TSimThread.StartLoop;
begin
  FLock.Enter;
  try
    FAutoRunEngine := True;
    if (FEngine <> nil) and FEngine.MissionLoaded and (not FHasPendingLoad) then
    begin
      if not FEngine.IsRunning then
        FEngine.StartSimulation;
      if FPaused then
        FStats.State := stsPaused
      else
        FStats.State := stsRunning;
    end;
  finally
    FLock.Leave;
  end;

  if not FThreadStarted then
  begin
    FThreadStarted := True;
    Start;
  end;

  FWakeEvent.SetEvent;
end;

procedure TSimThread.StopLoop;
begin
  FLock.Enter;
  try
    FAutoRunEngine := False;
    FHasPendingLoad := False;
    FHasPendingSpecs := False;
  finally
    FLock.Leave;
  end;

  if FThreadStarted then
  begin
    Terminate;
    FWakeEvent.SetEvent;
    WaitFor;
    FThreadStarted := False;
  end;

  if (FEngine <> nil) and FEngine.IsRunning then
    FEngine.StopSimulation;

  FLock.Enter;
  try
    if FStats.State <> stsError then
      FStats.State := stsIdle;
  finally
    FLock.Leave;
  end;
end;

procedure TSimThread.RequestLoadMission(const AScenario: TScenarioConfig;
  const ASpecs: TRoverSpecs; AStartPaused: Boolean);
begin
  FLock.Enter;
  try
    FPendingScenario := AScenario;
    FPendingSpecs := ASpecs;
    FPendingStartPaused := AStartPaused;
    FPaused := AStartPaused;
    FHasPendingLoad := True;
    FStats.State := stsLoadingMission;
    FStats.HasError := False;
    FStats.LastError := '';
  finally
    FLock.Leave;
  end;

  if not FThreadStarted then
  begin
    FThreadStarted := True;
    Start;
  end;

  FWakeEvent.SetEvent;
end;

procedure TSimThread.RequestApplySpecs(const ASpecs: TRoverSpecs);
begin
  FLock.Enter;
  try
    FPendingHotSpecs := ASpecs;
    FHasPendingSpecs := True;
  finally
    FLock.Leave;
  end;

  FWakeEvent.SetEvent;
end;

procedure TSimThread.SetPaused(APaused: Boolean);
begin
  FLock.Enter;
  try
    FPaused := APaused;
    FDirtyPublish := True;
    if FStats.State in [stsRunning, stsPaused] then
    begin
      if APaused then
        FStats.State := stsPaused
      else
        FStats.State := stsRunning;
    end;
  finally
    FLock.Leave;
  end;

  if FEngine <> nil then
    FEngine.SetPaused(APaused);

  FWakeEvent.SetEvent;
end;

procedure TSimThread.SetTimeWarp(AWarp: Integer);
var
  ClampedWarp: Integer;
begin
  if AWarp <= 0 then
    ClampedWarp := 0
  else
    ClampedWarp := EnsureRange(AWarp, 1, 60);

  FLock.Enter;
  try
    FTimeWarp := ClampedWarp;
    FPaused := (ClampedWarp = 0);
    FDirtyPublish := True;
    if FStats.State in [stsRunning, stsPaused] then
    begin
      if FPaused then
        FStats.State := stsPaused
      else
        FStats.State := stsRunning;
    end;
  finally
    FLock.Leave;
  end;

  if FEngine <> nil then
    FEngine.SetTimeWarp(ClampedWarp);

  FWakeEvent.SetEvent;
end;

procedure TSimThread.RequestRefresh;
begin
  FLock.Enter;
  try
    FDirtyPublish := True;
  finally
    FLock.Leave;
  end;

  if FEngine <> nil then
    FEngine.RequestSnapshotRefresh;

  FWakeEvent.SetEvent;
end;

procedure TSimThread.GetStats(out AStats: TSimLoopStats);
begin
  FLock.Enter;
  try
    AStats := FStats;
  finally
    FLock.Leave;
  end;
end;

function TSimThread.IsLoadingMission: Boolean;
begin
  FLock.Enter;
  try
    Result := FHasPendingLoad or (FStats.State = stsLoadingMission);
  finally
    FLock.Leave;
  end;
end;

procedure TSimThread.ExecuteEngineCoordinator;
var
  DoLoad, DoSpecs, StartPaused, WantRun, CurPaused: Boolean;
  LocalScen: TScenarioConfig;
  LocalSpecs, HotSpecs: TRoverSpecs;
  CurWarp: Integer;
  LoadTimer: THighResTimer;
  LoadElapsedMs: Double;
begin
  while not Terminated do
  begin
    DoLoad := False;
    DoSpecs := False;
    StartPaused := False;
    WantRun := False;
    CurPaused := True;
    CurWarp := 1;

    FLock.Enter;
    try
      if FHasPendingLoad then
      begin
        LocalScen := FPendingScenario;
        LocalSpecs := FPendingSpecs;
        StartPaused := FPendingStartPaused;
        FHasPendingLoad := False;
        FStats.State := stsLoadingMission;
        DoLoad := True;
      end;

      if FHasPendingSpecs then
      begin
        HotSpecs := FPendingHotSpecs;
        FHasPendingSpecs := False;
        DoSpecs := True;
      end;

      WantRun := FAutoRunEngine;
      CurPaused := FPaused;
      CurWarp := FTimeWarp;
    finally
      FLock.Leave;
    end;

    if DoLoad then
    begin
      try
        LoadTimer.Start;
        FEngine.LoadMission(LocalScen, LocalSpecs);
        if StartPaused then
          FEngine.SetPaused(True)
        else
          FEngine.SetTimeWarp(Max(1, CurWarp));

        if WantRun and (not FEngine.IsRunning) and (not Terminated) then
          FEngine.StartSimulation;

        LoadElapsedMs := LoadTimer.ElapsedMs;

        FLock.Enter;
        try
          FStats.LastLoadMs := LoadElapsedMs;
          Inc(FStats.MissionGeneration);
          FStats.HasError := False;
          FStats.LastError := '';
          if StartPaused then
            FStats.State := stsPaused
          else
            FStats.State := stsRunning;
        finally
          FLock.Leave;
        end;
      except
        on E: Exception do
          RecordError('Async LoadMission failed: ' + E.Message);
      end;
      Continue;
    end;

    if DoSpecs then
    begin
      try
        FEngine.ApplySpecs(HotSpecs);
      except
        on E: Exception do
          RecordError('ApplySpecs failed: ' + E.Message);
      end;
      Continue;
    end;

    if WantRun and FEngine.MissionLoaded and (not FEngine.IsRunning) and (not Terminated) then
    begin
      FEngine.StartSimulation;
      FLock.Enter;
      try
        if CurPaused then
          FStats.State := stsPaused
        else
          FStats.State := stsRunning;
      finally
        FLock.Leave;
      end;
    end;

    // Sleep cleanly on OS event handle until new job/control signal arrives
    FWakeEvent.WaitFor(ENGINE_WAIT_MS);
  end;
end;

procedure TSimThread.ExecuteCustomLoop;
var
  FrameTimer, StepTimer: THighResTimer;
  RealDt, AccumSec, MetricWindowSec, StepMsAccum: Double;
  Steps, StepsInWindow, CurWarp: Integer;
  CurPaused, NeedPublish, DidStep: Boolean;
begin
  SetWinTimerResolution1ms(True);
  try
    FrameTimer.Start;
    AccumSec := 0.0;
    MetricWindowSec := 0.0;
    StepMsAccum := 0.0;
    StepsInWindow := 0;

    while not Terminated do
    begin
      FLock.Enter;
      try
        CurPaused := FPaused;
        CurWarp := FTimeWarp;
        NeedPublish := FDirtyPublish;
        FDirtyPublish := False;
        if CurPaused then
          FStats.State := stsPaused
        else
          FStats.State := stsRunning;
      finally
        FLock.Leave;
      end;

      RealDt := FrameTimer.TickDeltaSecClamped(MAX_REAL_DT_SEC);
      DidStep := False;

      if (not CurPaused) and (CurWarp > 0) and Assigned(FOnStep) then
      begin
        AccumSec := AccumSec + RealDt * Double(CurWarp);
        Steps := 0;

        StepTimer.Start;
        while (AccumSec >= FFixedStepSec) and (Steps < FMaxSubsteps) and (not Terminated) do
        begin
          FOnStep(Single(FFixedStepSec));
          AccumSec := AccumSec - FFixedStepSec;
          Inc(Steps);
          Inc(StepsInWindow);
          DidStep := True;
        end;

        if DidStep then
          StepMsAccum := StepMsAccum + StepTimer.ElapsedMs;

        if AccumSec > (FFixedStepSec * 4.0) then
          AccumSec := FFixedStepSec;

        NeedPublish := NeedPublish or DidStep;
      end;

      if NeedPublish and Assigned(FOnPublish) then
      begin
        if CurPaused then
          FOnPublish(1.0)
        else
          FOnPublish(Single(EnsureRange(AccumSec / FFixedStepSec, 0.0, 1.0)));
      end;

      // Update rolling performance metrics once per 0.5 real seconds
      MetricWindowSec := MetricWindowSec + RealDt;
      if MetricWindowSec >= 0.5 then
      begin
        FLock.Enter;
        try
          FStats.TicksPerSec := Single(Double(StepsInWindow) / MetricWindowSec);
          if StepsInWindow > 0 then
            FStats.AvgStepMs := Single(StepMsAccum / Double(StepsInWindow))
          else
            FStats.AvgStepMs := 0.0;
          Inc(FStats.TotalSteps, StepsInWindow);
        finally
          FLock.Leave;
        end;
        MetricWindowSec := 0.0;
        StepMsAccum := 0.0;
        StepsInWindow := 0;
      end;

      if DidStep then
        Sleep(2)
      else
        FWakeEvent.WaitFor(PAUSED_WAIT_MS);
    end;
  finally
    SetWinTimerResolution1ms(False);
  end;
end;

procedure TSimThread.Execute;
begin
  try
    if FEngine <> nil then
      ExecuteEngineCoordinator
    else
      ExecuteCustomLoop;
  except
    on E: Exception do
      RecordError('Unhandled simulation thread exception: ' + E.Message);
  end;
end;

end.

