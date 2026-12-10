unit uHighResTimer;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  {$IFDEF MSWINDOWS}
  Windows, MMSystem,
  {$ENDIF}
  SysUtils;

type
  { Zero-allocation high-resolution stopwatch & delta timer backed by Win32 QPC.
    Safe to embed directly in worker threads or render controllers without heap overhead. }
  THighResTimer = record
  private
    FStartTicks: Int64;
    FLastTicks: Int64;
  public
    { Initializes start and last-tick markers to the current counter value. }
    procedure Start; inline;
    { Resets elapsed and delta baselines to now. }
    procedure Reset; inline;
    { Returns elapsed seconds since the previous TickDelta call and updates baseline. }
    function TickDeltaSec: Double; inline;
    { Same as TickDeltaSec, clamped to [0, AMaxDeltaSec] to guard against stall spikes. }
    function TickDeltaSecClamped(AMaxDeltaSec: Double): Double; inline;
    { Returns total elapsed seconds since Start/Reset without altering FLastTicks. }
    function ElapsedSec: Double; inline;
    { Returns total elapsed milliseconds since Start/Reset without altering FLastTicks. }
    function ElapsedMs: Double; inline;
    { Peeks elapsed milliseconds since FLastTicks without updating FLastTicks. }
    function SinceLastMs: Double; inline;
  end;

{ Returns raw hardware performance counter value (or ms fallback). }
function HighResTicks: Int64; inline;
{ Returns cached counter frequency in ticks per second. }
function HighResFrequency: Int64; inline;
{ Returns monotonic timestamp in seconds since QPC epoch. }
function HighResNowSec: Double; inline;
{ Returns monotonic timestamp in milliseconds since QPC epoch. }
function HighResNowMs: Double; inline;
{ Requests or releases 1ms Windows scheduler granularity for accurate Sleep(1) pacing. }
procedure SetWinTimerResolution1ms(AEnable: Boolean);

implementation

var
  GUseQPC: Boolean = False;
  GPerfFreq: Int64 = 1000;
  GInvFreqSec: Double = 0.001; // Precomputed reciprocal avoids division in hot loops
  GInvFreqMs: Double = 1.0;
  GTimerPeriodActive: Boolean = False;

procedure InitHighResClock;
var
  Freq: Int64;
begin
  Freq := 0;
  {$IFDEF MSWINDOWS}
  if QueryPerformanceFrequency(Freq) and (Freq > 0) then
  begin
    GUseQPC := True;
    GPerfFreq := Freq;
    GInvFreqSec := 1.0 / Double(Freq);
    GInvFreqMs := 1000.0 / Double(Freq);
    Exit;
  end;
  {$ENDIF}
  // Fallback to millisecond monotonic clock if QPC is unavailable
  GUseQPC := False;
  GPerfFreq := 1000;
  GInvFreqSec := 0.001;
  GInvFreqMs := 1.0;
end;

function HighResTicks: Int64; inline;
begin
  {$IFDEF MSWINDOWS}
  if GUseQPC then
  begin
    Result := 0;
    QueryPerformanceCounter(Result);
    Exit;
  end;
  {$ENDIF}
  Result := Int64(GetTickCount64);
end;

function HighResFrequency: Int64; inline;
begin
  Result := GPerfFreq;
end;

function HighResNowSec: Double; inline;
begin
  Result := Double(HighResTicks) * GInvFreqSec;
end;

function HighResNowMs: Double; inline;
begin
  Result := Double(HighResTicks) * GInvFreqMs;
end;

procedure SetWinTimerResolution1ms(AEnable: Boolean);
begin
  {$IFDEF MSWINDOWS}
  if AEnable and (not GTimerPeriodActive) then
  begin
    if timeBeginPeriod(1) = TIMERR_NOERROR then
      GTimerPeriodActive := True;
  end
  else if (not AEnable) and GTimerPeriodActive then
  begin
    timeEndPeriod(1);
    GTimerPeriodActive := False;
  end;
  {$ENDIF}
end;

{ THighResTimer }

procedure THighResTimer.Start; inline;
begin
  FStartTicks := HighResTicks;
  FLastTicks := FStartTicks;
end;

procedure THighResTimer.Reset; inline;
begin
  Start;
end;

function THighResTimer.TickDeltaSec: Double; inline;
var
  NowTicks, DeltaTicks: Int64;
begin
  NowTicks := HighResTicks;
  DeltaTicks := NowTicks - FLastTicks;
  FLastTicks := NowTicks;
  if DeltaTicks <= 0 then
    Result := 0.0
  else
    Result := Double(DeltaTicks) * GInvFreqSec;
end;

function THighResTimer.TickDeltaSecClamped(AMaxDeltaSec: Double): Double; inline;
begin
  Result := TickDeltaSec;
  if Result > AMaxDeltaSec then
    Result := AMaxDeltaSec;
end;

function THighResTimer.ElapsedSec: Double; inline;
var
  DeltaTicks: Int64;
begin
  DeltaTicks := HighResTicks - FStartTicks;
  if DeltaTicks <= 0 then
    Result := 0.0
  else
    Result := Double(DeltaTicks) * GInvFreqSec;
end;

function THighResTimer.ElapsedMs: Double; inline;
var
  DeltaTicks: Int64;
begin
  DeltaTicks := HighResTicks - FStartTicks;
  if DeltaTicks <= 0 then
    Result := 0.0
  else
    Result := Double(DeltaTicks) * GInvFreqMs;
end;

function THighResTimer.SinceLastMs: Double; inline;
var
  DeltaTicks: Int64;
begin
  DeltaTicks := HighResTicks - FLastTicks;
  if DeltaTicks <= 0 then
    Result := 0.0
  else
    Result := Double(DeltaTicks) * GInvFreqMs;
end;

initialization
  InitHighResClock;

finalization
  // Always restore Windows system timer granularity on exit
  SetWinTimerResolution1ms(False);

end.

