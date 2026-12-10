unit uHUDUpdater;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Math,
  Graphics,
  Controls,
  StdCtrls,
  ComCtrls,
  ExtCtrls,
  Buttons,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uUIStateMachine,
  uCanvasInput;

type
  { Optional LCL widget bindings populated once by TMainForm.
    Any nil field is safely skipped, allowing progressive UI layout wiring
    without null-reference checks in form code. }
  THUDControlBindings = record
    // --- Top Telemetry Strip ---
    lblMissionTitle: TLabel;
    lblSolTime: TLabel;
    lblWeather: TLabel;
    lblBattery: TLabel;
    pbBattery: TProgressBar;
    lblSolarNet: TLabel;
    lblCoreTemp: TLabel;
    lblCommStatus: TLabel;
    lblPrimaryProg: TLabel;
    lblLiveScore: TLabel;
    pnlAlertStrip: TPanel;
    lblAlertStrip: TLabel;

    // --- Rover Kinematics & Hardware Health ---
    lblRoverState: TLabel;
    lblRoverPos: TLabel;
    lblRoverMotion: TLabel;
    lblRoverSlope: TLabel;
    lblRoverIntegrity: TLabel;
    pbIntegrity: TProgressBar;
    lblRoverDust: TLabel;
    pbDust: TProgressBar;
    lblScienceMem: TLabel;
    pbScienceMem: TProgressBar;

    // --- Active Subsystem Modes ---
    lblPowerMode: TLabel;
    lblHeaterState: TLabel;
    lblLidarState: TLabel;
    lblActuatorState: TLabel;

    // --- Playback, Canvas Tool & Live Cursor Readouts ---
    lblTimeWarp: TLabel;
    lblToolMode: TLabel;
    lblCursorCoords: TLabel;
    btnPauseResume: TControl;
    btnWaypointMode: TControl;
    btnFollowRover: TControl;

    // --- Contextual Action Button Enablement ---
    btnTransmitDrafts: TControl;
    btnClearDrafts: TControl;
    btnRecalibrate: TControl;
    btnShedDust: TControl;
    btnUplinkData: TControl;
    btnCoreDrill: TControl;
    btnSpecScan: TControl;

    // --- Tactical Map Inspector Panel ---
    lblInspTitle: TLabel;
    lblInspCoords: TLabel;
    lblInspTerrain: TLabel;
    lblInspExposure: TLabel;
    lblInspScience: TLabel;
    lblInspRouteCost: TLabel;

    // --- Command Queue & Chronological Event Log ---
    lblQueueSummary: TLabel;
    lstCommandQueue: TListBox;
    lstEventLog: TListBox;
    memEventLog: TMemo;
  end;

  { Win32 GDI-friendly HUD synchronization controller.
    Throttles LCL widget updates to HUDUpdateHz (default 10 Hz) and dirty-checks
    every caption, font color, progress bar, button state, and list item before
    touching Win32 window handles, eliminating flicker and WM_SETTEXT overhead
    during 60 FPS map rendering. }
  THUDUpdater = class
  private
    FBindings: THUDControlBindings;
    FMinIntervalSec: Single;
    FAccumSec: Single;
    FDirty: Boolean;

    FLastQueueHash: Cardinal;
    FLastCursorKey: Cardinal;

    procedure SetLabelText(ALabel: TLabel; const AText: string;
      AColor: TColor = clNone); inline;
    procedure SetProgressVal(ABar: TProgressBar; APercent: Single); inline;
    procedure SetControlEnabled(ACtrl: TControl; AEnabled: Boolean); inline;
    procedure SetControlCaption(ACtrl: TControl; const ACaption: string); inline;

    function ComputeQueueHash(const ASnap: TSimSnapshot): Cardinal;
    function RoverStateToStr(AState: TRoverState): string;
    function WeatherToStr(AWeather: TWeatherState): string;
    function ToolModeToStr(AMode: TCanvasToolMode): string;
    function BuildPrimaryAlertText(const ASnap: TSimSnapshot; out AColor: TColor): string;
    function FormatLogLine(const AEntry: TLogEntry): string;

    procedure UpdateTopTelemetry(const ASnap: TSimSnapshot);
    procedure UpdateRoverSubsystems(const ASnap: TSimSnapshot);
    procedure UpdateControlsAndCursor(const ASnap: TSimSnapshot;
      AUIState: TUIStateMachine; AInput: TCanvasInputController;
      AFollowRover: Boolean);
    procedure UpdateInspectorPanel(const ASnap: TSimSnapshot;
      AUIState: TUIStateMachine);
    procedure UpdateCommandQueueList(const ASnap: TSimSnapshot);
  public
    constructor Create;

    { Configures HUD refresh frequency in Hz (default 10 Hz from app_settings.ini). }
    procedure Configure(AHUDUpdateHz: Integer);

    { Binds LCL form controls and resets dirty-tracking caches. }
    procedure Bind(const ABindings: THUDControlBindings);

    { Forces an immediate full HUD refresh on the next UpdateFromSnapshot call. }
    procedure Invalidate; inline;

    { Clears the chronological event console and resets cached list hashes (on mission load). }
    procedure ResetForMission;

    { Appends newly drained simulation log entries to the UI console (capped at MAX_LOG_LINES). }
    procedure AppendLogs(const ALogs: array of TLogEntry; ACount: Integer);

    { Throttled update of all bound LCL HUD panels from the latest simulation snapshot.
      Returns True if a HUD refresh pass occurred. }
    function UpdateFromSnapshot(const ASnap: TSimSnapshot;
      AUIState: TUIStateMachine; AInput: TCanvasInputController;
      AFollowRover: Boolean; ARealDtSec: Single;
      AForce: Boolean = False): Boolean;

    property Bindings: THUDControlBindings read FBindings;
  end;

implementation

const
  HUD_CLR_TEXT     = TColor($00F2E6DA); // Crisp cool-white primary text
  HUD_CLR_MUTED    = TColor($00AC9A8A); // Muted slate secondary label
  HUD_CLR_CYAN     = TColor($00E8C840); // Active telemetry cyan
  HUD_CLR_GREEN    = TColor($0068C838); // Nominal / uploaded emerald
  HUD_CLR_AMBER    = TColor($0030A8E8); // Caution / warning amber
  HUD_CLR_RED      = TColor($004040E6); // Critical hazard / blackout crimson

{$PUSH}
{$R-}
{$Q-}
procedure MixHash32(var AHash: Cardinal; AVal: Cardinal); inline;
begin
  AHash := (AHash xor AVal) * 16777619;
end;
{$POP}

{ THUDUpdater }

constructor THUDUpdater.Create;
begin
  inherited Create;
  FillChar(FBindings, SizeOf(THUDControlBindings), 0);
  FMinIntervalSec := 0.10; // Default 10 Hz HUD refresh
  FAccumSec := 0.10;
  FDirty := True;
  FLastQueueHash := 0;
  FLastCursorKey := High(Cardinal);
end;

procedure THUDUpdater.Configure(AHUDUpdateHz: Integer);
var
  Hz: Integer;
begin
  Hz := EnsureRange(AHUDUpdateHz, 2, 20);
  FMinIntervalSec := 1.0 / Single(Hz);
end;

procedure THUDUpdater.Bind(const ABindings: THUDControlBindings);
begin
  FBindings := ABindings;
  FLastQueueHash := 0;
  FLastCursorKey := High(Cardinal);
  FDirty := True;
end;

procedure THUDUpdater.Invalidate; inline;
begin
  FDirty := True;
end;

procedure THUDUpdater.ResetForMission;
begin
  FLastQueueHash := 0;
  FLastCursorKey := High(Cardinal);
  FDirty := True;

  if FBindings.lstCommandQueue <> nil then
    FBindings.lstCommandQueue.Items.Clear;
  if FBindings.lstEventLog <> nil then
    FBindings.lstEventLog.Items.Clear;
  if FBindings.memEventLog <> nil then
    FBindings.memEventLog.Lines.Clear;
end;

procedure THUDUpdater.SetLabelText(ALabel: TLabel; const AText: string;
  AColor: TColor); inline;
begin
  if ALabel = nil then
    Exit;
  if ALabel.Caption <> AText then
    ALabel.Caption := AText;
  if (AColor <> clNone) and (ALabel.Font.Color <> AColor) then
    ALabel.Font.Color := AColor;
end;

procedure THUDUpdater.SetProgressVal(ABar: TProgressBar; APercent: Single); inline;
var
  Val: Integer;
begin
  if ABar = nil then
    Exit;
  Val := EnsureRange(Round(APercent), ABar.Min, ABar.Max);
  if ABar.Position <> Val then
    ABar.Position := Val;
end;

procedure THUDUpdater.SetControlEnabled(ACtrl: TControl; AEnabled: Boolean); inline;
begin
  if (ACtrl <> nil) and (ACtrl.Enabled <> AEnabled) then
    ACtrl.Enabled := AEnabled;
end;

procedure THUDUpdater.SetControlCaption(ACtrl: TControl; const ACaption: string); inline;
begin
  if (ACtrl <> nil) and (ACtrl.Caption <> ACaption) then
    ACtrl.Caption := ACaption;
end;

function THUDUpdater.ComputeQueueHash(const ASnap: TSimSnapshot): Cardinal;
var
  I: Integer;
  H: Cardinal;
begin
  H := 2166136261;
  MixHash32(H, Cardinal(ASnap.CommandCount));
  for I := 0 to ASnap.CommandCount - 1 do
  begin
    MixHash32(H, Cardinal(ASnap.Commands[I].CmdId));
    MixHash32(H, Cardinal(Ord(ASnap.Commands[I].Status)));
    MixHash32(H, Cardinal(Round(ASnap.Commands[I].ProgressPct)));
    MixHash32(H, Cardinal(Round(ASnap.Commands[I].LatencyRemSec * 10.0)));
  end;
  Result := H;
end;

function THUDUpdater.RoverStateToStr(AState: TRoverState): string;
begin
  case AState of
    rsIdle:          Result := 'IDLE / STANDBY';
    rsMoving:        Result := 'DRIVING';
    rsDrilling:      Result := 'CORE DRILLING';
    rsScanning:      Result := 'SPECTROMETER SCAN';
    rsUploading:     Result := 'UPLINKING DATA';
    rsSheddingDust:  Result := 'DUST SHEDDING';
    rsRecalibrating: Result := 'RECALIBRATING';
    rsHibernating:   Result := 'THERMAL HIBERNATE';
    rsEmergencyHalt: Result := 'EMERGENCY HALT';
    rsFailed:        Result := 'SYSTEM OFFLINE';
  else
    Result := 'UNKNOWN';
  end;
end;

function THUDUpdater.WeatherToStr(AWeather: TWeatherState): string;
begin
  case AWeather of
    wsClear:     Result := 'CLEAR SKY';
    wsDusty:     Result := 'DUST HAZE';
    wsDustStorm: Result := 'DUST STORM';
  else
    Result := 'CLEAR';
  end;
end;

function THUDUpdater.ToolModeToStr(AMode: TCanvasToolMode): string;
begin
  case AMode of
    ctmPlotWaypoint: Result := 'TOOL: PLOT WAYPOINT [W]';
    ctmMeasure:      Result := 'TOOL: MEASURE ROUTE [M]';
  else
    Result := 'TOOL: SELECT / INSPECT';
  end;
end;

function THUDUpdater.BuildPrimaryAlertText(const ASnap: TSimSnapshot;
  out AColor: TColor): string;
begin
  AColor := HUD_CLR_GREEN;

  if ASnap.Outcome <> moInProgress then
  begin
    case ASnap.Outcome of
      moVictory:
        begin
          AColor := HUD_CLR_GREEN;
          Result := 'MISSION COMPLETE - ALL PRIMARY TELEMETRY UPLOADED';
        end;
    else
      begin
        AColor := HUD_CLR_RED;
        Result := 'MISSION TERMINATED - REVIEW SUMMARY REPORT';
      end;
    end;
    Exit;
  end;

  if afTempCrit in ASnap.Alerts then
  begin
    AColor := HUD_CLR_RED;
    Result := Format('CRITICAL THERMAL ALERT: CORE %.1f C!', [ASnap.Rover.CoreTempC]);
  end
  else if afRadBlackout in ASnap.Alerts then
  begin
    AColor := HUD_CLR_RED;
    Result := Format('RADIATION BLACKOUT: RF OFFLINE (%s)', [FormatDurationMMSS(ASnap.Env.RadEventRemSec)]);
  end
  else if afSteepSlope in ASnap.Alerts then
  begin
    AColor := HUD_CLR_RED;
    Result := Format('STEEP SLOPE WARNING: %.1f DEG (ROLLOVER RISK >= 32 DEG)', [ASnap.Rover.SlopeDeg]);
  end
  else if afActuatorJam in ASnap.Alerts then
  begin
    AColor := HUD_CLR_RED;
    Result := 'STEERING ACTUATOR JAMMED - EXECUTE RECALIBRATION';
  end
  else if afRadWarning in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := Format('SOLAR STORM WARNING (%s) - SWITCH TO SAFE MODE', [FormatDurationMMSS(ASnap.Env.RadEventRemSec)]);
  end
  else if afDustStorm in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := Format('DUST STORM ACTIVE (-75%% SOLAR, %s REM)', [FormatDurationMMSS(ASnap.Env.DustStormRemSec)]);
  end
  else if afLowBattery in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := Format('LOW BATTERY RESERVE: %.0f Wh', [ASnap.Rover.BatteryWh]);
  end
  else if afHighSlip in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := Format('HIGH WHEEL SLIP: %.0f%%', [ASnap.Rover.SlipPct]);
  end
  else if afTempWarn in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := Format('THERMAL BAND ADVISORY: CORE %.1f C', [ASnap.Rover.CoreTempC]);
  end
  else if afStorageFull in ASnap.Alerts then
  begin
    AColor := HUD_CLR_AMBER;
    Result := 'ONBOARD SCIENCE STORAGE FULL - UPLINK REQUIRED';
  end
  else
    Result := 'ALL ROVER SUBSYSTEMS NOMINAL';
end;

function THUDUpdater.FormatLogLine(const AEntry: TLogEntry): string;
begin
  Result := Format('[S%d %s] [%s] %s', [
    AEntry.Sol,
    FormatSolTime(AEntry.MissionHour),
    LogSeverityToStr(AEntry.Severity),
    string(AEntry.Message)
  ]);
end;

procedure THUDUpdater.AppendLogs(const ALogs: array of TLogEntry; ACount: Integer);
var
  I, Limit, Excess: Integer;
  Line: string;
begin
  if ACount <= 0 then
    Exit;

  Limit := ACount;
  if Limit > Length(ALogs) then
    Limit := Length(ALogs);

  if FBindings.lstEventLog <> nil then
  begin
    FBindings.lstEventLog.Items.BeginUpdate;
    try
      for I := 0 to Limit - 1 do
      begin
        Line := FormatLogLine(ALogs[I]);
        FBindings.lstEventLog.Items.Add(Line);
      end;
      Excess := FBindings.lstEventLog.Items.Count - MAX_LOG_LINES;
      while Excess > 0 do
      begin
        FBindings.lstEventLog.Items.Delete(0);
        Dec(Excess);
      end;
    finally
      FBindings.lstEventLog.Items.EndUpdate;
    end;
    if FBindings.lstEventLog.Items.Count > 0 then
      FBindings.lstEventLog.TopIndex := FBindings.lstEventLog.Items.Count - 1;
  end;

  if FBindings.memEventLog <> nil then
  begin
    FBindings.memEventLog.Lines.BeginUpdate;
    try
      for I := 0 to Limit - 1 do
        FBindings.memEventLog.Lines.Add(FormatLogLine(ALogs[I]));
      Excess := FBindings.memEventLog.Lines.Count - MAX_LOG_LINES;
      while Excess > 0 do
      begin
        FBindings.memEventLog.Lines.Delete(0);
        Dec(Excess);
      end;
    finally
      FBindings.memEventLog.Lines.EndUpdate;
    end;
    FBindings.memEventLog.SelStart := Length(FBindings.memEventLog.Text);
  end;
end;

procedure THUDUpdater.UpdateTopTelemetry(const ASnap: TSimSnapshot);
var
  BatPct, NetW: Single;
  Clr, AlertClr: TColor;
  CommTxt, AlertTxt: string;
begin
  SetLabelText(FBindings.lblMissionTitle, UpperCase(string(ASnap.ScenarioTitle)), HUD_CLR_TEXT);

  SetLabelText(
    FBindings.lblSolTime,
    Format('SOL %d/%d | %s', [ASnap.Env.CurrentSol, ASnap.Env.MaxSols, FormatSolTime(ASnap.Env.SolHour)]),
    HUD_CLR_CYAN
  );

  if ASnap.Env.Weather = wsDustStorm then
    Clr := HUD_CLR_RED
  else if ASnap.Env.Weather = wsDusty then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_TEXT;

 SetLabelText(
    FBindings.lblWeather,
    Format('%s | EXT %.0fC | SUN %.0fd', [
      WeatherToStr(ASnap.Env.Weather),
      ASnap.Env.SurfaceTempC,
      Max(0.0, ASnap.Env.SunElevationDeg)
    ]),
    Clr
  );

  // Battery state-of-charge
  if ASnap.Rover.BatteryMaxCapWh > 1.0 then
    BatPct := EnsureRange(Single((ASnap.Rover.BatteryWh / ASnap.Rover.BatteryMaxCapWh) * 100.0), 0.0, 100.0)
  else
    BatPct := 0.0;

  if BatPct < BATTERY_CRITICAL_PCT then
    Clr := HUD_CLR_RED
  else if BatPct < BATTERY_WARN_PCT then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_GREEN;

  SetLabelText(
    FBindings.lblBattery,
    Format('BAT: %.0f/%.0f Wh (%.0f%%)', [ASnap.Rover.BatteryWh, ASnap.Rover.BatteryMaxCapWh, BatPct]),
    Clr
  );
  SetProgressVal(FBindings.pbBattery, BatPct);

  // Solar input vs system load
  NetW := ASnap.Rover.SolarInputW - ASnap.Rover.SystemLoadW;
  if NetW >= 0.0 then
    Clr := HUD_CLR_GREEN
  else if NetW < -45.0 then
    Clr := HUD_CLR_RED
  else
    Clr := HUD_CLR_AMBER;

  SetLabelText(
    FBindings.lblSolarNet,
    Format('SOLAR %.0fW | LOAD %.0fW (%.0fW)', [ASnap.Rover.SolarInputW, ASnap.Rover.SystemLoadW, NetW]),
    Clr
  );

  // Core thermal status
  if (ASnap.Rover.CoreTempC < TEMP_DAMAGE_LOW_C) or (ASnap.Rover.CoreTempC > TEMP_DAMAGE_HIGH_C) then
    Clr := HUD_CLR_RED
  else if (ASnap.Rover.CoreTempC < TEMP_SAFE_MIN_C) or (ASnap.Rover.CoreTempC > TEMP_SAFE_MAX_C) then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_GREEN;

  SetLabelText(FBindings.lblCoreTemp, Format('CORE: %.1f C', [ASnap.Rover.CoreTempC]), Clr);

  // Orbiter relay & RF signal status
  if ASnap.Env.RadBlackoutActive then
  begin
    CommTxt := Format('COMM: RAD BLACKOUT (%s)', [FormatDurationMMSS(ASnap.Env.RadEventRemSec)]);
    Clr := HUD_CLR_RED;
  end
  else if ASnap.Comm.OrbiterWindowOpen then
  begin
    if ASnap.Comm.HasLineOfSight then
    begin
      CommTxt := Format('COMM: OPEN %.0fdBm (%s)', [
        ASnap.Comm.SignalDbm,
        FormatDurationMMSS(ASnap.Comm.WindowTimeRemSec)
      ]);
      Clr := HUD_CLR_CYAN;
    end
    else
    begin
      CommTxt := Format('COMM: LOS BLOCKED (%s)', [FormatDurationMMSS(ASnap.Comm.WindowTimeRemSec)]);
      Clr := HUD_CLR_AMBER;
    end;
  end
  else
  begin
    CommTxt := Format('COMM: NEXT PASS %s', [FormatDurationMMSS(ASnap.Comm.NextWindowInSec)]);
    Clr := HUD_CLR_MUTED;
  end;
  SetLabelText(FBindings.lblCommStatus, CommTxt, Clr);

  // Primary science objective progress & live score
  SetLabelText(
    FBindings.lblPrimaryProg,
    Format('PRIMARY: %d/%d (+%d BONUS)', [
      ASnap.Rover.PrimaryUploadedCount,
      ASnap.Rover.PrimaryTotalCount,
      ASnap.Rover.BonusUploadedCount
    ]),
    HUD_CLR_CYAN
  );

  SetLabelText(
    FBindings.lblLiveScore,
    Format('SCORE: %d (%s)', [ASnap.Score.TotalScore, MissionRankToStr(ASnap.Score.Rank)]),
    HUD_CLR_TEXT
  );

  // Alert banner strip
  AlertTxt := BuildPrimaryAlertText(ASnap, AlertClr);
  SetLabelText(FBindings.lblAlertStrip, AlertTxt, AlertClr);
end;

procedure THUDUpdater.UpdateRoverSubsystems(const ASnap: TSimSnapshot);
var
  Clr: TColor;
  MemPct: Single;
  HeaterStr: string;
begin
  if ASnap.Rover.State = rsFailed then
    Clr := HUD_CLR_RED
  else if ASnap.Rover.State in [rsDrilling, rsScanning, rsUploading, rsMoving] then
    Clr := HUD_CLR_CYAN
  else if ASnap.Rover.State = rsEmergencyHalt then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_TEXT;
  SetLabelText(FBindings.lblRoverState, 'STATUS: ' + RoverStateToStr(ASnap.Rover.State), Clr);

  SetLabelText(
    FBindings.lblRoverPos,
    Format('POS: X %.1fm, Y %.1fm | ELV %.1fm', [
      ASnap.Rover.Pos.X,
      ASnap.Rover.Pos.Y,
      ASnap.Rover.ElevationM
    ]),
    HUD_CLR_TEXT
  );

  if ASnap.Rover.SlipPct >= SLIP_WARN_PCT then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_TEXT;
  SetLabelText(
    FBindings.lblRoverMotion,
    Format('HDG %.0f deg | SPD %.2f m/s | SLIP %.0f%%', [
      ASnap.Rover.HeadingDeg,
      ASnap.Rover.ActualSpeedMps,
      ASnap.Rover.SlipPct
    ]),
    Clr
  );

  if ASnap.Rover.SlopeDeg >= SLOPE_HIGH_SLIP_DEG then
    Clr := HUD_CLR_RED
  else if ASnap.Rover.SlopeDeg >= SLOPE_SAFE_MAX_DEG then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_GREEN;
  SetLabelText(
    FBindings.lblRoverSlope,
    Format('SLOPE %.1f deg (P %.1f / R %.1f) | %s', [
      ASnap.Rover.SlopeDeg,
      ASnap.Rover.PitchDeg,
      ASnap.Rover.RollDeg,
      SurfaceTypeToStr(ASnap.Rover.Surface)
    ]),
    Clr
  );

  // Chassis & suspension integrity
  if ASnap.Rover.ChassisIntegrityPct < CHASSIS_DEGRADED_PCT then
    Clr := HUD_CLR_RED
  else if ASnap.Rover.ChassisIntegrityPct < 70.0 then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_GREEN;
  SetLabelText(FBindings.lblRoverIntegrity, Format('INTEGRITY: %.1f%%', [ASnap.Rover.ChassisIntegrityPct]), Clr);
  SetProgressVal(FBindings.pbIntegrity, ASnap.Rover.ChassisIntegrityPct);

  // Solar panel dust accumulation
  if ASnap.Rover.DustPct >= 45.0 then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_TEXT;
  SetLabelText(FBindings.lblRoverDust, Format('SOLAR DUST: %.1f%%', [ASnap.Rover.DustPct]), Clr);
  SetProgressVal(FBindings.pbDust, ASnap.Rover.DustPct);

  // Onboard science memory buffer
  if ASnap.Rover.MaxDataMB > 0.1 then
    MemPct := EnsureRange((ASnap.Rover.StoredDataMB / ASnap.Rover.MaxDataMB) * 100.0, 0.0, 100.0)
  else
    MemPct := 0.0;
  if MemPct >= 95.0 then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_CYAN;
  SetLabelText(
    FBindings.lblScienceMem,
    Format('SCIENCE MEM: %.0f / %.0f MB', [ASnap.Rover.StoredDataMB, ASnap.Rover.MaxDataMB]),
    Clr
  );
  SetProgressVal(FBindings.pbScienceMem, MemPct);

  // Subsystem states
  if ASnap.Rover.PowerMode = pmSafeMode then
    Clr := HUD_CLR_CYAN
  else if ASnap.Rover.PowerMode = pmThermalHibernate then
    Clr := HUD_CLR_AMBER
  else
    Clr := HUD_CLR_TEXT;
  SetLabelText(FBindings.lblPowerMode, 'MODE: ' + PowerModeToStr(ASnap.Rover.PowerMode), Clr);

  case ASnap.Rover.HeaterLevel of
    hlLevel1: begin HeaterStr := 'HEATER: LEVEL 1 (30W)'; Clr := HUD_CLR_AMBER; end;
    hlLevel2: begin HeaterStr := 'HEATER: LEVEL 2 (60W)'; Clr := HUD_CLR_RED; end;
  else
    begin HeaterStr := 'HEATER: OFF (0W)'; Clr := HUD_CLR_MUTED; end;
  end;
  SetLabelText(FBindings.lblHeaterState, HeaterStr, Clr);

  if ASnap.Rover.LidarEnabled then
    SetLabelText(FBindings.lblLidarState, 'LIDAR: ACTIVE (15W)', HUD_CLR_CYAN)
  else
    SetLabelText(FBindings.lblLidarState, 'LIDAR: STANDBY (0W)', HUD_CLR_MUTED);

  if ASnap.Rover.ActuatorJammed then
    SetLabelText(FBindings.lblActuatorState, 'STEERING: JAMMED!', HUD_CLR_RED)
  else
    SetLabelText(FBindings.lblActuatorState, 'STEERING: NOMINAL', HUD_CLR_GREEN);
end;

procedure THUDUpdater.UpdateControlsAndCursor(const ASnap: TSimSnapshot;
  AUIState: TUIStateMachine; AInput: TCanvasInputController;
  AFollowRover: Boolean);
var
  I, DraftCnt: Integer;
  IsActiveMission, CanOperate, NearUncollectedSite, CanUplink: Boolean;
  CurKey: Cardinal;
begin
  IsActiveMission := (ASnap.Outcome = moInProgress);
  CanOperate := IsActiveMission and (not (ASnap.Rover.PowerMode in [pmThermalHibernate, pmSafeMode]));

  // Playback speed badge & Pause/Resume button caption
  if ASnap.Env.IsPaused or (ASnap.Env.TimeWarp <= 0) then
  begin
    SetLabelText(FBindings.lblTimeWarp, 'TIME: PAUSED (0x)', HUD_CLR_AMBER);
    SetControlCaption(FBindings.btnPauseResume, 'RESUME [SPACE]');
  end
  else
  begin
    SetLabelText(FBindings.lblTimeWarp, Format('TIME: %dx WARP', [ASnap.Env.TimeWarp]), HUD_CLR_GREEN);
    SetControlCaption(FBindings.btnPauseResume, 'PAUSE [SPACE]');
  end;

  // Tool mode & camera follow toggle labels
  if AUIState <> nil then
  begin
    SetLabelText(FBindings.lblToolMode, ToolModeToStr(AUIState.ToolMode), HUD_CLR_CYAN);
    if AUIState.ToolMode = ctmPlotWaypoint then
      SetControlCaption(FBindings.btnWaypointMode, 'EXIT WAYPOINT [ESC]')
    else
      SetControlCaption(FBindings.btnWaypointMode, 'PLOT WAYPOINT [W]');
  end;

  if AFollowRover then
    SetControlCaption(FBindings.btnFollowRover, 'FOLLOW ROVER: ON [F]')
  else
    SetControlCaption(FBindings.btnFollowRover, 'FOLLOW ROVER: OFF [F]');

  // Live cursor world coordinates readout (dirty-checked by rounded meter coords)
  if (AInput <> nil) and AInput.HasHoverWorld then
  begin
    CurKey := (Cardinal(Round(AInput.HoverWorldPos.X)) shl 16) or
               Cardinal(Round(AInput.HoverWorldPos.Y));
    if CurKey <> FLastCursorKey then
    begin
      FLastCursorKey := CurKey;
      SetLabelText(
        FBindings.lblCursorCoords,
        Format('CURSOR: X %.0fm, Y %.0fm', [AInput.HoverWorldPos.X, AInput.HoverWorldPos.Y]),
        HUD_CLR_TEXT
      );
    end;
  end
  else if FLastCursorKey <> 0 then
  begin
    FLastCursorKey := 0;
    SetLabelText(FBindings.lblCursorCoords, 'CURSOR: --', HUD_CLR_MUTED);
  end;

  // Count staged draft waypoints
  DraftCnt := 0;
  for I := 0 to ASnap.CommandCount - 1 do
    if ASnap.Commands[I].Status = csDraft then
      Inc(DraftCnt);

  SetControlEnabled(FBindings.btnTransmitDrafts, IsActiveMission and (DraftCnt > 0));
  SetControlEnabled(FBindings.btnClearDrafts, IsActiveMission and (DraftCnt > 0));

  // Contextual subsystem action button enablement
  NearUncollectedSite := False;
  for I := 0 to ASnap.SiteCount - 1 do
  begin
    if (not ASnap.Sites[I].IsCollected) and
       (Vec2fDist(ASnap.Rover.Pos, ASnap.Sites[I].Pos) <= SITE_INTERACT_RADIUS_M) then
    begin
      NearUncollectedSite := True;
      Break;
    end;
  end;

  CanUplink := CanOperate and
               (ASnap.Rover.StoredDataMB > 0.1) and
               ASnap.Comm.OrbiterWindowOpen and
               ASnap.Comm.HasLineOfSight and
               (not ASnap.Env.RadBlackoutActive);

  SetControlEnabled(FBindings.btnCoreDrill, CanOperate and NearUncollectedSite and (ASnap.Rover.SlopeDeg <= SLOPE_MAX_DRILL_DEG));
  SetControlEnabled(FBindings.btnSpecScan, CanOperate and NearUncollectedSite);
  SetControlEnabled(FBindings.btnUplinkData, CanUplink);
  SetControlEnabled(FBindings.btnShedDust, IsActiveMission and (ASnap.Rover.DustPct > 1.0) and (ASnap.Rover.BatteryWh >= DUST_SHED_ENERGY_WH));
  SetControlEnabled(FBindings.btnRecalibrate, IsActiveMission and ASnap.Rover.ActuatorJammed);
end;

procedure THUDUpdater.UpdateInspectorPanel(const ASnap: TSimSnapshot;
  AUIState: TUIStateMachine);
var
  Insp: TInspectorData;
  SlopeClr, ExpClr: TColor;
  ShadowStr, LosStr: string;
begin
  if AUIState = nil then
    Exit;

  // If user is actively hovering in Waypoint/Measure mode, display live segment preview
  if (AUIState.ToolMode in [ctmPlotWaypoint, ctmMeasure]) and (AUIState.HoverDistM > 0.5) then
  begin
    SetLabelText(FBindings.lblInspTitle, 'ROUTE LEG PREVIEW', HUD_CLR_CYAN);
    SetLabelText(
      FBindings.lblInspRouteCost,
      Format('LEG: %.0fm | TIME %s | EST %.1f Wh | PEAK %.1f deg', [
        AUIState.HoverDistM,
        FormatDurationMMSS(AUIState.HoverEstTimeSec),
        AUIState.HoverEstEnergyWh,
        AUIState.HoverMaxSlopeDeg
      ]),
      HUD_CLR_AMBER
    );
    Exit;
  end;

  Insp := AUIState.Inspector;
  if Insp.SelectionType = selNone then
  begin
    SetLabelText(FBindings.lblInspTitle, 'NO TARGET SELECTED', HUD_CLR_MUTED);
    SetLabelText(FBindings.lblInspCoords, 'Click map entity or terrain cell', HUD_CLR_MUTED);
    SetLabelText(FBindings.lblInspTerrain, 'ELEV: -- | SLOPE: -- | SOIL: --', HUD_CLR_MUTED);
    SetLabelText(FBindings.lblInspExposure, 'SOLAR: -- | ORBITER LOS: --', HUD_CLR_MUTED);
    SetLabelText(FBindings.lblInspScience, 'SCIENCE: --', HUD_CLR_MUTED);
    SetLabelText(FBindings.lblInspRouteCost, 'ROUTE EST: --', HUD_CLR_MUTED);
    Exit;
  end;

  SetLabelText(FBindings.lblInspTitle, UpperCase(string(Insp.Title)), HUD_CLR_CYAN);
  SetLabelText(
    FBindings.lblInspCoords,
    Format('COORD: X %.1fm, Y %.1fm (dZ %.1fm)', [
      Insp.WorldPos.X,
      Insp.WorldPos.Y,
      Insp.RelElevationM
    ]),
    HUD_CLR_TEXT
  );

  if Insp.SlopeDeg >= SLOPE_ROLLOVER_DEG then
    SlopeClr := HUD_CLR_RED
  else if Insp.SlopeDeg >= SLOPE_HIGH_SLIP_DEG then
    SlopeClr := HUD_CLR_AMBER
  else
    SlopeClr := HUD_CLR_TEXT;

  SetLabelText(
    FBindings.lblInspTerrain,
    Format('ELV %.1fm | SLP %.1f deg | %s', [
      Insp.ElevationM,
      Insp.SlopeDeg,
      SurfaceTypeToStr(Insp.Surface)
    ]),
    SlopeClr
  );

  if Insp.InShadow then
    ShadowStr := 'IN SHADOW'
  else
    ShadowStr := 'SUNLIT';

  if Insp.HasLOS then
  begin
    LosStr := 'LOS CLEAR';
    ExpClr := HUD_CLR_GREEN;
  end
  else
  begin
    LosStr := 'LOS BLOCKED';
    ExpClr := HUD_CLR_AMBER;
  end;

  SetLabelText(FBindings.lblInspExposure, ShadowStr + ' | ' + LosStr, ExpClr);
  SetLabelText(FBindings.lblInspScience, string(Insp.ScienceLabel), HUD_CLR_TEXT);

  if Insp.SelectionType = selRover then
    SetLabelText(FBindings.lblInspRouteCost, 'ACTIVE ROVER UNIT', HUD_CLR_CYAN)
  else
    SetLabelText(
      FBindings.lblInspRouteCost,
      Format('EST TRAVEL: %s | %.1f Wh', [
        FormatDurationMMSS(Insp.EstTimeSec),
        Insp.EstEnergyWh
      ]),
      HUD_CLR_TEXT
    );

  AUIState.InspectorDirty := False;
end;

procedure THUDUpdater.UpdateCommandQueueList(const ASnap: TSimSnapshot);
var
  NewHash: Cardinal;
  I, DraftCnt, ActiveCnt, SavedTop, SavedSel: Integer;
  Cmd: TRoverCommand;
  RowText: string;
begin
  NewHash := ComputeQueueHash(ASnap);
  if NewHash = FLastQueueHash then
    Exit;
  FLastQueueHash := NewHash;

  DraftCnt := 0;
  ActiveCnt := 0;
  for I := 0 to ASnap.CommandCount - 1 do
  begin
    if ASnap.Commands[I].Status = csDraft then
      Inc(DraftCnt)
    else if ASnap.Commands[I].Status in [csInTransit, csQueued, csExecuting] then
      Inc(ActiveCnt);
  end;

  SetLabelText(
    FBindings.lblQueueSummary,
    Format('QUEUE: %d ACTIVE | %d DRAFT (LAT %.1fs)', [ActiveCnt, DraftCnt, ASnap.Comm.LatencySec]),
    HUD_CLR_TEXT
  );

  if FBindings.lstCommandQueue = nil then
    Exit;

  SavedTop := FBindings.lstCommandQueue.TopIndex;
  SavedSel := FBindings.lstCommandQueue.ItemIndex;

  FBindings.lstCommandQueue.Items.BeginUpdate;
  try
    FBindings.lstCommandQueue.Items.Clear;
    for I := 0 to ASnap.CommandCount - 1 do
    begin
      Cmd := ASnap.Commands[I];
      case Cmd.Status of
        csExecuting:
          RowText := Format('#%d [EXEC %.0f%%] %s', [Cmd.CmdId, Cmd.ProgressPct, string(Cmd.Description)]);
        csInTransit:
          RowText := Format('#%d [TX %.1fs] %s', [Cmd.CmdId, Cmd.LatencyRemSec, string(Cmd.Description)]);
        csQueued:
          RowText := Format('#%d [QUEUED] %s', [Cmd.CmdId, string(Cmd.Description)]);
        csDraft:
          RowText := Format('#%d [DRAFT] %s', [Cmd.CmdId, string(Cmd.Description)]);
        csCompleted:
          RowText := Format('#%d [DONE] %s', [Cmd.CmdId, string(Cmd.Description)]);
        csFailed:
          RowText := Format('#%d [FAIL] %s', [Cmd.CmdId, string(Cmd.Description)]);
      else
        RowText := Format('#%d [CNCL] %s', [Cmd.CmdId, string(Cmd.Description)]);
      end;
      FBindings.lstCommandQueue.Items.Add(RowText);
    end;
  finally
    FBindings.lstCommandQueue.Items.EndUpdate;
  end;

  if (SavedSel >= 0) and (SavedSel < FBindings.lstCommandQueue.Items.Count) then
    FBindings.lstCommandQueue.ItemIndex := SavedSel;
  if (SavedTop >= 0) and (SavedTop < FBindings.lstCommandQueue.Items.Count) then
    FBindings.lstCommandQueue.TopIndex := SavedTop;
end;

function THUDUpdater.UpdateFromSnapshot(const ASnap: TSimSnapshot;
  AUIState: TUIStateMachine; AInput: TCanvasInputController;
  AFollowRover: Boolean; ARealDtSec: Single; AForce: Boolean): Boolean;
begin
  Result := False;

  if ARealDtSec > 0.0 then
    FAccumSec := FAccumSec + ARealDtSec;

  if (not AForce) and (not FDirty) and (FAccumSec < FMinIntervalSec) then
    Exit;

  UpdateTopTelemetry(ASnap);
  UpdateRoverSubsystems(ASnap);
  UpdateControlsAndCursor(ASnap, AUIState, AInput, AFollowRover);
  UpdateInspectorPanel(ASnap, AUIState);
  UpdateCommandQueueList(ASnap);

  FAccumSec := 0.0;
  FDirty := False;
  Result := True;
end;

end.
