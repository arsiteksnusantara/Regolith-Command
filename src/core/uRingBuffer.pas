unit uRingBuffer;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  uAppConsts,
  uAppTypes;

type
  PTelemetryPoint = ^TTelemetryPoint;

  { Value-type fixed-capacity circular buffer for 12-hour telemetry history.
    Embedded directly inside thread-safe simulation snapshots to allow single-block
    memory copying with zero heap allocation or pointer aliasing on Win32. }
  TTelemetryRingBuffer = record
  private
    FData: array[0..TELEMETRY_RING_CAP - 1] of TTelemetryPoint;
    FHead: Integer;    // Next write slot [0..TELEMETRY_RING_CAP - 1]
    FCount: Integer;   // Active samples [0..TELEMETRY_RING_CAP]
    FVersion: Cardinal;// Monotonic change counter for 2 Hz graph dirty-checking
    function GetItem(AIndex: Integer): TTelemetryPoint; inline;
    function GetIsEmpty: Boolean; inline;
    function GetIsFull: Boolean; inline;
  public
    { Resets buffer indices without zeroing the full backing array. }
    procedure Clear; inline;
    { Appends a new sample, overwriting the oldest entry when full. }
    procedure Push(const AItem: TTelemetryPoint); inline;
    { Returns a read-only pointer to sample at logical index (0 = oldest). }
    function GetItemPtr(AIndex: Integer): PTelemetryPoint; inline;
    { Retrieves the most recently pushed sample. }
    function GetLatest(out AItem: TTelemetryPoint): Boolean; inline;
    { Copies samples in chronological order (oldest to newest) using at most two Move calls. }
    function CopyToLinear(var ADest: array of TTelemetryPoint): Integer;

    property Count: Integer read FCount;
    property Version: Cardinal read FVersion;
    property IsEmpty: Boolean read GetIsEmpty;
    property IsFull: Boolean read GetIsFull;
    property Items[AIndex: Integer]: TTelemetryPoint read GetItem; default;
  end;

  { Reusable fixed-capacity generic ring buffer (allocates once at creation).
    Suitable for event logs, particle pools, or rolling averages. }
  generic TRingBuffer<T> = class
  private
    FData: array of T;
    FCapacity: Integer;
    FHead: Integer;
    FCount: Integer;
    FVersion: Cardinal;
    function GetItem(AIndex: Integer): T; inline;
    function GetIsEmpty: Boolean; inline;
    function GetIsFull: Boolean; inline;
  public
    constructor Create(ACapacity: Integer);
    { Clears logical contents; retains pre-allocated backing memory. }
    procedure Clear; inline;
    { Pushes an item; overwrites the oldest element if at capacity. }
    procedure Push(const AItem: T); inline;
    { Pops and returns the oldest item (FIFO). Returns False if empty. }
    function TryPopOldest(out AItem: T): Boolean; inline;
    { Peeks the newest item without removing it. }
    function TryPeekLatest(out AItem: T): Boolean; inline;

    property Capacity: Integer read FCapacity;
    property Count: Integer read FCount;
    property Version: Cardinal read FVersion;
    property IsEmpty: Boolean read GetIsEmpty;
    property IsFull: Boolean read GetIsFull;
    property Items[AIndex: Integer]: T read GetItem; default;
  end;

  { Specialized circular buffer for tactical event log entries. }
  TLogRingBuffer = specialize TRingBuffer<TLogEntry>;

implementation

{ TTelemetryRingBuffer }

procedure TTelemetryRingBuffer.Clear; inline;
begin
  FHead := 0;
  FCount := 0;
  Inc(FVersion);
end;

procedure TTelemetryRingBuffer.Push(const AItem: TTelemetryPoint); inline;
begin
  FData[FHead] := AItem;
  Inc(FHead);
  if FHead >= TELEMETRY_RING_CAP then
    FHead := 0;
  if FCount < TELEMETRY_RING_CAP then
    Inc(FCount);
  Inc(FVersion);
end;

function TTelemetryRingBuffer.GetItem(AIndex: Integer): TTelemetryPoint; inline;
var
  PhysIdx: Integer;
begin
  PhysIdx := FHead - FCount + AIndex;
  if PhysIdx < 0 then
    Inc(PhysIdx, TELEMETRY_RING_CAP);
  Result := FData[PhysIdx];
end;

function TTelemetryRingBuffer.GetItemPtr(AIndex: Integer): PTelemetryPoint; inline;
var
  PhysIdx: Integer;
begin
  PhysIdx := FHead - FCount + AIndex;
  if PhysIdx < 0 then
    Inc(PhysIdx, TELEMETRY_RING_CAP);
  Result := @FData[PhysIdx];
end;

function TTelemetryRingBuffer.GetLatest(out AItem: TTelemetryPoint): Boolean; inline;
var
  LatestIdx: Integer;
begin
  if FCount <= 0 then
  begin
    Result := False;
    Exit;
  end;
  LatestIdx := FHead - 1;
  if LatestIdx < 0 then
    LatestIdx := TELEMETRY_RING_CAP - 1;
  AItem := FData[LatestIdx];
  Result := True;
end;

function TTelemetryRingBuffer.CopyToLinear(var ADest: array of TTelemetryPoint): Integer;
var
  ToCopy, OldestIdx, FirstChunk: Integer;
begin
  if (FCount <= 0) or (Length(ADest) <= 0) then
  begin
    Result := 0;
    Exit;
  end;

  ToCopy := FCount;
  if ToCopy > Length(ADest) then
    ToCopy := Length(ADest);

  // Start from the oldest retained sample within the requested copy window
  OldestIdx := FHead - ToCopy;
  if OldestIdx < 0 then
    Inc(OldestIdx, TELEMETRY_RING_CAP);

  FirstChunk := TELEMETRY_RING_CAP - OldestIdx;
  if FirstChunk >= ToCopy then
    Move(FData[OldestIdx], ADest[0], ToCopy * SizeOf(TTelemetryPoint))
  else
  begin
    Move(FData[OldestIdx], ADest[0], FirstChunk * SizeOf(TTelemetryPoint));
    Move(FData[0], ADest[FirstChunk], (ToCopy - FirstChunk) * SizeOf(TTelemetryPoint));
  end;

  Result := ToCopy;
end;

function TTelemetryRingBuffer.GetIsEmpty: Boolean; inline;
begin
  Result := FCount = 0;
end;

function TTelemetryRingBuffer.GetIsFull: Boolean; inline;
begin
  Result := FCount = TELEMETRY_RING_CAP;
end;

{ TRingBuffer<T> }

constructor TRingBuffer.Create(ACapacity: Integer);
begin
  inherited Create;
  if ACapacity < 1 then
    ACapacity := 1;
  FCapacity := ACapacity;
  SetLength(FData, FCapacity);
  FHead := 0;
  FCount := 0;
  FVersion := 0;
end;

procedure TRingBuffer.Clear; inline;
begin
  FHead := 0;
  FCount := 0;
  Inc(FVersion);
end;

procedure TRingBuffer.Push(const AItem: T); inline;
begin
  FData[FHead] := AItem;
  Inc(FHead);
  if FHead >= FCapacity then
    FHead := 0;
  if FCount < FCapacity then
    Inc(FCount);
  Inc(FVersion);
end;

function TRingBuffer.TryPopOldest(out AItem: T): Boolean; inline;
var
  OldestIdx: Integer;
begin
  if FCount <= 0 then
  begin
    AItem := Default(T);
    Result := False;
    Exit;
  end;
  OldestIdx := FHead - FCount;
  if OldestIdx < 0 then
    Inc(OldestIdx, FCapacity);
  AItem := FData[OldestIdx];
  Dec(FCount);
  Inc(FVersion);
  Result := True;
end;

function TRingBuffer.TryPeekLatest(out AItem: T): Boolean; inline;
var
  LatestIdx: Integer;
begin
  if FCount <= 0 then
  begin
    AItem := Default(T);
    Result := False;
    Exit;
  end;
  LatestIdx := FHead - 1;
  if LatestIdx < 0 then
    LatestIdx := FCapacity - 1;
  AItem := FData[LatestIdx];
  Result := True;
end;

function TRingBuffer.GetItem(AIndex: Integer): T; inline;
var
  PhysIdx: Integer;
begin
  PhysIdx := FHead - FCount + AIndex;
  if PhysIdx < 0 then
    Inc(PhysIdx, FCapacity);
  Result := FData[PhysIdx];
end;

function TRingBuffer.GetIsEmpty: Boolean; inline;
begin
  Result := FCount = 0;
end;

function TRingBuffer.GetIsFull: Boolean; inline;
begin
  Result := FCount = FCapacity;
end;

end.

