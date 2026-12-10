unit uAudioManager;

{$mode objfpc}{$H+}

interface

uses
  {$IFDEF MSWINDOWS}
  Windows,
  {$ENDIF}
  SysUtils,
  Math,
  BASS,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uConfigManager;

type
  // Short polyphonic one-shot sound effects backed by BASS HSAMPLE
  TSfxKind = (
    sfxUIClick,
    sfxUplinkTx,
    sfxAlarmWarning,
    sfxAlarmCritical
  );

  // Continuous looping background/mechanical channels backed by BASS HSTREAM
  TLoopKind = (
    loopAvionicsHum,
    loopDustWind,
    loopMotorDrive,
    loopCoreDrill
  );

  { Polyphonic audio controller bound to BASS 2.4 (Win32 bass.dll).
    Provides graceful silent fallback when hardware/assets are unavailable,
    dirty-checked DSP attribute updates (volume/pitch), and alert cooldowns
    to keep CPU overhead near zero during 60 FPS rendering. }
  TAudioManager = class
  private
    type
      TLoopChannelState = record
        Stream: HSTREAM;
        BaseFreq: Single;
        LastVol: Single;
        LastFreq: Single;
        Playing: Boolean;
      end;
  private
    FInitialized: Boolean;
    FEnabled: Boolean;
    FPaused: Boolean;
    FLastErrorCode: LongInt;

    FMasterVolume: Single;
    FSFXVolume: Single;
    FAmbientVolume: Single;

    FSamples: array[TSfxKind] of HSAMPLE;
    FLoops: array[TLoopKind] of TLoopChannelState;

    // Cooldown timers (seconds) to prevent warning/critical alarms from flooding channels
    FWarnCooldownSec: Single;
    FCritCooldownSec: Single;

    function LoadSampleAsset(const AFilePath: string; AMaxPolyphony: DWORD): HSAMPLE;
    function LoadLoopAsset(const AFilePath: string; out AState: TLoopChannelState): Boolean;
    procedure FreeAllAssets;

    procedure UpdateLoopChannel(AKind: TLoopKind; ATargetVol, APitchScale: Single);
    procedure ApplyGlobalVolume; inline;
  public
    constructor Create;
    destructor Destroy; override;

    { Initializes BASS output device and preloads WAV assets from bin\asset\audio\.
      Returns False if disabled or device init fails (enters silent fallback safely). }
    function Initialize(AConfig: TConfigManager; AWindowHandle: {$IFDEF MSWINDOWS}HWND{$ELSE}Pointer{$ENDIF} = 0): Boolean;
    { Stops playback, frees all loaded samples/streams, and releases BASS. }
    procedure Shutdown;

    { Plays a polyphonic one-shot sound effect (click, uplink, warning, critical). }
    procedure PlaySFX(AKind: TSfxKind; AVolumeScale: Single = 1.0);

    { Synchronizes continuous mechanical/ambient loops and alarm triggers with
      the latest simulation snapshot (modulates motor pitch by speed and wheel slip). }
    procedure UpdateFromSnapshot(const ASnap: TSimSnapshot; ARealDtSec: Single);

    { Immediately stops all looping channels (e.g., on mission reset or menu transition). }
    procedure StopAllLoops;
    { Globally pauses or resumes BASS mixing (e.g., when application loses focus). }
    procedure SetPaused(APaused: Boolean);
    { Enables or mutes audio output dynamically without destroying loaded handles. }
    procedure SetEnabled(AEnabled: Boolean);
    { Updates normalized [0..1] master, SFX, and ambient gain levels. }
    procedure SetVolumes(AMaster, ASFX, AAmbient: Single);

    property Initialized: Boolean read FInitialized;
    property Enabled: Boolean read FEnabled write SetEnabled;
    property Paused: Boolean read FPaused write SetPaused;
    property MasterVolume: Single read FMasterVolume;
    property SFXVolume: Single read FSFXVolume;
    property AmbientVolume: Single read FAmbientVolume;
    property LastErrorCode: LongInt read FLastErrorCode;
  end;

implementation

const
  VOL_DIRTY_EPSILON  = 0.005;  // Skip BASS_ChannelSetAttribute if volume delta < 0.5%
  FREQ_DIRTY_EPSILON = 20.0;   // Skip BASS_ChannelSetAttribute if freq delta < 20 Hz
  WARN_COOLDOWN_SEC  = 4.5;
  CRIT_COOLDOWN_SEC  = 2.2;

{ TAudioManager }

constructor TAudioManager.Create;
begin
  inherited Create;
  FInitialized := False;
  FEnabled := True;
  FPaused := False;
  FLastErrorCode := BASS_OK;

  FMasterVolume := 0.80;
  FSFXVolume := 0.85;
  FAmbientVolume := 0.60;

  FillChar(FSamples, SizeOf(FSamples), 0);
  FillChar(FLoops, SizeOf(FLoops), 0);

  FWarnCooldownSec := 0.0;
  FCritCooldownSec := 0.0;
end;

destructor TAudioManager.Destroy;
begin
  Shutdown;
  inherited Destroy;
end;

function TAudioManager.LoadSampleAsset(const AFilePath: string; AMaxPolyphony: DWORD): HSAMPLE;
var
  UPath: UnicodeString;
begin
  Result := 0;
  if (not FInitialized) or (not FileExists(AFilePath)) then
    Exit;

  // BASS_UNICODE ensures full Windows path compatibility with UTF-16 WideString
  UPath := UnicodeString(AFilePath);
  Result := BASS_SampleLoad(
    False,
    PWideChar(UPath),
    0,
    0,
    AMaxPolyphony,
    BASS_SAMPLE_OVER_POS or BASS_UNICODE
  );
  if Result = 0 then
    FLastErrorCode := BASS_ErrorGetCode;
end;

function TAudioManager.LoadLoopAsset(const AFilePath: string;
  out AState: TLoopChannelState): Boolean;
var
  UPath: UnicodeString;
  Info: BASS_CHANNELINFO;
begin
  FillChar(AState, SizeOf(TLoopChannelState), 0);
  AState.BaseFreq := 44100.0;
  AState.LastVol := -1.0;
  AState.LastFreq := -1.0;
  Result := False;

  if (not FInitialized) or (not FileExists(AFilePath)) then
    Exit;

  UPath := UnicodeString(AFilePath);
  AState.Stream := BASS_StreamCreateFile(
    False,
    PWideChar(UPath),
    0,
    0,
    BASS_SAMPLE_LOOP or BASS_UNICODE
  );

  if AState.Stream = 0 then
  begin
    FLastErrorCode := BASS_ErrorGetCode;
    Exit;
  end;

  FillChar(Info, SizeOf(Info), 0);
  if BASS_ChannelGetInfo(AState.Stream, Info) and (Info.freq > 0) then
    AState.BaseFreq := Single(Info.freq);

  // Start silent until simulation snapshot activates the channel
  BASS_ChannelSetAttribute(AState.Stream, BASS_ATTRIB_VOL, 0.0);
  AState.LastVol := 0.0;
  AState.LastFreq := AState.BaseFreq;
  AState.Playing := False;
  Result := True;
end;

procedure TAudioManager.FreeAllAssets;
var
  S: TSfxKind;
  L: TLoopKind;
begin
  for S := Low(TSfxKind) to High(TSfxKind) do
  begin
    if FSamples[S] <> 0 then
    begin
      BASS_SampleFree(FSamples[S]);
      FSamples[S] := 0;
    end;
  end;

  for L := Low(TLoopKind) to High(TLoopKind) do
  begin
    if FLoops[L].Stream <> 0 then
    begin
      BASS_ChannelStop(FLoops[L].Stream);
      BASS_StreamFree(FLoops[L].Stream);
      FillChar(FLoops[L], SizeOf(TLoopChannelState), 0);
    end;
  end;
end;

procedure TAudioManager.ApplyGlobalVolume; inline;
begin
  if not FInitialized then
    Exit;

  if FEnabled then
    BASS_SetVolume(FMasterVolume)
  else
    BASS_SetVolume(0.0);
end;

procedure TAudioManager.UpdateLoopChannel(AKind: TLoopKind; ATargetVol, APitchScale: Single);
var
  EffVol, TargetFreq: Single;
  St: ^TLoopChannelState;
begin
  St := @FLoops[AKind];
  if St^.Stream = 0 then
    Exit;

  if (not FEnabled) or FPaused then
    EffVol := 0.0
  else
    EffVol := EnsureRange(ATargetVol, 0.0, 1.0);

  if EffVol <= 0.004 then
  begin
    // Pause silent loops to avoid unnecessary software mixer CPU usage
    if St^.Playing then
    begin
      BASS_ChannelSetAttribute(St^.Stream, BASS_ATTRIB_VOL, 0.0);
      BASS_ChannelPause(St^.Stream);
      St^.LastVol := 0.0;
      St^.Playing := False;
    end;
    Exit;
  end;

  // Apply volume only when delta exceeds epsilon
  if Abs(EffVol - St^.LastVol) >= VOL_DIRTY_EPSILON then
  begin
    BASS_ChannelSetAttribute(St^.Stream, BASS_ATTRIB_VOL, EffVol);
    St^.LastVol := EffVol;
  end;

  // Apply pitch/frequency modulation (clamped to safe playback multiplier)
  TargetFreq := St^.BaseFreq * EnsureRange(APitchScale, 0.50, 2.00);
  if Abs(TargetFreq - St^.LastFreq) >= FREQ_DIRTY_EPSILON then
  begin
    BASS_ChannelSetAttribute(St^.Stream, BASS_ATTRIB_FREQ, TargetFreq);
    St^.LastFreq := TargetFreq;
  end;

  // Start or resume playback if inactive
  if (not St^.Playing) or (BASS_ChannelIsActive(St^.Stream) <> BASS_ACTIVE_PLAYING) then
  begin
    if BASS_ChannelPlay(St^.Stream, False) then
      St^.Playing := True;
  end;
end;

function TAudioManager.Initialize(AConfig: TConfigManager;
  AWindowHandle: {$IFDEF MSWINDOWS}HWND{$ELSE}Pointer{$ENDIF}): Boolean;
var
  SampleRate: DWORD;
begin
  Result := False;
  Shutdown;

  if AConfig = nil then
    Exit;

  FEnabled := AConfig.Settings.AudioEnabled;
  FMasterVolume := EnsureRange(AConfig.Settings.MasterVolume, 0.0, 1.0);
  FSFXVolume := EnsureRange(AConfig.Settings.SFXVolume, 0.0, 1.0);
  FAmbientVolume := EnsureRange(AConfig.Settings.AmbientVolume, 0.0, 1.0);
  SampleRate := DWORD(EnsureRange(AConfig.Settings.AudioSampleRate, 22050, 96000));

  // Verify loaded bass.dll matches BASS 2.4 ABI (prevents silent struct mismatch)
  if (BASS_GetVersion shr 16) <> BASSVERSION then
  begin
    FLastErrorCode := BASS_ERROR_VERSION;
    Exit;
  end;

  // Initialize default Windows audio device (-1)
  if not BASS_Init(-1, SampleRate, 0, AWindowHandle, nil) then
  begin
    FLastErrorCode := BASS_ErrorGetCode;
    // Allow graceful fallback if BASS was already initialized elsewhere
    if FLastErrorCode <> BASS_ERROR_ALREADY then
      Exit;
  end;

  FInitialized := True;
  FPaused := False;
  FLastErrorCode := BASS_OK;

  ApplyGlobalVolume;

  // Preload polyphonic one-shot SFX samples with controlled voice limits
  FSamples[sfxUIClick]       := LoadSampleAsset(AConfig.GetAudioFilePath(SFX_UI_CLICK), 6);
  FSamples[sfxUplinkTx]      := LoadSampleAsset(AConfig.GetAudioFilePath(SFX_UPLINK_TX), 4);
  FSamples[sfxAlarmWarning]  := LoadSampleAsset(AConfig.GetAudioFilePath(SFX_ALARM_WARNING), 2);
  FSamples[sfxAlarmCritical] := LoadSampleAsset(AConfig.GetAudioFilePath(SFX_ALARM_CRITICAL), 2);

  // Preload continuous looped ambient & mechanical streams
  LoadLoopAsset(AConfig.GetAudioFilePath(SFX_AMB_AVIONICS), FLoops[loopAvionicsHum]);
  LoadLoopAsset(AConfig.GetAudioFilePath(SFX_AMB_DUST_WIND), FLoops[loopDustWind]);
  LoadLoopAsset(AConfig.GetAudioFilePath(SFX_MOTOR_LOOP), FLoops[loopMotorDrive]);
  LoadLoopAsset(AConfig.GetAudioFilePath(SFX_DRILL_LOOP), FLoops[loopCoreDrill]);

  Result := True;
end;

procedure TAudioManager.Shutdown;
begin
  if not FInitialized then
    Exit;

  FreeAllAssets;
  BASS_Free;
  FInitialized := False;
  FPaused := False;
end;

procedure TAudioManager.PlaySFX(AKind: TSfxKind; AVolumeScale: Single);
var
  Chan: HCHANNEL;
  Vol: Single;
begin
  if (not FInitialized) or (not FEnabled) or FPaused then
    Exit;
  if FSamples[AKind] = 0 then
    Exit;

  Vol := EnsureRange(FSFXVolume * AVolumeScale, 0.0, 1.0);
  if Vol <= 0.004 then
    Exit;

  Chan := BASS_SampleGetChannel(FSamples[AKind], False);
  if Chan <> 0 then
  begin
    BASS_ChannelSetAttribute(Chan, BASS_ATTRIB_VOL, Vol);
    BASS_ChannelPlay(Chan, True);
  end;
end;

procedure TAudioManager.UpdateFromSnapshot(const ASnap: TSimSnapshot; ARealDtSec: Single);
var
  AvionicsVol, WindVol, MotorVol, MotorPitch, DrillVol: Single;
  SpeedNorm, SlipNorm: Single;
  HasCritical, HasWarning: Boolean;
begin
  if not FInitialized then
    Exit;

  // Tick alarm cooldown timers in real wall-clock time
  if FWarnCooldownSec > 0.0 then
  begin
    FWarnCooldownSec := FWarnCooldownSec - ARealDtSec;
    if FWarnCooldownSec < 0.0 then
      FWarnCooldownSec := 0.0;
  end;
  if FCritCooldownSec > 0.0 then
  begin
    FCritCooldownSec := FCritCooldownSec - ARealDtSec;
    if FCritCooldownSec < 0.0 then
      FCritCooldownSec := 0.0;
  end;

  if (not FEnabled) or FPaused or ASnap.Env.IsPaused then
  begin
    UpdateLoopChannel(loopAvionicsHum, 0.0, 1.0);
    UpdateLoopChannel(loopDustWind, 0.0, 1.0);
    UpdateLoopChannel(loopMotorDrive, 0.0, 1.0);
    UpdateLoopChannel(loopCoreDrill, 0.0, 1.0);
    Exit;
  end;

  // 1. Avionics subtle hum: active while rover is operational, softer in hibernation
  if (ASnap.Outcome <> moInProgress) or (ASnap.Rover.State = rsFailed) then
    AvionicsVol := 0.0
  else if ASnap.Rover.State = rsHibernating then
    AvionicsVol := FAmbientVolume * 0.20
  else
    AvionicsVol := FAmbientVolume * 0.42;
  UpdateLoopChannel(loopAvionicsHum, AvionicsVol, 1.0);

  // 2. Surface dust wind: scales continuously with atmospheric weather state
  case ASnap.Env.Weather of
    wsDustStorm: WindVol := FAmbientVolume * 0.95;
    wsDusty:     WindVol := FAmbientVolume * 0.45;
  else
    WindVol := FAmbientVolume * 0.14;
  end;
  UpdateLoopChannel(loopDustWind, WindVol, 1.0 + (1.0 - ASnap.Env.AtmosphericClarity) * 0.25);

  // 3. Drive motor loop: active when moving; pitch & volume respond to speed and wheel slip
  if (ASnap.Rover.State = rsMoving) and (ASnap.Outcome = moInProgress) then
  begin
    SpeedNorm := EnsureRange(ASnap.Rover.TargetSpeedMps / ROVER_MAX_SPEED_MPS, 0.15, 1.0);
    SlipNorm := EnsureRange(ASnap.Rover.SlipPct * 0.01, 0.0, 1.0);
    MotorVol := FSFXVolume * (0.28 + 0.38 * SpeedNorm + 0.24 * SlipNorm);
    MotorPitch := 0.78 + (0.42 * SpeedNorm) + (0.55 * SlipNorm);
  end
  else
  begin
    MotorVol := 0.0;
    MotorPitch := 1.0;
  end;
  UpdateLoopChannel(loopMotorDrive, MotorVol, MotorPitch);

  // 4. Mechanical drill / dust vibration loop
  if (ASnap.Outcome = moInProgress) and (ASnap.Rover.State in [rsDrilling, rsSheddingDust]) then
  begin
    if ASnap.Rover.State = rsDrilling then
    begin
      DrillVol := FSFXVolume * 0.65;
      UpdateLoopChannel(loopCoreDrill, DrillVol, 1.0);
    end
    else
    begin
      DrillVol := FSFXVolume * 0.40;
      UpdateLoopChannel(loopCoreDrill, DrillVol, 1.35);
    end;
  end
  else
    UpdateLoopChannel(loopCoreDrill, 0.0, 1.0);

  // 5. Throttled critical & warning audio alarms
  if ASnap.Outcome = moInProgress then
  begin
    HasCritical := (afTempCrit in ASnap.Alerts) or
                   (afRadBlackout in ASnap.Alerts) or
                   (afSteepSlope in ASnap.Alerts) or
                   ((afLowBattery in ASnap.Alerts) and (ASnap.Rover.BatteryWh < ASnap.Rover.BatteryMaxCapWh * 0.10));

    HasWarning := (afLowBattery in ASnap.Alerts) or
                  (afHighSlip in ASnap.Alerts) or
                  (afTempWarn in ASnap.Alerts) or
                  (afDustStorm in ASnap.Alerts) or
                  (afRadWarning in ASnap.Alerts) or
                  (afActuatorJam in ASnap.Alerts);

    if HasCritical and (FCritCooldownSec <= 0.0) then
    begin
      PlaySFX(sfxAlarmCritical, 0.90);
      FCritCooldownSec := CRIT_COOLDOWN_SEC;
      FWarnCooldownSec := WARN_COOLDOWN_SEC;
    end
    else if HasWarning and (FWarnCooldownSec <= 0.0) then
    begin
      PlaySFX(sfxAlarmWarning, 0.70);
      FWarnCooldownSec := WARN_COOLDOWN_SEC;
    end;
  end;
end;

procedure TAudioManager.StopAllLoops;
var
  L: TLoopKind;
begin
  if not FInitialized then
    Exit;

  for L := Low(TLoopKind) to High(TLoopKind) do
  begin
    if FLoops[L].Stream <> 0 then
    begin
      BASS_ChannelStop(FLoops[L].Stream);
      FLoops[L].Playing := False;
      FLoops[L].LastVol := 0.0;
    end;
  end;
end;

procedure TAudioManager.SetPaused(APaused: Boolean);
begin
  if FPaused = APaused then
    Exit;
  FPaused := APaused;

  if not FInitialized then
    Exit;

  if FPaused then
    BASS_Pause
  else
    BASS_Start;
end;

procedure TAudioManager.SetEnabled(AEnabled: Boolean);
begin
  if FEnabled = AEnabled then
    Exit;
  FEnabled := AEnabled;
  ApplyGlobalVolume;

  if not FEnabled then
    StopAllLoops;
end;

procedure TAudioManager.SetVolumes(AMaster, ASFX, AAmbient: Single);
begin
  FMasterVolume := EnsureRange(AMaster, 0.0, 1.0);
  FSFXVolume := EnsureRange(ASFX, 0.0, 1.0);
  FAmbientVolume := EnsureRange(AAmbient, 0.0, 1.0);
  ApplyGlobalVolume;
end;

end.

