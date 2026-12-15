unit uSimSnapshot;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  SyncObjs,
  uAppConsts,
  uAppTypes,
  uRingBuffer;

const
  // Fixed capacities for transient delta queues drained by the Main Thread
  MAX_PENDING_LOGS   = 64;
  MAX_PENDING_TRACKS = 256;

type
  { Compact wheel-track stamp emitted by the simulation thread and permanently
    baked onto Layer 2 (Persistent Tracks) by the render thread. }
  PWheelTrackStamp = ^TWheelTrackStamp;
  TWheelTrackStamp = record
    PrevPos: TVec2f;
    Pos: TVec2f;
    HeadingDeg: Single;
    SlipPct: Single;
    Surface: TTerrainSurface;
  end;

  { Plain-Old-Data (POD) simulation state snapshot.
    Contains zero managed types (no AnsiString / dynamic arrays) to eliminate
    reference-count contention and allow zero-allocation triple-buffering on Win32. }
  PSimSnapshot = ^TSimSnapshot;
  TSimSnapshot = record
    Sequence: Cardinal;          // Increments on every published simulation tick
    InterpAlpha: Single;         // [0..1] fraction between PrevPos and Pos for smooth rendering

    ScenarioId: string[31];
    ScenarioTitle: string[63];

    Outcome: TMissionOutcome;
    Alerts: TAlertFlags;

    Rover: TRoverTelemetry;
    Env: TEnvTelemetry;
    Comm: TCommTelemetry;
    Score: TMissionScoreBreakdown;

    SiteCount: Integer;
    Sites: array[0..MAX_SCIENCE_SITES - 1] of TScienceSite;

    HazardCount: Integer;
    Hazards: array[0..MAX_HIDDEN_HAZARDS - 1] of THiddenHazard;

    CommandCount: Integer;
    Commands: array[0..MAX_COMMAND_QUEUE - 1] of TRoverCommand;

    ParticleCount: Integer;
    Particles: array[0..MAX_DUST_PARTICLES - 1] of TDustParticle;

    TelemetryHistory: TTelemetryRingBuffer;
  end;

  { Thread-safe triple-buffered snapshot exchanger (Single-Producer / Single-Consumer).
    - Worker Thread writes lock-free to FBack, then swaps FBack <-> FMiddle under lock.
    - Main Thread swaps FFront <-> FMiddle under lock when new data is available,
      then reads FFront completely lock-free throughout the 30-60 FPS render pass. }
  TSimSnapshotBuffer = class
  private
    FLock: TCriticalSection;
    FBack: PSimSnapshot;         // Owned exclusively by worker thread during BeginWrite..EndWrite
    FMiddle: PSimSnapshot;       // Shared exchange slot protected by FLock
    FFront: PSimSnapshot;        // Owned exclusively by main thread after AcquireFront
    FHasNewSnapshot: Boolean;
    FNextSequence: Cardinal;

    // Thread-safe transient queues so no logs or wheel tracks are lost between frames
    FPendingLogs: array[0..MAX_PENDING_LOGS - 1] of TLogEntry;
    FPendingLogCount: Integer;

    FPendingTracks: array[0..MAX_PENDING_TRACKS - 1] of TWheelTrackStamp;
    FPendingTrackCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;

    { Resets all snapshot buffers and drains pending delta queues. Call when loading/restarting a mission. }
    procedure Reset;

    // --- Producer API (Called exclusively by Simulation Worker Thread) ---

    { Returns writable pointer to the private back buffer (lock-free). }
    function BeginWrite: PSimSnapshot; inline;
    { Publishes the completed back buffer to the exchange slot (O(1) pointer swap). }
    procedure EndWrite;
    { Enqueues a chronological event log entry for the Main Thread UI console. }
    procedure PushLog(const AEntry: TLogEntry);
    { Enqueues a rover movement segment for persistent Layer 2 track rendering. }
    procedure PushWheelTrack(const AStamp: TWheelTrackStamp);

    // --- Consumer API (Called exclusively by Main / Render Thread) ---

    { Swaps in the newest published snapshot if available and returns the stable front pointer.
      Sets AUpdated to True if a newer simulation tick was acquired. }
    function AcquireFront(out AUpdated: Boolean): PSimSnapshot;
    { Returns the currently acquired front snapshot pointer without swapping. }
    function GetCurrentFront: PSimSnapshot; inline;
    { Drains all accumulated event logs into ADest and returns the number copied. }
    function DrainLogs(var ADest: array of TLogEntry): Integer;
    { Drains all accumulated wheel track stamps into ADest and returns the number copied. }
    function DrainWheelTracks(var ADest: array of TWheelTrackStamp): Integer;
  end;

{ Computes smoothly interpolated world position between PrevPos and Pos using InterpAlpha. }
function GetInterpolatedRoverPos(const ASnap: TSimSnapshot): TVec2f; inline;
{ Computes shortest-arc interpolated heading angle [0..360) using InterpAlpha. }
function GetInterpolatedRoverHeading(const ASnap: TSimSnapshot): Single; inline;

implementation

function GetInterpolatedRoverPos(const ASnap: TSimSnapshot): TVec2f; inline;
var
  Alpha: Single;
begin
  Alpha := ASnap.InterpAlpha;
  if Alpha <= 0.0 then
    Result := ASnap.Rover.PrevPos
  else if Alpha >= 1.0 then
    Result := ASnap.Rover.Pos
  else
  begin
    Result.X := ASnap.Rover.PrevPos.X + (ASnap.Rover.Pos.X - ASnap.Rover.PrevPos.X) * Alpha;
    Result.Y := ASnap.Rover.PrevPos.Y + (ASnap.Rover.Pos.Y - ASnap.Rover.PrevPos.Y) * Alpha;
  end;
end;

function GetInterpolatedRoverHeading(const ASnap: TSimSnapshot): Single; inline;
var
  Alpha, Delta: Single;
begin
  Alpha := ASnap.InterpAlpha;
  if Alpha <= 0.0 then
  begin
    Result := ASnap.Rover.PrevHeadingDeg;
    Exit;
  end;
  if Alpha >= 1.0 then
  begin
    Result := ASnap.Rover.HeadingDeg;
    Exit;
  end;

  Delta := ASnap.Rover.HeadingDeg - ASnap.Rover.PrevHeadingDeg;
  if Delta > 180.0 then
    Delta := Delta - 360.0
  else if Delta < -180.0 then
    Delta := Delta + 360.0;

  Result := ASnap.Rover.PrevHeadingDeg + Delta * Alpha;
  if Result < 0.0 then
    Result := Result + 360.0
  else if Result >= 360.0 then
    Result := Result - 360.0;
end;

{ TSimSnapshotBuffer }

constructor TSimSnapshotBuffer.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  New(FBack);
  New(FMiddle);
  New(FFront);
  Reset;
end;

destructor TSimSnapshotBuffer.Destroy;
begin
  Dispose(FBack);
  Dispose(FMiddle);
  Dispose(FFront);
  FLock.Free;
  inherited Destroy;
end;

procedure TSimSnapshotBuffer.Reset;
begin
  FLock.Enter;
  try
    FillChar(FBack^, SizeOf(TSimSnapshot), 0);
    FillChar(FMiddle^, SizeOf(TSimSnapshot), 0);
    FillChar(FFront^, SizeOf(TSimSnapshot), 0);
    FHasNewSnapshot := False;
    FNextSequence := 1;
    FPendingLogCount := 0;
    FPendingTrackCount := 0;
  finally
    FLock.Leave;
  end;
end;

function TSimSnapshotBuffer.BeginWrite: PSimSnapshot; inline;
begin
  Result := FBack;
end;

procedure TSimSnapshotBuffer.EndWrite;
var
  Temp: PSimSnapshot;
begin
  FLock.Enter;
  try
    FBack^.Sequence := FNextSequence;
    Inc(FNextSequence);

    // O(1) pointer swap: avoids copying ~30 KB inside the critical section
    Temp := FMiddle;
    FMiddle := FBack;
    FBack := Temp;
    FHasNewSnapshot := True;
  finally
    FLock.Leave;
  end;
end;

procedure TSimSnapshotBuffer.PushLog(const AEntry: TLogEntry);
begin
  FLock.Enter;
  try
    if FPendingLogCount >= MAX_PENDING_LOGS then
    begin
      // Drop oldest unconsumed log if UI thread stalled, preserving newest critical alerts
      Move(FPendingLogs[1], FPendingLogs[0], (MAX_PENDING_LOGS - 1) * SizeOf(TLogEntry));
      FPendingLogs[MAX_PENDING_LOGS - 1] := AEntry;
    end
    else
    begin
      FPendingLogs[FPendingLogCount] := AEntry;
      Inc(FPendingLogCount);
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TSimSnapshotBuffer.PushWheelTrack(const AStamp: TWheelTrackStamp);
begin
  FLock.Enter;
  try
    if FPendingTrackCount < MAX_PENDING_TRACKS then
    begin
      FPendingTracks[FPendingTrackCount] := AStamp;
      Inc(FPendingTrackCount);
    end
    else
    begin
      // Overwrite the oldest track stamp on extreme time-warp bursts
      Move(FPendingTracks[1], FPendingTracks[0], (MAX_PENDING_TRACKS - 1) * SizeOf(TWheelTrackStamp));
      FPendingTracks[MAX_PENDING_TRACKS - 1] := AStamp;
    end;
  finally
    FLock.Leave;
  end;
end;

function TSimSnapshotBuffer.AcquireFront(out AUpdated: Boolean): PSimSnapshot;
var
  Temp: PSimSnapshot;
begin
  AUpdated := False;
  FLock.Enter;
  try
    if FHasNewSnapshot then
    begin
      Temp := FFront;
      FFront := FMiddle;
      FMiddle := Temp;
      FHasNewSnapshot := False;
      AUpdated := True;
    end;
  finally
    FLock.Leave;
  end;
  Result := FFront;
end;

function TSimSnapshotBuffer.GetCurrentFront: PSimSnapshot; inline;
begin
  Result := FFront;
end;

function TSimSnapshotBuffer.DrainLogs(var ADest: array of TLogEntry): Integer;
var
  ToCopy, Remaining: Integer;
begin
  Result := 0;
  if Length(ADest) <= 0 then
    Exit;

  FLock.Enter;
  try
    if FPendingLogCount <= 0 then
      Exit;

    ToCopy := FPendingLogCount;
    if ToCopy > Length(ADest) then
      ToCopy := Length(ADest);

    Move(FPendingLogs[0], ADest[0], ToCopy * SizeOf(TLogEntry));
    Remaining := FPendingLogCount - ToCopy;
    if Remaining > 0 then
      Move(FPendingLogs[ToCopy], FPendingLogs[0], Remaining * SizeOf(TLogEntry));
    FPendingLogCount := Remaining;
    Result := ToCopy;
  finally
    FLock.Leave;
  end;
end;

function TSimSnapshotBuffer.DrainWheelTracks(var ADest: array of TWheelTrackStamp): Integer;
var
  ToCopy, Remaining: Integer;
begin
  Result := 0;
  if Length(ADest) <= 0 then
    Exit;

  FLock.Enter;
  try
    if FPendingTrackCount <= 0 then
      Exit;

    ToCopy := FPendingTrackCount;
    if ToCopy > Length(ADest) then
      ToCopy := Length(ADest);

    Move(FPendingTracks[0], ADest[0], ToCopy * SizeOf(TWheelTrackStamp));
    Remaining := FPendingTrackCount - ToCopy;
    if Remaining > 0 then
      Move(FPendingTracks[ToCopy], FPendingTracks[0], Remaining * SizeOf(TWheelTrackStamp));
    FPendingTrackCount := Remaining;
    Result := ToCopy;
  finally
    FLock.Leave;
  end;
end;

end.

