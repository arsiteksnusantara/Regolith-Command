unit uCommandQueue;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  SyncObjs,
  uAppConsts,
  uAppTypes,
  uSimSnapshot;

type
  { Thread-safe, zero-allocation command pipeline managing the full lifecycle:
    Draft (UI planning) -> InTransit (uplink latency) -> Queued -> Executing -> Completed/Cancelled/Failed.
    Uses a fixed-capacity static array to eliminate heap fragmentation on Win32. }
  TRoverCommandQueue = class
  private
    FLock: TCriticalSection;
    FItems: array[0..MAX_COMMAND_QUEUE - 1] of TRoverCommand;
    FCount: Integer;
    FNextCmdId: Integer;

    function BuildDefaultDescription(ACmdType: TCommandType; const APos: TVec2f;
      AParamInt: Integer; AParamFloat: Single): string;
    function CountByStatusLocked(AStatus: TCommandStatus): Integer;
    function FindActiveIndexLocked: Integer;
    procedure CompactHistoryLocked(AMaxRetainedHistory: Integer);
    procedure CancelNonDraftsBeforeIndexLocked(AStopIndex: Integer);
  public
    constructor Create;
    destructor Destroy; override;

    { Resets the entire command queue and command ID sequence. }
    procedure ClearAll;

    // --- UI / Main Thread Planning & Uplink API ---

    { Appends a navigation waypoint (cmdMoveTo) to the local draft queue.
      Returns the assigned CmdId (> 0) or -1 if the draft/queue capacity is full. }
    function AddDraftWaypoint(const APos: TVec2f; ASpeedMps: Single;
      AEstEnergyWh, AEstDurationSec: Single): Integer;

    { Appends a subsystem or science action to the local draft queue.
      Returns the assigned CmdId (> 0) or -1 if capacity is full. }
    function AddDraftAction(ACmdType: TCommandType; const APos: TVec2f;
      AParamInt: Integer; AParamFloat: Single; AEstEnergyWh, AEstDurationSec: Single;
      const ADesc: string = ''): Integer;

    { Removes the most recently added draft command (e.g., canvas right-click undo). }
    function RemoveLastDraft: Boolean;

    { Discards all un-transmitted csDraft commands while keeping active/queued items intact. }
    procedure ClearDrafts;

    { Returns the number of un-transmitted csDraft commands currently staged. }
    function GetDraftCount: Integer;

    { Retrieves the target coordinates of the last staged draft waypoint, if any. }
    function GetLastDraftWaypointPos(out APos: TVec2f): Boolean;

    { Promotes all csDraft commands into csInTransit with the given uplink latency.
      Returns the number of commands transmitted. }
    function TransmitDrafts(ALatencySec: Single): Integer;

    { Enqueues a high-priority command directly into csInTransit (e.g., Emergency Halt,
      Abort Queue, or immediate subsystem toggle). }
    function EnqueueImmediate(ACmdType: TCommandType; ALatencySec: Single;
      AParamInt: Integer = 0; AParamFloat: Single = 0.0; const ADesc: string = ''): Integer;

    // --- Simulation Worker Thread Execution API ---

    { Advances uplink latency timers for all csInTransit commands.
      When latency reaches zero, commands transition to csQueued.
      If ASignalAvailable is False (blackout/no LOS), latency countdown pauses. }
    procedure TickUplinkLatency(ADtSec: Single; ASignalAvailable: Boolean);

    { Retrieves the currently executing command, or promotes the oldest csQueued
      command to csExecuting if the rover is ready. Returns False if no work is queued. }
    function AcquireCurrentCommand(out ACmd: TRoverCommand): Boolean;

    { Updates completion percentage [0..100] of the currently executing command. }
    procedure UpdateActiveProgress(AProgressPct: Single);

    { Marks the currently executing command as csCompleted or csFailed and prunes old history. }
    procedure FinishActiveCommand(ASuccess: Boolean);

    { Cancels all csInTransit, csQueued, and csExecuting commands (used on Emergency Halt
      or critical mission failure). }
    procedure CancelAllActiveAndQueued;

    { Simulates radiation-induced memory corruption on unshielded queued/in-transit commands.
      Returns the number of commands corrupted/cancelled. }
    function CorruptRandomQueued(ADropChance: Single): Integer;

    { Returns True if any command is currently csInTransit, csQueued, or csExecuting. }
    function HasActiveOrQueuedWork: Boolean;

    { Thread-safe block copy of queue contents into a simulation snapshot for UI/Render. }
    procedure ExportToSnapshot(var ASnap: TSimSnapshot);
  end;

implementation

const
  // Keep up to 8 recent terminal commands visible in the UI Command Queue list
  RETAINED_HISTORY_LIMIT = 8;

{ TRoverCommandQueue }

constructor TRoverCommandQueue.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  ClearAll;
end;

destructor TRoverCommandQueue.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

procedure TRoverCommandQueue.ClearAll;
begin
  FLock.Enter;
  try
    FillChar(FItems[0], SizeOf(FItems), 0);
    FCount := 0;
    FNextCmdId := 1;
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.BuildDefaultDescription(ACmdType: TCommandType;
  const APos: TVec2f; AParamInt: Integer; AParamFloat: Single): string;
begin
  case ACmdType of
    cmdMoveTo:
      Result := Format('NAV TO (%.0f, %.0f) @ %.2f m/s', [APos.X, APos.Y, AParamFloat]);
    cmdCoreDrill:
      Result := 'CORE SAMPLE DRILL';
    cmdSpecScan:
      Result := 'SPECTROMETER SCAN';
    cmdUplinkData:
      Result := 'TRANSMIT SCIENCE DATA';
    cmdShedDust:
      Result := 'SOLAR PANEL DUST SHED';
    cmdSetPowerMode:
      Result := 'SET ' + PowerModeToStr(TPowerMode(AParamInt));
    cmdSetHeater:
      Result := Format('SET HEATER LEVEL %d', [AParamInt]);
    cmdSetLidar:
      if AParamInt <> 0 then
        Result := 'LIDAR SCANNER ON'
      else
        Result := 'LIDAR SCANNER OFF';
    cmdSetSpeed:
      Result := Format('SET TARGET SPEED %.2f m/s', [AParamFloat]);
    cmdEmergencyHalt:
      Result := 'EMERGENCY HALT (STOP)';
    cmdRecalibrate:
      Result := 'RECALIBRATE STEERING ACTUATOR';
    cmdClearQueue:
      Result := 'ABORT & CLEAR REMOTE QUEUE';
  else
    Result := 'ROVER COMMAND';
  end;
end;

function TRoverCommandQueue.CountByStatusLocked(AStatus: TCommandStatus): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to FCount - 1 do
    if FItems[I].Status = AStatus then
      Inc(Result);
end;

function TRoverCommandQueue.FindActiveIndexLocked: Integer;
var
  I: Integer;
begin
  for I := 0 to FCount - 1 do
    if FItems[I].Status = csExecuting then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

procedure TRoverCommandQueue.CompactHistoryLocked(AMaxRetainedHistory: Integer);
var
  I, HistoryCount, ExcessToDrop, WriteIdx: Integer;
  IsTerminal: Boolean;
begin
  HistoryCount := 0;
  for I := 0 to FCount - 1 do
    if FItems[I].Status in [csCompleted, csCancelled, csFailed] then
      Inc(HistoryCount);

  if HistoryCount <= AMaxRetainedHistory then
    Exit;

  ExcessToDrop := HistoryCount - AMaxRetainedHistory;
  WriteIdx := 0;

  for I := 0 to FCount - 1 do
  begin
    IsTerminal := FItems[I].Status in [csCompleted, csCancelled, csFailed];
    if IsTerminal and (ExcessToDrop > 0) then
    begin
      Dec(ExcessToDrop);
      Continue;
    end;

    if WriteIdx <> I then
      FItems[WriteIdx] := FItems[I];
    Inc(WriteIdx);
  end;

  FCount := WriteIdx;
end;

procedure TRoverCommandQueue.CancelNonDraftsBeforeIndexLocked(AStopIndex: Integer);
var
  I: Integer;
begin
  for I := 0 to AStopIndex - 1 do
    if FItems[I].Status in [csInTransit, csQueued, csExecuting] then
      FItems[I].Status := csCancelled;
end;

function TRoverCommandQueue.AddDraftWaypoint(const APos: TVec2f; ASpeedMps: Single;
  AEstEnergyWh, AEstDurationSec: Single): Integer;
begin
  if ASpeedMps < ROVER_MIN_SPEED_MPS then
    ASpeedMps := ROVER_MIN_SPEED_MPS
  else if ASpeedMps > ROVER_MAX_SPEED_MPS then
    ASpeedMps := ROVER_MAX_SPEED_MPS;

  FLock.Enter;
  try
    if CountByStatusLocked(csDraft) >= MAX_DRAFT_WAYPOINTS then
    begin
      Result := -1;
      Exit;
    end;

    if FCount >= MAX_COMMAND_QUEUE then
      CompactHistoryLocked(0);

    if FCount >= MAX_COMMAND_QUEUE then
    begin
      Result := -1;
      Exit;
    end;

    FillChar(FItems[FCount], SizeOf(TRoverCommand), 0);
    FItems[FCount].CmdId := FNextCmdId;
    Inc(FNextCmdId);
    FItems[FCount].CmdType := cmdMoveTo;
    FItems[FCount].Status := csDraft;
    FItems[FCount].TargetPos := APos;
    FItems[FCount].TargetSpeedMps := ASpeedMps;
    FItems[FCount].ParamFloat := ASpeedMps;
    FItems[FCount].EstEnergyWh := AEstEnergyWh;
    FItems[FCount].EstDurationSec := AEstDurationSec;
    FItems[FCount].Description := BuildDefaultDescription(cmdMoveTo, APos, 0, ASpeedMps);

    Result := FItems[FCount].CmdId;
    Inc(FCount);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.AddDraftAction(ACmdType: TCommandType; const APos: TVec2f;
  AParamInt: Integer; AParamFloat: Single; AEstEnergyWh, AEstDurationSec: Single;
  const ADesc: string): Integer;
var
  FinalDesc: string;
begin
  if ADesc <> '' then
    FinalDesc := ADesc
  else
    FinalDesc := BuildDefaultDescription(ACmdType, APos, AParamInt, AParamFloat);

  FLock.Enter;
  try
    if CountByStatusLocked(csDraft) >= MAX_DRAFT_WAYPOINTS then
    begin
      Result := -1;
      Exit;
    end;

    if FCount >= MAX_COMMAND_QUEUE then
      CompactHistoryLocked(0);

    if FCount >= MAX_COMMAND_QUEUE then
    begin
      Result := -1;
      Exit;
    end;

    FillChar(FItems[FCount], SizeOf(TRoverCommand), 0);
    FItems[FCount].CmdId := FNextCmdId;
    Inc(FNextCmdId);
    FItems[FCount].CmdType := ACmdType;
    FItems[FCount].Status := csDraft;
    FItems[FCount].TargetPos := APos;
    FItems[FCount].TargetSpeedMps := AParamFloat;
    FItems[FCount].ParamInt := AParamInt;
    FItems[FCount].ParamFloat := AParamFloat;
    FItems[FCount].EstEnergyWh := AEstEnergyWh;
    FItems[FCount].EstDurationSec := AEstDurationSec;
    FItems[FCount].Description := FinalDesc;

    Result := FItems[FCount].CmdId;
    Inc(FCount);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.RemoveLastDraft: Boolean;
var
  I: Integer;
begin
  Result := False;
  FLock.Enter;
  try
    for I := FCount - 1 downto 0 do
    begin
      if FItems[I].Status = csDraft then
      begin
        if I < FCount - 1 then
          Move(FItems[I + 1], FItems[I], (FCount - 1 - I) * SizeOf(TRoverCommand));
        Dec(FCount);
        Result := True;
        Exit;
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.ClearDrafts;
var
  I, WriteIdx: Integer;
begin
  FLock.Enter;
  try
    WriteIdx := 0;
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status <> csDraft then
      begin
        if WriteIdx <> I then
          FItems[WriteIdx] := FItems[I];
        Inc(WriteIdx);
      end;
    end;
    FCount := WriteIdx;
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.GetDraftCount: Integer;
begin
  FLock.Enter;
  try
    Result := CountByStatusLocked(csDraft);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.GetLastDraftWaypointPos(out APos: TVec2f): Boolean;
var
  I: Integer;
begin
  Result := False;
  APos := Vec2f(0.0, 0.0);
  FLock.Enter;
  try
    for I := FCount - 1 downto 0 do
    begin
      if (FItems[I].Status = csDraft) and (FItems[I].CmdType = cmdMoveTo) then
      begin
        APos := FItems[I].TargetPos;
        Result := True;
        Exit;
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.TransmitDrafts(ALatencySec: Single): Integer;
var
  I: Integer;
begin
  if ALatencySec < 0.0 then
    ALatencySec := 0.0;

  Result := 0;
  FLock.Enter;
  try
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status = csDraft then
      begin
        FItems[I].LatencyRemSec := ALatencySec;
        if ALatencySec <= 0.0 then
          FItems[I].Status := csQueued
        else
          FItems[I].Status := csInTransit;
        Inc(Result);
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.EnqueueImmediate(ACmdType: TCommandType; ALatencySec: Single;
  AParamInt: Integer; AParamFloat: Single; const ADesc: string): Integer;
var
  FinalDesc: string;
  InsertIdx, I: Integer;
begin
  if ALatencySec < 0.0 then
    ALatencySec := 0.0;

  if ADesc <> '' then
    FinalDesc := ADesc
  else
    FinalDesc := BuildDefaultDescription(ACmdType, Vec2f(0.0, 0.0), AParamInt, AParamFloat);

  FLock.Enter;
  try
    if FCount >= MAX_COMMAND_QUEUE then
      CompactHistoryLocked(0);

    if FCount >= MAX_COMMAND_QUEUE then
    begin
      Result := -1;
      Exit;
    end;

    // Insert before un-transmitted csDraft items so immediate commands stay in chronological uplink order
    InsertIdx := FCount;
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status = csDraft then
      begin
        InsertIdx := I;
        Break;
      end;
    end;

    if InsertIdx < FCount then
      Move(FItems[InsertIdx], FItems[InsertIdx + 1], (FCount - InsertIdx) * SizeOf(TRoverCommand));

    FillChar(FItems[InsertIdx], SizeOf(TRoverCommand), 0);
    FItems[InsertIdx].CmdId := FNextCmdId;
    Inc(FNextCmdId);
    FItems[InsertIdx].CmdType := ACmdType;
    FItems[InsertIdx].ParamInt := AParamInt;
    FItems[InsertIdx].ParamFloat := AParamFloat;
    FItems[InsertIdx].TargetSpeedMps := AParamFloat;
    FItems[InsertIdx].LatencyRemSec := ALatencySec;
    FItems[InsertIdx].Description := FinalDesc;

    if ALatencySec <= 0.0 then
    begin
      FItems[InsertIdx].Status := csQueued;
      if ACmdType in [cmdEmergencyHalt, cmdClearQueue] then
        CancelNonDraftsBeforeIndexLocked(InsertIdx);
    end
    else
      FItems[InsertIdx].Status := csInTransit;

    Result := FItems[InsertIdx].CmdId;
    Inc(FCount);
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.TickUplinkLatency(ADtSec: Single; ASignalAvailable: Boolean);
var
  I: Integer;
begin
  if (ADtSec <= 0.0) or (not ASignalAvailable) then
    Exit;

  FLock.Enter;
  try
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status = csInTransit then
      begin
        FItems[I].LatencyRemSec := FItems[I].LatencyRemSec - ADtSec;
        if FItems[I].LatencyRemSec <= 0.0 then
        begin
          FItems[I].LatencyRemSec := 0.0;
          FItems[I].Status := csQueued;

          // Emergency halt or queue abort overrides prior active/queued commands upon arrival
          if FItems[I].CmdType in [cmdEmergencyHalt, cmdClearQueue] then
            CancelNonDraftsBeforeIndexLocked(I);
        end;
      end;
    end;
    CompactHistoryLocked(RETAINED_HISTORY_LIMIT);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.AcquireCurrentCommand(out ACmd: TRoverCommand): Boolean;
var
  Idx, I: Integer;
begin
  Result := False;
  FillChar(ACmd, SizeOf(TRoverCommand), 0);

  FLock.Enter;
  try
    Idx := FindActiveIndexLocked;
    if Idx >= 0 then
    begin
      ACmd := FItems[Idx];
      Result := True;
      Exit;
    end;

    // Promote the oldest queued command to active execution
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status = csQueued then
      begin
        FItems[I].Status := csExecuting;
        FItems[I].ProgressPct := 0.0;
        ACmd := FItems[I];
        Result := True;
        Exit;
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.UpdateActiveProgress(AProgressPct: Single);
var
  Idx: Integer;
begin
  if AProgressPct < 0.0 then
    AProgressPct := 0.0
  else if AProgressPct > 100.0 then
    AProgressPct := 100.0;

  FLock.Enter;
  try
    Idx := FindActiveIndexLocked;
    if Idx >= 0 then
      FItems[Idx].ProgressPct := AProgressPct;
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.FinishActiveCommand(ASuccess: Boolean);
var
  Idx: Integer;
begin
  FLock.Enter;
  try
    Idx := FindActiveIndexLocked;
    if Idx >= 0 then
    begin
      if ASuccess then
      begin
        FItems[Idx].Status := csCompleted;
        FItems[Idx].ProgressPct := 100.0;
      end
      else
        FItems[Idx].Status := csFailed;
    end;
    CompactHistoryLocked(RETAINED_HISTORY_LIMIT);
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.CancelAllActiveAndQueued;
var
  I: Integer;
begin
  FLock.Enter;
  try
    for I := 0 to FCount - 1 do
      if FItems[I].Status in [csInTransit, csQueued, csExecuting] then
        FItems[I].Status := csCancelled;
    CompactHistoryLocked(RETAINED_HISTORY_LIMIT);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.CorruptRandomQueued(ADropChance: Single): Integer;
var
  I: Integer;
begin
  Result := 0;
  if ADropChance <= 0.0 then
    Exit;

  FLock.Enter;
  try
    for I := 0 to FCount - 1 do
    begin
      if (FItems[I].Status in [csQueued, csInTransit]) and (Random < ADropChance) then
      begin
        FItems[I].Status := csFailed;
        FItems[I].Description := '[RAD CORRUPTED] ' + Copy(FItems[I].Description, 1, 45);
        Inc(Result);
      end;
    end;
    CompactHistoryLocked(RETAINED_HISTORY_LIMIT);
  finally
    FLock.Leave;
  end;
end;

function TRoverCommandQueue.HasActiveOrQueuedWork: Boolean;
var
  I: Integer;
begin
  Result := False;
  FLock.Enter;
  try
    for I := 0 to FCount - 1 do
    begin
      if FItems[I].Status in [csInTransit, csQueued, csExecuting] then
      begin
        Result := True;
        Exit;
      end;
    end;
  finally
    FLock.Leave;
  end;
end;

procedure TRoverCommandQueue.ExportToSnapshot(var ASnap: TSimSnapshot);
begin
  FLock.Enter;
  try
    ASnap.CommandCount := FCount;
    if FCount > 0 then
      Move(FItems[0], ASnap.Commands[0], FCount * SizeOf(TRoverCommand));
  finally
    FLock.Leave;
  end;
end;

end.
