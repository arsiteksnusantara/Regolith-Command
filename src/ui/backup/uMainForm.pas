unit uMainForm;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, Types, Math, Forms, Controls, Graphics, Dialogs, StdCtrls,
  ComCtrls, ExtCtrls, UnitAbout, LCLType, Menus, BGRACustomDrawn,
  BCDefaultThemeManager, TwLazUI.Button, TwLazUI.ComboBox,
  uAppConsts, uAppTypes, uHighResTimer, uSimSnapshot, uConfigManager,
  uDatabaseManager, uAudioManager, uSimEngine, uSimThread, uViewportCamera,
  uMapRenderer, uTelemetryGraph, uUIStateMachine, uCanvasInput, uHUDUpdater;

type
  { TMainForm }
  TMainForm = class(TForm)
    btnCoreDrill: TTwLazUIButton;
    btnEmergencyHalt: TTwLazUIButton;
    btnFollowRover: TTwLazUIButton;
    btnClearQueue: TTwLazUIButton;
    btnGraphBattery: TButton;
    btnGraphCombined: TButton;
    btnGraphSlope: TButton;
    btnGraphThermal: TButton;
    btnCenterRover: TTwLazUIButton;
    btnPauseResume: TButton;
    btnRecalibrate: TTwLazUIButton;
    btnShedDust: TTwLazUIButton;
    btnSpecScan: TTwLazUIButton;
    btnUplinkData: TTwLazUIButton;
    btnUplinkDraft: TTwLazUIButton;
    btnMenuUpgrades: TTwLazUIButton;
    btnExitApp: TTwLazUIButton;
    btnMenuSaveLoad: TTwLazUIButton;
    btnContinueAutosave: TTwLazUIButton;
    btnSummaryNextSector: TTwLazUIButton;
    btnSummaryMenu: TTwLazUIButton;
    btnClearDrafts: TTwLazUIButton;
    btnMainMenu: TButton;
    btnOpenBriefing: TButton;
    btnOpenSaveLoad: TButton;
    btnOpenUpgrades: TButton;
    btnMeasureMode: TTwLazUIButton;
    btnWarp1x: TButton;
    btnWarp20x: TButton;
    btnWarp5x: TButton;
    btnWarp60x: TButton;
    chkLayerContours: TCheckBox;
    chkLayerLOS: TCheckBox;
    chkLayerShadows: TCheckBox;
    chkLayerSlope: TCheckBox;
    chkLayerTracks: TCheckBox;
    chkLidarToggle: TCheckBox;
    cmbHeaterLevel: TComboBox;
    cmbPowerMode: TComboBox;
    Label1: TLabel;
    Label2: TLabel;
    Label3: TLabel;
    Label4: TLabel;
    Label5: TLabel;
    Label6: TLabel;
    Label7: TLabel;
    lblActuatorState: TLabel;
    lblAlertStrip: TLabel;
    lblBattery: TLabel;
    lblCommStatus: TLabel;
    lblCoreTemp: TLabel;
    lblCursorCoords: TLabel;
    lblDirectorStats: TLabel;
    lblHdrActions: TLabel;
    lblHdrInspector: TLabel;
    lblHdrKinematics: TLabel;
    lblHdrSubsystems: TLabel;
    lblHeaterState: TLabel;
    lblInspCoords: TLabel;
    lblInspExposure: TLabel;
    lblInspRouteCost: TLabel;
    lblInspScience: TLabel;
    lblInspTerrain: TLabel;
    lblInspTitle: TLabel;
    lblLidarState: TLabel;
    lblLiveScore: TLabel;
    lblLoadingDetail: TLabel;
    lblLoadingTitle: TLabel;
    lblMenuHeader: TLabel;
    lblMissionTitle: TLabel;
    lblPowerMode: TLabel;
    lblPrimaryProg: TLabel;
    lblQueueSummary: TLabel;
    lblRoverDust: TLabel;
    lblRoverIntegrity: TLabel;
    lblRoverMotion: TLabel;
    lblRoverPos: TLabel;
    lblRoverSlope: TLabel;
    lblRoverState: TLabel;
    lblScenarioDesc: TLabel;
    lblScienceMem: TLabel;
    lblSolarNet: TLabel;
    lblSolTime: TLabel;
    lblSummaryBreakdown: TLabel;
    lblSummaryOutcome: TLabel;
    lblSummaryRank: TLabel;
    lblSummaryResearchPts: TLabel;
    lblTargetSpeed: TLabel;
    lblTimeWarp: TLabel;
    lblToolMode: TLabel;
    lblWeather: TLabel;
    lstCommandQueue: TListBox;
    lstEventLog: TListBox;
    lstScenarios: TListBox;
    MainMenu1: TMainMenu;
    MenuItem1: TMenuItem;
    MenuItem2: TMenuItem;
    MenuItem3: TMenuItem;
    mnAbout: TMenuItem;
    mnHelp: TMenuItem;
    mnTerminate: TMenuItem;
    Panel1: TPanel;
    Panel2: TPanel;
    pbBattery: TProgressBar;
    pbDust: TProgressBar;
    pbIntegrity: TProgressBar;
    pbLoading: TProgressBar;
    pbMapViewport: TPaintBox;
    pbScienceMem: TProgressBar;
    pbTelemetryGraph: TPaintBox;
    pnlAlertStrip: TPanel;
    pnlBottomBar: TPanel;
    pnlControlStrip: TPanel;
    pnlFieldActionsCard: TPanel;
    pnlGraphCard: TPanel;
    pnlInspectorCard: TPanel;
    pnlLeftDock: TPanel;
    pnlLoadingOverlay: TPanel;
    pnlMainMenuOverlay: TPanel;
    pnlQueueCard: TPanel;
    pnlRightDock: TPanel;
    pnlRoverHealthCard: TPanel;
    pnlSubsystemsCard: TPanel;
    pnlSummaryOverlay: TPanel;
    pnlTopBar: TPanel;
    pnlViewportHost: TPanel;
    Separator1: TMenuItem;
    tbTargetSpeed: TTrackBar;
    tmrRenderLoop: TTimer;
    btnSummaryRetry: TTwLazUIButton;
    btnLaunchMission: TTwLazUIButton;
    btnUndoDraft: TTwLazUIButton;
    btnWaypointMode: TTwLazUIButton;

    procedure btnCenterRoverClick(Sender: TObject);
    procedure btnClearDraftsClick(Sender: TObject);
    procedure btnClearQueueClick(Sender: TObject);
    procedure btnContinueAutosaveClick(Sender: TObject);
    procedure btnCoreDrillClick(Sender: TObject);
    procedure btnEmergencyHaltClick(Sender: TObject);
    procedure btnExitAppClick(Sender: TObject);
    procedure btnFollowRoverClick(Sender: TObject);
    procedure btnGraphBatteryClick(Sender: TObject);
    procedure btnGraphCombinedClick(Sender: TObject);
    procedure btnGraphSlopeClick(Sender: TObject);
    procedure btnGraphThermalClick(Sender: TObject);
    procedure btnLaunchMissionClick(Sender: TObject);
    procedure btnMainMenuClick(Sender: TObject);
    procedure btnMeasureModeClick(Sender: TObject);
    procedure btnOpenBriefingClick(Sender: TObject);
    procedure btnOpenSaveLoadClick(Sender: TObject);
    procedure btnOpenUpgradesClick(Sender: TObject);
    procedure btnPauseResumeClick(Sender: TObject);
    procedure btnRecalibrateClick(Sender: TObject);
    procedure btnShedDustClick(Sender: TObject);
    procedure btnSpecScanClick(Sender: TObject);
    procedure btnSummaryMenuClick(Sender: TObject);
    procedure btnSummaryNextSectorClick(Sender: TObject);
    procedure btnSummaryRetryClick(Sender: TObject);
    procedure cClickUplinkDraft(Sender: TObject);
    procedure btnUndoDraftClick(Sender: TObject);
    procedure btnUplinkDataClick(Sender: TObject);
    procedure btnWarp1xClick(Sender: TObject);
    procedure btnWarp20xClick(Sender: TObject);
    procedure btnWarp5xClick(Sender: TObject);
    procedure btnWarp60xClick(Sender: TObject);
    procedure btnWaypointModeClick(Sender: TObject);
    procedure chkLayerContoursChange(Sender: TObject);
    procedure chkLayerLOSChange(Sender: TObject);
    procedure chkLayerShadowsChange(Sender: TObject);
    procedure chkLayerSlopeChange(Sender: TObject);
    procedure chkLayerTracksChange(Sender: TObject);
    procedure chkLidarToggleChange(Sender: TObject);
    procedure cmbHeaterLevelChange(Sender: TObject);
    procedure cmbPowerModeChange(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure FormCreate(Sender: TObject);
    procedure FormDeactivate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure lstScenariosSelectionChange(Sender: TObject; User: Boolean);
    procedure mnAboutClick( Sender: TObject) ;
    procedure pbMapViewportDblClick(Sender: TObject);
    procedure pbMapViewportMouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure pbMapViewportMouseLeave(Sender: TObject);
    procedure pbMapViewportMouseMove(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure pbMapViewportMouseUp(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure pbMapViewportMouseWheel(Sender: TObject; Shift: TShiftState;
      WheelDelta: Integer; MousePos: TPoint; var Handled: Boolean);
    procedure pbMapViewportPaint(Sender: TObject);
    procedure pbMapViewportResize(Sender: TObject);
    procedure pbTelemetryGraphPaint(Sender: TObject);
    procedure pbTelemetryGraphResize(Sender: TObject);
    procedure tbTargetSpeedChange(Sender: TObject);
    procedure tmrRenderLoopTimer(Sender: TObject);
  private
    // Core decoupled subsystems
    FConfig: TConfigManager;
    FDatabase: TDatabaseManager;
    FAudio: TAudioManager;
    FEngine: TSimEngine;
    FSimThread: TSimThread;
    FCamera: TViewportCamera;
    FRenderer: TMapRenderer;
    FGraph: TTelemetryGraph;
    FUIState: TUIStateMachine;
    FInput: TCanvasInputController;
    FHUD: THUDUpdater;

    FFrameTimer: THighResTimer;
    FLastMissionGen: Cardinal;
    FLoadingPulse: Integer;
    FInspectorRefreshAccum: Single;

    // Campaign & persistence cache
    FProfile: TDirectorProfile;
    FUpgrades: array[0..MAX_UPGRADES_CATALOG - 1] of TUpgradeItem;
    FUpgradeCount: Integer;
    FMissionRecords: TMissionRecordArray;
    FMissionResultRecorded: Boolean;
    FLastEarnedRP: Integer;

    // Pending save-slot restoration payload applied once async terrain load completes
    FHasPendingRestore: Boolean;
    FPendingRestoreSlotId: Integer;
    FPendingRestoreJson: string;

    // Pre-allocated zero-allocation frame drain buffers
    FTrackDrainBuf: array[0..255] of TWheelTrackStamp;
    FLogDrainBuf: array[0..63] of TLogEntry;
    FMissionLogRing: array[0..MAX_LOG_LINES - 1] of TLogEntry;
    FMissionLogCount: Integer;

    FSyncingUI: Boolean;

    procedure BindHUDControls;
    procedure ApplySettingsToForm;
    procedure SyncLayerCheckboxes;
    procedure SyncSubsystemSelectors(const ASnap: TSimSnapshot);
    procedure CenterOverlaysInViewport;

    procedure ReloadCampaignData;
    procedure RefreshMainMenuManifest;
    function IsScenarioUnlocked(const AScenarioId: string): Boolean;
    function FindMissionRecord(const AScenarioId: string; out ARec: TMissionRecord): Boolean;

    procedure StartScenarioMission(const AScenario: TScenarioConfig;
      AStartPaused: Boolean = False; AFromSaveSlotId: Integer = 0;
      const ARestoreJson: string = '');
    procedure CompleteAsyncMissionLoad;
    procedure RecordMissionLogHistory(const ALogs: array of TLogEntry; ACount: Integer);
    procedure SaveCurrentMissionSlot(const ASlotName: string; AIsAutosave: Boolean;
      AExistingSlotId: Integer = 0);
    procedure HandleTerminalOutcome(const ASnap: TSimSnapshot);

    // Event callbacks wired to TUIStateMachine and TCanvasInputController
    procedure OnUIStateChanged(AOldState, ANewState: TAppUIState);
    procedure OnInputQueueMutated;
    procedure OnInputCameraChanged;
    procedure OnInputLayersChanged;
    procedure OnInputPlaybackChanged;

    // Built-in dark-themed tactical modal dialogs (Briefing, Upgrades, Save/Load)
    procedure ShowBriefingModal;
    procedure ShowUpgradesModal;
    procedure ShowSaveLoadModal;
    procedure ApplyUpgradesToLiveMission;

    function GetActiveSnapshot: PSimSnapshot; inline;
    procedure PlayClickSFX; inline;
  public
  end;

var
  MainForm: TMainForm;

implementation

{$R *.lfm}

const
  INSPECTOR_REFRESH_SEC = 0.25; // 4 Hz dynamic refresh for currently selected inspector item

{ TMainForm }

procedure TMainForm.FormCreate(Sender: TObject);
var
  DefaultScen: TScenarioConfig;
  EffectiveSpecs: TRoverSpecs;
begin
  FSyncingUI := False;
  FLastMissionGen := 0;
  FLoadingPulse := 0;
  FInspectorRefreshAccum := 0.0;
  FMissionResultRecorded := False;
  FLastEarnedRP := 0;
  FHasPendingRestore := False;
  FPendingRestoreSlotId := 0;
  FPendingRestoreJson := '';
  FMissionLogCount := 0;
  FUpgradeCount := 0;

  // 1. Instantiate core persistence, audio, simulation, render, and UI subsystems
  FConfig := TConfigManager.Create;
  FConfig.LoadAll;

  FDatabase := TDatabaseManager.Create;
  FDatabase.Initialize(FConfig);

  FAudio := TAudioManager.Create;
  FAudio.Initialize(FConfig, Handle);

  FEngine := TSimEngine.Create;
  FEngine.Configure(
    FConfig.Settings.FixedTimestepSec,
    FConfig.Settings.MaxSubstepsPerTick,
    FConfig.Settings.MaxDustParticles
  );
  FSimThread := TSimThread.Create(FEngine);

  FCamera := TViewportCamera.Create;
  FCamera.Configure(
    FConfig.Settings.PanDragThresholdPx,
    FConfig.Settings.DefaultZoomIndex,
    FConfig.Settings.MapCacheSize
  );

  FRenderer := TMapRenderer.Create;
  FRenderer.Configure(
    FConfig.Settings.ShadowAngleStepDeg,
    FConfig.Settings.AntialiasVectors
  );
  FRenderer.SetLayers(FConfig.Settings.DefaultLayers);

  FGraph := TTelemetryGraph.Create;
  FGraph.Configure(
    FConfig.Settings.TelemetryGraphHz,
    FConfig.Settings.AntialiasVectors
  );

  FUIState := TUIStateMachine.Create;
  FUIState.Configure(FConfig.Settings.TrackbarDebounceMs);
  FUIState.OnStateChanged := @OnUIStateChanged;

  FInput := TCanvasInputController.Create;
  FInput.Bind(pbMapViewport, FEngine, FCamera, FRenderer, FUIState, FAudio);
  FInput.TargetSpeedMps := tbTargetSpeed.Position * 0.01;
  FInput.OnQueueMutated := @OnInputQueueMutated;
  FInput.OnCameraChanged := @OnInputCameraChanged;
  FInput.OnLayersChanged := @OnInputLayersChanged;
  FInput.OnPlaybackChanged := @OnInputPlaybackChanged;

  FHUD := THUDUpdater.Create;
  FHUD.Configure(FConfig.Settings.HUDUpdateHz);
  BindHUDControls;

  // 2. Apply display geometry, layer checkboxes, and load persistent campaign profile
  ApplySettingsToForm;
  SyncLayerCheckboxes;
  ReloadCampaignData;
  RefreshMainMenuManifest;

  // Sync viewport & graph backing buffers to initial control dimensions
  FCamera.SetViewportSize(pbMapViewport.Width, pbMapViewport.Height);
  FGraph.SetSize(pbTelemetryGraph.Width, pbTelemetryGraph.Height);
  CenterOverlaysInViewport;

  // 3. Transition into Main Menu overlay and start 60 FPS frame timer
  FUIState.TransitionTo(uisMainMenu);
  OnUIStateChanged(uisMainMenu, uisMainMenu);

  // Pre-warm default scenario specs reference if needed
  if FConfig.FindScenarioById(FConfig.Settings.DefaultScenarioId, DefaultScen) then
  begin
    EffectiveSpecs := FConfig.BuildEffectiveRoverSpecs(FUpgrades);
    if EffectiveSpecs.BatteryCapacityWh > 0.0 then
      lblTargetSpeed.Caption := Format('SPEED: %.2f m/s', [tbTargetSpeed.Position * 0.01]);
  end;

  FFrameTimer.Start;
  tmrRenderLoop.Interval := EnsureRange(Round(1000.0 / Max(30, FConfig.Settings.TargetFPS)), 8, 33);
  tmrRenderLoop.Enabled := True;
end;

procedure TMainForm.FormDestroy(Sender: TObject);
var
  CfgSettings: TAppSettings;
begin
  tmrRenderLoop.Enabled := False;

  // Persist user window & layer preferences to %LOCALAPPDATA% before teardown
  if FConfig <> nil then
  begin
    CfgSettings := FConfig.Settings;
    CfgSettings.Maximized := (WindowState = wsMaximized);
    if WindowState = wsNormal then
    begin
      CfgSettings.WindowWidth := Width;
      CfgSettings.WindowHeight := Height;
    end;
    if FRenderer <> nil then
      CfgSettings.DefaultLayers := FRenderer.Layers;
    if FCamera <> nil then
      CfgSettings.DefaultZoomIndex := FCamera.ZoomIndex;
    FConfig.Settings := CfgSettings;
    FConfig.SaveUserSettings;
  end;

  // Stop simulation threads cleanly prior to freeing shared objects
  if FSimThread <> nil then
    FSimThread.StopLoop;
  if FEngine <> nil then
    FEngine.StopSimulation;

  if FAudio <> nil then
    FAudio.Shutdown;
  if FDatabase <> nil then
    FDatabase.Close;

  FreeAndNil(FHUD);
  FreeAndNil(FInput);
  FreeAndNil(FUIState);
  FreeAndNil(FGraph);
  FreeAndNil(FRenderer);
  FreeAndNil(FCamera);
  FreeAndNil(FSimThread);
  FreeAndNil(FEngine);
  FreeAndNil(FAudio);
  FreeAndNil(FDatabase);
  FreeAndNil(FConfig);
end;

procedure TMainForm.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
var
  Snap: PSimSnapshot;
begin
  CanClose := True;
  // Automatically write a recovery autosave checkpoint when closing mid-mission
  if (FEngine <> nil) and FEngine.MissionLoaded and (FDatabase <> nil) and FDatabase.IsOpen then
  begin
    Snap := GetActiveSnapshot;
    if (Snap <> nil) and (Snap^.Outcome = moInProgress) then
      SaveCurrentMissionSlot('Autosave (Exit)', True);
  end;
end;

procedure TMainForm.FormDeactivate(Sender: TObject);
begin
  if FInput <> nil then
    FInput.ResetInputState;
end;

procedure TMainForm.BindHUDControls;
var
  B: THUDControlBindings;
begin
  FillChar(B, SizeOf(THUDControlBindings), 0);

  B.lblMissionTitle   := lblMissionTitle;
  B.lblSolTime        := lblSolTime;
  B.lblWeather        := lblWeather;
  B.lblBattery        := lblBattery;
  B.pbBattery         := pbBattery;
  B.lblSolarNet       := lblSolarNet;
  B.lblCoreTemp       := lblCoreTemp;
  B.lblCommStatus     := lblCommStatus;
  B.lblPrimaryProg    := lblPrimaryProg;
  B.lblLiveScore      := lblLiveScore;
  B.pnlAlertStrip     := pnlAlertStrip;
  B.lblAlertStrip     := lblAlertStrip;

  B.lblRoverState     := lblRoverState;
  B.lblRoverPos       := lblRoverPos;
  B.lblRoverMotion    := lblRoverMotion;
  B.lblRoverSlope     := lblRoverSlope;
  B.lblRoverIntegrity := lblRoverIntegrity;
  B.pbIntegrity       := pbIntegrity;
  B.lblRoverDust      := lblRoverDust;
  B.pbDust            := pbDust;
  B.lblScienceMem     := lblScienceMem;
  B.pbScienceMem      := pbScienceMem;

  B.lblPowerMode      := lblPowerMode;
  B.lblHeaterState    := lblHeaterState;
  B.lblLidarState     := lblLidarState;
  B.lblActuatorState  := lblActuatorState;

  B.lblTimeWarp       := lblTimeWarp;
  B.lblToolMode       := lblToolMode;
  B.lblCursorCoords   := lblCursorCoords;
  B.btnPauseResume    := btnPauseResume;
  B.btnWaypointMode   := btnWaypointMode;
  B.btnFollowRover    := btnFollowRover;

  B.btnTransmitDrafts := btnUplinkDraft;
  B.btnClearDrafts    := btnClearDrafts;
  B.btnRecalibrate    := btnRecalibrate;
  B.btnShedDust       := btnShedDust;
  B.btnUplinkData     := btnUplinkData;
  B.btnCoreDrill      := btnCoreDrill;
  B.btnSpecScan       := btnSpecScan;

  B.lblInspTitle      := lblInspTitle;
  B.lblInspCoords     := lblInspCoords;
  B.lblInspTerrain    := lblInspTerrain;
  B.lblInspExposure   := lblInspExposure;
  B.lblInspScience    := lblInspScience;
  B.lblInspRouteCost  := lblInspRouteCost;

  B.lblQueueSummary   := lblQueueSummary;
  B.lstCommandQueue   := lstCommandQueue;
  B.lstEventLog       := lstEventLog;
  B.memEventLog       := nil;

  FHUD.Bind(B);
end;

procedure TMainForm.ApplySettingsToForm;
begin
  if FConfig.Settings.Maximized then
    WindowState := wsMaximized
  else
  begin
    WindowState := wsNormal;
    Width := FConfig.Settings.WindowWidth;
    Height := FConfig.Settings.WindowHeight;
  end;
end;

procedure TMainForm.SyncLayerCheckboxes;
begin
  FSyncingUI := True;
  try
    chkLayerContours.Checked := mlContours in FRenderer.Layers;
    chkLayerSlope.Checked    := mlSlopeHeatmap in FRenderer.Layers;
    chkLayerShadows.Checked  := mlSunShadows in FRenderer.Layers;
    chkLayerLOS.Checked      := mlLOSBlock in FRenderer.Layers;
    chkLayerTracks.Checked   := mlWheelTracks in FRenderer.Layers;
  finally
    FSyncingUI := False;
  end;
end;

procedure TMainForm.SyncSubsystemSelectors(const ASnap: TSimSnapshot);
var
  DesiredModeIdx, DesiredHeaterIdx: Integer;
begin
  FSyncingUI := True;
  try
    DesiredModeIdx := Ord(ASnap.Rover.PowerMode);
    if (not cmbPowerMode.Focused) and (cmbPowerMode.ItemIndex <> DesiredModeIdx) then
      cmbPowerMode.ItemIndex := DesiredModeIdx;

    DesiredHeaterIdx := Ord(ASnap.Rover.HeaterLevel);
    if (not cmbHeaterLevel.Focused) and (cmbHeaterLevel.ItemIndex <> DesiredHeaterIdx) then
      cmbHeaterLevel.ItemIndex := DesiredHeaterIdx;

    if chkLidarToggle.Checked <> ASnap.Rover.LidarEnabled then
      chkLidarToggle.Checked := ASnap.Rover.LidarEnabled;
  finally
    FSyncingUI := False;
  end;
end;

procedure TMainForm.CenterOverlaysInViewport;
var
  HostW, HostH: Integer;

  procedure CenterPanel(APnl: TPanel);
  begin
    if APnl = nil then
      Exit;
    APnl.Left := Max(8, (HostW - APnl.Width) div 2);
    APnl.Top  := Max(8, (HostH - APnl.Height) div 2);
  end;

begin
  HostW := pnlViewportHost.ClientWidth;
  HostH := pnlViewportHost.ClientHeight;
  CenterPanel(pnlLoadingOverlay);
  CenterPanel(pnlMainMenuOverlay);
  CenterPanel(pnlSummaryOverlay);
end;

procedure TMainForm.ReloadCampaignData;
var
  I: Integer;
begin
  if (FDatabase <> nil) and FDatabase.IsOpen then
  begin
    FDatabase.LoadDirectorProfile(FProfile);
    if not FDatabase.LoadUpgrades(FUpgrades, FUpgradeCount) then
      FUpgradeCount := 0;
    FDatabase.LoadMissionRecords(FMissionRecords);
  end;

  // Fallback to config upgrades catalog if database was unavailable
  if FUpgradeCount = 0 then
  begin
    FUpgradeCount := Min(FConfig.UpgradeCount, MAX_UPGRADES_CATALOG);
    for I := 0 to FUpgradeCount - 1 do
      FUpgrades[I] := FConfig.Upgrades[I];
  end;
end;

function TMainForm.FindMissionRecord(const AScenarioId: string;
  out ARec: TMissionRecord): Boolean;
var
  I: Integer;
begin
  Result := False;
  FillChar(ARec, SizeOf(TMissionRecord), 0);
  for I := 0 to Length(FMissionRecords) - 1 do
  begin
    if SameText(FMissionRecords[I].ScenarioId, AScenarioId) then
    begin
      ARec := FMissionRecords[I];
      Result := True;
      Exit;
    end;
  end;
end;

function TMainForm.IsScenarioUnlocked(const AScenarioId: string): Boolean;
var
  Rec: TMissionRecord;
begin
  if FindMissionRecord(AScenarioId, Rec) then
    Result := Rec.IsUnlocked
  else
    Result := SameText(AScenarioId, 'SCEN_01_CRATER_BASIN');
end;

procedure TMainForm.RefreshMainMenuManifest;
var
  I, SelIdx: Integer;
  Scen: TScenarioConfig;
  Rec: TMissionRecord;
  StatusTag, Line: string;
  Slots: TSaveSlotHeaderArray;
begin
  lblDirectorStats.Caption := Format(
    'CALLSIGN: %s  |  RESEARCH PTS: %d RP  |  SOLS OPERATED: %.1f  |  SAMPLES: %d',
    [string(FProfile.DirectorCallsign), FProfile.AvailableResearchPts,
     FProfile.LifetimeSolsOperated, FProfile.LifetimeSamplesUploaded]
  );

  SelIdx := lstScenarios.ItemIndex;
  lstScenarios.Items.BeginUpdate;
  try
    lstScenarios.Items.Clear;
    for I := 0 to FConfig.ScenarioCount - 1 do
    begin
      Scen := FConfig.Scenarios[I];
      if FindMissionRecord(Scen.Id, Rec) and Rec.IsUnlocked then
      begin
        if Rec.CompletionsCount > 0 then
          StatusTag := Format('[%s %d pts]', [MissionRankToStr(Rec.BestRank), Rec.BestTotalScore])
        else
          StatusTag := '[OPEN]';
      end
      else if Scen.SectorIndex = 1 then
        StatusTag := '[OPEN]'
      else
        StatusTag := '[LOCKED]';

      Line := Format('SECTOR %2.2d: %-28s | %-10s | %d Sols | %s',
        [Scen.SectorIndex, string(Scen.Title), string(Scen.Difficulty), Scen.MaxSols, StatusTag]);
      lstScenarios.Items.Add(Line);
    end;
  finally
    lstScenarios.Items.EndUpdate;
  end;

  if lstScenarios.Items.Count > 0 then
  begin
    if (SelIdx < 0) or (SelIdx >= lstScenarios.Items.Count) then
    begin
      SelIdx := FConfig.IndexOfScenario(FProfile.LastScenarioId);
      if SelIdx < 0 then
        SelIdx := 0;
    end;
    lstScenarios.ItemIndex := SelIdx;
    lstScenariosSelectionChange(lstScenarios, False);
  end;

  // Enable Resume Checkpoint button only when at least one save slot exists
  if (FDatabase <> nil) and FDatabase.IsOpen and FDatabase.ListSaveSlots(Slots) then
    btnContinueAutosave.Enabled := (Length(Slots) > 0)
  else
    btnContinueAutosave.Enabled := False;
end;

procedure TMainForm.StartScenarioMission(const AScenario: TScenarioConfig;
  AStartPaused: Boolean; AFromSaveSlotId: Integer; const ARestoreJson: string);
var
  EffectiveSpecs: TRoverSpecs;
begin
  FAudio.StopAllLoops;
  FInput.ResetInputState;
  FUIState.ResetForMission;
  FHUD.ResetForMission;
  FMissionLogCount := 0;
  FMissionResultRecorded := False;
  FLastEarnedRP := 0;

  FHasPendingRestore := (AFromSaveSlotId > 0) and (ARestoreJson <> '');
  FPendingRestoreSlotId := AFromSaveSlotId;
  FPendingRestoreJson := ARestoreJson;

  if (FDatabase <> nil) and FDatabase.IsOpen and (not FHasPendingRestore) then
    FDatabase.IncrementMissionAttempt(AScenario.Id);

  EffectiveSpecs := FConfig.BuildEffectiveRoverSpecs(FUpgrades);

  lblLoadingTitle.Caption := Format('DEPLOYING TO %s...', [UpperCase(string(AScenario.Title))]);
  lblLoadingDetail.Caption := Format('Generating 2048x2048 terrain (Seed %u), slopes, shadows & orbiter LOS',
    [AScenario.TerrainSeed]);
  pbLoading.Position := 15;
  FLoadingPulse := 15;

  FUIState.TransitionTo(uisLoading);
  FSimThread.RequestLoadMission(AScenario, EffectiveSpecs, AStartPaused or FHasPendingRestore);
  FSimThread.StartLoop;
end;

procedure TMainForm.CompleteAsyncMissionLoad;
var
  Snap: PSimSnapshot;
  SavedLogs: TLogEntryArray;
  StartPaused, HasNewSnap: Boolean;
begin
  // Restore persisted save-slot state & event logs if loading from archive
  StartPaused := False;
  if FHasPendingRestore then
  begin
    FEngine.DeserializeStateFromJson(FPendingRestoreJson);
    if (FDatabase <> nil) and FDatabase.IsOpen and
       FDatabase.LoadMissionLogs(FPendingRestoreSlotId, MAX_LOG_LINES, SavedLogs) and
       (Length(SavedLogs) > 0) then
    begin
      RecordMissionLogHistory(SavedLogs, Length(SavedLogs));
      FHUD.AppendLogs(SavedLogs, Length(SavedLogs));
    end;
    FHasPendingRestore := False;
    FPendingRestoreSlotId := 0;
    FPendingRestoreJson := '';
    StartPaused := True;
  end;

  // Build static 2048x2048 Layer 1 terrain and LOS masks on Main Thread (BGRABitmap)
  FRenderer.BuildForMission(FEngine.Terrain, FEngine.ActiveScenario);
  FRenderer.ClearWheelTracks;

  Snap := FEngine.SnapshotBuffer.AcquireFront(HasNewSnap);
  if Snap <> nil then
  begin
    FCamera.FollowRover := False;
    FCamera.CenterOn(Snap^.Rover.Pos);
    FUIState.SelectRover(Snap^, FEngine.Terrain, FEngine.Kinematics, FEngine.CommandQueue, FRenderer);
    SyncSubsystemSelectors(Snap^);
    FHUD.UpdateFromSnapshot(Snap^, FUIState, FInput, FCamera.FollowRover, 0.0, True);
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
  end;

  if StartPaused then
  begin
    FSimThread.SetPaused(True);
    FUIState.TransitionTo(uisMissionPaused);
  end
  else
    FUIState.TransitionTo(uisMissionActive);

  pbMapViewport.Invalidate;
  pbTelemetryGraph.Invalidate;
end;

procedure TMainForm.RecordMissionLogHistory(const ALogs: array of TLogEntry;
  ACount: Integer);
var
  I, Limit, ShiftCount: Integer;
begin
  if ACount <= 0 then
    Exit;
  Limit := Min(ACount, Length(ALogs));

  for I := 0 to Limit - 1 do
  begin
    if FMissionLogCount >= MAX_LOG_LINES then
    begin
      ShiftCount := MAX_LOG_LINES - 1;
      Move(FMissionLogRing[1], FMissionLogRing[0], ShiftCount * SizeOf(TLogEntry));
      FMissionLogRing[MAX_LOG_LINES - 1] := ALogs[I];
    end
    else
    begin
      FMissionLogRing[FMissionLogCount] := ALogs[I];
      Inc(FMissionLogCount);
    end;
  end;
end;

procedure TMainForm.SaveCurrentMissionSlot(const ASlotName: string;
  AIsAutosave: Boolean; AExistingSlotId: Integer);
var
  Snap: PSimSnapshot;
  Hdr: TSaveSlotHeader;
  JsonState: string;
  OutSlotId: Integer;
begin
  if (FDatabase = nil) or (not FDatabase.IsOpen) or (not FEngine.MissionLoaded) then
    Exit;

  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;

  FillChar(Hdr, SizeOf(TSaveSlotHeader), 0);
  Hdr.SlotId := AExistingSlotId;
  Hdr.SlotName := ASlotName;
  Hdr.ScenarioId := FEngine.ActiveScenario.Id;
  Hdr.IsAutosave := AIsAutosave;
  Hdr.CurrentSol := Snap^.Env.CurrentSol;
  Hdr.CurrentHour := Snap^.Env.SolHour;
  Hdr.BatteryWh := Snap^.Rover.BatteryWh;
  Hdr.CoreTempC := Snap^.Rover.CoreTempC;
  Hdr.ChassisIntegrityPct := Snap^.Rover.ChassisIntegrityPct;
  if Snap^.Rover.PrimaryTotalCount > 0 then
    Hdr.PrimaryProgressPct := (Single(Snap^.Rover.PrimaryUploadedCount) / Single(Snap^.Rover.PrimaryTotalCount)) * 100.0
  else
    Hdr.PrimaryProgressPct := 0.0;

  JsonState := FEngine.SerializeStateToJson;
  if FDatabase.SaveGameSlot(Hdr, JsonState, OutSlotId) then
    FDatabase.SaveMissionLogs(OutSlotId, FMissionLogRing, FMissionLogCount);
end;

procedure TMainForm.HandleTerminalOutcome(const ASnap: TSimSnapshot);
var
  Victory: Boolean;
  SolsTaken: Double;
  SamplesUploaded, EarnedRP, NextIdx: Integer;
  ReasonLine: string;
begin
  if FMissionResultRecorded then
    Exit;
  FMissionResultRecorded := True;

  Victory := (ASnap.Outcome = moVictory);
  SolsTaken := Max(0.01, ASnap.Env.TotalSimSec / SOL_DURATION_SECONDS);
  SamplesUploaded := ASnap.Rover.PrimaryUploadedCount + ASnap.Rover.BonusUploadedCount;
  EarnedRP := FEngine.ComputeEarnedResearchPoints;
  FLastEarnedRP := EarnedRP;

  if (FDatabase <> nil) and FDatabase.IsOpen then
  begin
    FDatabase.RecordMissionResult(
      FEngine.ActiveScenario.Id,
      FEngine.ActiveScenario.SectorIndex,
      Victory,
      ASnap.Score,
      SolsTaken
    );
    FDatabase.AddResearchPoints(EarnedRP, SolsTaken, SamplesUploaded);
    ReloadCampaignData;
  end;

  case ASnap.Outcome of
    moVictory:
      begin
        lblSummaryOutcome.Caption := 'MISSION ACCOMPLISHED - SECTOR CLEARED';
        lblSummaryOutcome.Font.Color := TColor($0068C838);
        ReasonLine := 'All primary geological samples drilled and uplinked to Earth.';
      end;
    moFailThermal:
      begin
        lblSummaryOutcome.Caption := 'MISSION FAILED - CRYOGENIC AVIONICS FREEZE';
        lblSummaryOutcome.Font.Color := TColor($004040E6);
        ReasonLine := 'Avionics core remained below -55 C for over 2 simulation hours.';
      end;
    moFailRollover:
      begin
        lblSummaryOutcome.Caption := 'MISSION FAILED - CHASSIS ROLLOVER';
        lblSummaryOutcome.Font.Color := TColor($004040E6);
        ReasonLine := Format('Rover overturned on %.1f deg slope (Limit 32 deg).', [ASnap.Rover.SlopeDeg]);
      end;
    moFailStructural:
      begin
        lblSummaryOutcome.Caption := 'MISSION FAILED - STRUCTURAL LOSS';
        lblSummaryOutcome.Font.Color := TColor($004040E6);
        ReasonLine := 'Chassis and wheel suspension integrity dropped to 0%.';
      end;
    moFailImmobilized:
      begin
        lblSummaryOutcome.Caption := 'MISSION FAILED - LOOSE SAND IMMOBILIZATION';
        lblSummaryOutcome.Font.Color := TColor($004040E6);
        ReasonLine := '100% wheel slip on loose sand with depleted escape battery reserve.';
      end;
  else
    begin
      lblSummaryOutcome.Caption := 'MISSION FAILED - SOL DEADLINE EXCEEDED';
      lblSummaryOutcome.Font.Color := TColor($004040E6);
      ReasonLine := Format('Maximum mission window (%d Sols) elapsed before primary uplink.', [ASnap.Env.MaxSols]);
    end;
  end;

  lblSummaryRank.Caption := Format('TOTAL SCORE: %d / 1000   |   RANK: %s',
    [ASnap.Score.TotalScore, MissionRankToStr(ASnap.Score.Rank)]);

  lblSummaryBreakdown.Caption :=
    ReasonLine + LineEnding + LineEnding +
    Format('Science Completion & Uplink : %3d / 400  (%d/%d Primary, +%d Bonus)',
      [ASnap.Score.ScienceScore, ASnap.Rover.PrimaryUploadedCount, ASnap.Rover.PrimaryTotalCount, ASnap.Rover.BonusUploadedCount]) + LineEnding +
    Format('Time Efficiency             : %3d / 150  (%.2f Sols elapsed)',
      [ASnap.Score.TimeScore, SolsTaken]) + LineEnding +
    Format('Energy Discipline (>20%%)    : %3d / 100  (%.0f%% time >20%% SoC)',
      [ASnap.Score.EnergyScore, ASnap.Score.AvgBatteryAbove20Ratio * 100.0]) + LineEnding +
    Format('Chassis Integrity           : %3d / 120  (%.1f%% remaining)',
      [ASnap.Score.ChassisScore, ASnap.Rover.ChassisIntegrityPct]) + LineEnding +
    Format('Battery Chemical Health     : %3d / 80   (%.0f Wh ceiling)',
      [ASnap.Score.BatteryHealthScore, ASnap.Rover.BatteryMaxCapWh]) + LineEnding +
    Format('Nav & Operational Risk      : %3d / 150  (Slip:%d  Temp:%d  Halt:%d)',
      [ASnap.Score.NavRiskScore, ASnap.Score.HighSlipIncidents,
       ASnap.Score.TempBreachIncidents, ASnap.Score.EmergencyHaltCount]);

  lblSummaryResearchPts.Caption := Format('RESEARCH POINTS AWARDED: +%d RP  (TOTAL: %d RP)',
    [EarnedRP, FProfile.AvailableResearchPts]);

  NextIdx := FConfig.IndexOfScenario(FEngine.ActiveScenario.Id) + 1;
  btnSummaryNextSector.Enabled := Victory and (NextIdx > 0) and (NextIdx < FConfig.ScenarioCount);
end;

procedure TMainForm.OnUIStateChanged(AOldState, ANewState: TAppUIState);
begin
  pnlLoadingOverlay.Visible  := (ANewState = uisLoading);
  pnlMainMenuOverlay.Visible := (ANewState = uisMainMenu);
  pnlSummaryOverlay.Visible  := (ANewState = uisMissionSummary);

  if ANewState = uisMainMenu then
  begin
    FSimThread.SetPaused(True);
    FAudio.StopAllLoops;
    ReloadCampaignData;
    RefreshMainMenuManifest;
  end;

  CenterOverlaysInViewport;
end;

procedure TMainForm.OnInputQueueMutated;
begin
  FHUD.Invalidate;
  pbMapViewport.Invalidate;
end;

procedure TMainForm.OnInputCameraChanged;
begin
  FHUD.Invalidate;
  pbMapViewport.Invalidate;
end;

procedure TMainForm.OnInputLayersChanged;
begin
  SyncLayerCheckboxes;
  pbMapViewport.Invalidate;
end;

procedure TMainForm.OnInputPlaybackChanged;
begin
  FHUD.Invalidate;
end;

function TMainForm.GetActiveSnapshot: PSimSnapshot; inline;
begin
  if (FEngine <> nil) and FEngine.MissionLoaded then
    Result := FEngine.SnapshotBuffer.GetCurrentFront
  else
    Result := nil;
end;

procedure TMainForm.PlayClickSFX; inline;
begin
  if FAudio <> nil then
    FAudio.PlaySFX(sfxUIClick, 0.75);
end;

// ===========================================================================
// 60 FPS MAIN RENDER & UI SYNCHRONIZATION LOOP (Zero Heap Allocation)
// ===========================================================================

procedure TMainForm.tmrRenderLoopTimer(Sender: TObject);
var
  RealDt: Single;
  Stats: TSimLoopStats;
  Snap: PSimSnapshot;
  TrackCount, LogCount: Integer;
  HasNewSnap: Boolean;
begin
  RealDt := Single(FFrameTimer.TickDeltaSecClamped(MAX_REAL_DT_SEC));

  // 1. Poll asynchronous mission terrain generation completion
  if FUIState.State = uisLoading then
  begin
    FSimThread.GetStats(Stats);
    if Stats.HasError then
    begin
      MessageDlg('Mission Load Error', string(Stats.LastError), mtError, [mbOK], 0);
      FUIState.TransitionTo(uisMainMenu);
      Exit;
    end;

    if Stats.MissionGeneration <> FLastMissionGen then
    begin
      FLastMissionGen := Stats.MissionGeneration;
      pbLoading.Position := 100;
      CompleteAsyncMissionLoad;
    end
    else
    begin
      FLoadingPulse := 15 + ((FLoadingPulse + 3) mod 80);
      pbLoading.Position := FLoadingPulse;
    end;
    Exit;
  end;

  if not FEngine.MissionLoaded then
    Exit;

  // 2. Acquire latest triple-buffered simulation snapshot (lock-free swap)
  Snap := FEngine.SnapshotBuffer.AcquireFront(HasNewSnap);
  if Snap = nil then
    Exit;

  // 3. Drain accumulated wheel tracks into persistent Layer 2 cache
  TrackCount := FEngine.SnapshotBuffer.DrainWheelTracks(FTrackDrainBuf);
  if TrackCount > 0 then
    FRenderer.ApplyWheelTracks(FTrackDrainBuf, TrackCount);

  // 4. Drain tactical simulation logs into bounded console & save history
  LogCount := FEngine.SnapshotBuffer.DrainLogs(FLogDrainBuf);
  if LogCount > 0 then
  begin
    RecordMissionLogHistory(FLogDrainBuf, LogCount);
    FHUD.AppendLogs(FLogDrainBuf, LogCount);
  end;

  // 5. Handle periodic Sol-transition autosave trigger
  if FEngine.ConsumeAutosaveTrigger then
    SaveCurrentMissionSlot(Format('Autosave Sol %d', [Snap^.Env.CurrentSol]), True);

  // 6. Sync UI state machine & terminal victory/failure summary
  FUIState.SyncFromSimulationOutcome(Snap^.Outcome, Snap^.Env.IsPaused);
  if (Snap^.Outcome <> moInProgress) and (not FMissionResultRecorded) then
    HandleTerminalOutcome(Snap^);

  // 7. Advance debounced speed slider & smooth keyboard/follow camera motion
  if FUIState.TickDebounce(RealDt, FEngine.CommandQueue, Snap^.Comm.LatencySec) then
  begin
    FAudio.PlaySFX(sfxUplinkTx, 0.70);
    FEngine.RequestSnapshotRefresh;
  end;

  if FUIState.CanInteractWithMap then
  begin
    FInput.UpdateContinuousPan(RealDt);
    FCamera.UpdateFollow(GetInterpolatedRoverPos(Snap^), RealDt);
  end;

  // 8. Refresh dynamic inspector metrics at 4 Hz
  FInspectorRefreshAccum := FInspectorRefreshAccum + RealDt;
  if FInspectorRefreshAccum >= INSPECTOR_REFRESH_SEC then
  begin
    FInspectorRefreshAccum := 0.0;
    FUIState.RefreshSelectedInspector(Snap^, FEngine.Terrain, FEngine.Kinematics, FEngine.CommandQueue);
  end;

  // 9. Update BASS audio loops/pitch & throttled HUD widgets (10 Hz) + Telemetry Graph (2 Hz)
  FAudio.UpdateFromSnapshot(Snap^, RealDt);

  if FHUD.UpdateFromSnapshot(Snap^, FUIState, FInput, FCamera.FollowRover, RealDt) then
    SyncSubsystemSelectors(Snap^);

  if FGraph.UpdateFromSnapshot(Snap^, RealDt) then
    pbTelemetryGraph.Invalidate;

  // 10. Render 4-layer tactical map frame into backbuffer and schedule fast BitBlt
  FRenderer.RenderFrame(Snap^, FEngine.Terrain, FCamera, FEngine.ActiveSpecs.LidarRangeM, RealDt);
  pbMapViewport.Invalidate;
end;

// ===========================================================================
// VIEWPORT & GRAPH PAINT / RESIZE / INPUT ROUTING
// ===========================================================================

procedure TMainForm.pbMapViewportPaint(Sender: TObject);
begin
  if FRenderer <> nil then
    FRenderer.PresentToCanvas(pbMapViewport.Canvas, 0, 0);
end;

procedure TMainForm.pbMapViewportResize(Sender: TObject);
begin
  if FCamera <> nil then
    FCamera.SetViewportSize(pbMapViewport.Width, pbMapViewport.Height);
  CenterOverlaysInViewport;
end;

procedure TMainForm.pbTelemetryGraphPaint(Sender: TObject);
begin
  if FGraph <> nil then
    FGraph.PresentToCanvas(pbTelemetryGraph.Canvas, 0, 0);
end;

procedure TMainForm.pbTelemetryGraphResize(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  if FGraph = nil then
    Exit;
  FGraph.SetSize(pbTelemetryGraph.Width, pbTelemetryGraph.Height);
  Snap := GetActiveSnapshot;
  if Snap <> nil then
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
end;

procedure TMainForm.pbMapViewportMouseDown(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  FInput.HandleMouseDown(Button, Shift, X, Y);
end;

procedure TMainForm.pbMapViewportMouseMove(Sender: TObject;
  Shift: TShiftState; X, Y: Integer);
begin
  FInput.HandleMouseMove(Shift, X, Y);
end;

procedure TMainForm.pbMapViewportMouseUp(Sender: TObject;
  Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  FInput.HandleMouseUp(Button, Shift, X, Y);
end;

procedure TMainForm.pbMapViewportMouseWheel(Sender: TObject;
  Shift: TShiftState; WheelDelta: Integer; MousePos: TPoint;
  var Handled: Boolean);
begin
  FInput.HandleMouseWheel(Shift, WheelDelta, MousePos, Handled);
end;

procedure TMainForm.pbMapViewportMouseLeave(Sender: TObject);
begin
  FInput.HandleMouseLeave;
end;

procedure TMainForm.pbMapViewportDblClick(Sender: TObject);
begin
  FInput.HandleDoubleClick;
end;

procedure TMainForm.FormKeyDown(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  if FInput <> nil then
    FInput.HandleKeyDown(Key, Shift);
end;

procedure TMainForm.FormKeyUp(Sender: TObject; var Key: Word;
  Shift: TShiftState);
begin
  if FInput <> nil then
    FInput.HandleKeyUp(Key, Shift);
end;

// ===========================================================================
// PLAYBACK, CAMERA & MAP LAYER CONTROLS
// ===========================================================================

procedure TMainForm.btnPauseResumeClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  PlayClickSFX;
  FSimThread.SetPaused(not Snap^.Env.IsPaused);
  FHUD.Invalidate;
end;

procedure TMainForm.btnWarp1xClick(Sender: TObject);
begin
  PlayClickSFX;
  FSimThread.SetTimeWarp(1);
  FHUD.Invalidate;
end;

procedure TMainForm.btnWarp5xClick(Sender: TObject);
begin
  PlayClickSFX;
  FSimThread.SetTimeWarp(5);
  FHUD.Invalidate;
end;

procedure TMainForm.btnWarp20xClick(Sender: TObject);
begin
  PlayClickSFX;
  FSimThread.SetTimeWarp(20);
  FHUD.Invalidate;
end;

procedure TMainForm.btnWarp60xClick(Sender: TObject);
begin
  PlayClickSFX;
  FSimThread.SetTimeWarp(60);
  FHUD.Invalidate;
end;

procedure TMainForm.btnWaypointModeClick(Sender: TObject);
begin
  PlayClickSFX;
  FUIState.ToggleWaypointMode(FRenderer);
  FHUD.Invalidate;
end;

procedure TMainForm.btnMeasureModeClick(Sender: TObject);
begin
  PlayClickSFX;
  if FUIState.ToolMode = ctmMeasure then
    FUIState.SetToolMode(ctmSelect, FRenderer)
  else
    FUIState.SetToolMode(ctmMeasure, FRenderer);
  FHUD.Invalidate;
end;

procedure TMainForm.btnCenterRoverClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  PlayClickSFX;
  FCamera.CenterOn(GetInterpolatedRoverPos(Snap^));
  FUIState.SelectRover(Snap^, FEngine.Terrain, FEngine.Kinematics, FEngine.CommandQueue, FRenderer);
  pbMapViewport.Invalidate;
end;

procedure TMainForm.btnFollowRoverClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  PlayClickSFX;
  FCamera.FollowRover := not FCamera.FollowRover;
  if FCamera.FollowRover then
  begin
    Snap := GetActiveSnapshot;
    if Snap <> nil then
      FCamera.CenterOn(GetInterpolatedRoverPos(Snap^));
  end;
  FHUD.Invalidate;
end;

procedure TMainForm.chkLayerContoursChange(Sender: TObject);
var
  L: TMapLayerFlags;
begin
  if FSyncingUI then
    Exit;
  L := FRenderer.Layers;
  if chkLayerContours.Checked then Include(L, mlContours) else Exclude(L, mlContours);
  FRenderer.SetLayers(L);
  pbMapViewport.Invalidate;
end;

procedure TMainForm.chkLayerSlopeChange(Sender: TObject);
var
  L: TMapLayerFlags;
begin
  if FSyncingUI then
    Exit;
  L := FRenderer.Layers;
  if chkLayerSlope.Checked then Include(L, mlSlopeHeatmap) else Exclude(L, mlSlopeHeatmap);
  FRenderer.SetLayers(L);
  pbMapViewport.Invalidate;
end;

procedure TMainForm.chkLayerShadowsChange(Sender: TObject);
var
  L: TMapLayerFlags;
begin
  if FSyncingUI then
    Exit;
  L := FRenderer.Layers;
  if chkLayerShadows.Checked then Include(L, mlSunShadows) else Exclude(L, mlSunShadows);
  FRenderer.SetLayers(L);
  pbMapViewport.Invalidate;
end;

procedure TMainForm.chkLayerLOSChange(Sender: TObject);
var
  L: TMapLayerFlags;
begin
  if FSyncingUI then
    Exit;
  L := FRenderer.Layers;
  if chkLayerLOS.Checked then Include(L, mlLOSBlock) else Exclude(L, mlLOSBlock);
  FRenderer.SetLayers(L);
  pbMapViewport.Invalidate;
end;

procedure TMainForm.chkLayerTracksChange(Sender: TObject);
var
  L: TMapLayerFlags;
begin
  if FSyncingUI then
    Exit;
  L := FRenderer.Layers;
  if chkLayerTracks.Checked then Include(L, mlWheelTracks) else Exclude(L, mlWheelTracks);
  FRenderer.SetLayers(L);
  pbMapViewport.Invalidate;
end;

// ===========================================================================
// SUBSYSTEM DIRECTIVES, FIELD COMMANDS & QUEUE MANAGEMENT
// ===========================================================================

procedure TMainForm.cmbPowerModeChange(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  if FSyncingUI or (cmbPowerMode.ItemIndex < 0) then
    Exit;
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;

  FEngine.CommandQueue.EnqueueImmediate(cmdSetPowerMode, Snap^.Comm.LatencySec, cmbPowerMode.ItemIndex);
  FAudio.PlaySFX(sfxUplinkTx, 0.75);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.cmbHeaterLevelChange(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  if FSyncingUI or (cmbHeaterLevel.ItemIndex < 0) then
    Exit;
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;

  FEngine.CommandQueue.EnqueueImmediate(cmdSetHeater, Snap^.Comm.LatencySec, cmbHeaterLevel.ItemIndex);
  FAudio.PlaySFX(sfxUplinkTx, 0.75);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.chkLidarToggleChange(Sender: TObject);
var
  Snap: PSimSnapshot;
  ValInt: Integer;
begin
  if FSyncingUI then
    Exit;
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;

  if chkLidarToggle.Checked then ValInt := 1 else ValInt := 0;
  FEngine.CommandQueue.EnqueueImmediate(cmdSetLidar, Snap^.Comm.LatencySec, ValInt);
  FAudio.PlaySFX(sfxUplinkTx, 0.75);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.tbTargetSpeedChange(Sender: TObject);
var
  Spd: Single;
begin
  Spd := EnsureRange(tbTargetSpeed.Position * 0.01, ROVER_MIN_SPEED_MPS, ROVER_MAX_SPEED_MPS);
  lblTargetSpeed.Caption := Format('SPEED: %.2f m/s', [Spd]);
  FInput.TargetSpeedMps := Spd;
  if (not FSyncingUI) and FEngine.MissionLoaded then
    FUIState.StageTargetSpeed(Spd);
end;

procedure TMainForm.btnCoreDrillClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdCoreDrill, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxUplinkTx, 0.85);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnSpecScanClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdSpecScan, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxUplinkTx, 0.85);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnUplinkDataClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdUplinkData, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxUplinkTx, 0.90);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnShedDustClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdShedDust, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxUplinkTx, 0.80);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnRecalibrateClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdRecalibrate, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxUplinkTx, 0.80);
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnEmergencyHaltClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  FEngine.CommandQueue.EnqueueImmediate(cmdEmergencyHalt, Snap^.Comm.LatencySec);
  FAudio.PlaySFX(sfxAlarmWarning, 0.85);
  FRenderer.InvalidateOverlay;
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.cClickUplinkDraft(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  if FEngine.CommandQueue.TransmitDrafts(Snap^.Comm.LatencySec) > 0 then
  begin
    FAudio.PlaySFX(sfxUplinkTx, 0.90);
    FRenderer.InvalidateOverlay;
    FEngine.RequestSnapshotRefresh;
    FHUD.Invalidate;
  end;
end;

procedure TMainForm.btnUndoDraftClick(Sender: TObject);
begin
  if FEngine.CommandQueue.RemoveLastDraft then
  begin
    PlayClickSFX;
    FRenderer.InvalidateOverlay;
    FEngine.RequestSnapshotRefresh;
    FHUD.Invalidate;
  end;
end;

procedure TMainForm.btnClearDraftsClick(Sender: TObject);
begin
  PlayClickSFX;
  FEngine.CommandQueue.ClearDrafts;
  FRenderer.InvalidateOverlay;
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

procedure TMainForm.btnClearQueueClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  Snap := GetActiveSnapshot;
  if Snap = nil then
    Exit;
  PlayClickSFX;
  FEngine.CommandQueue.EnqueueImmediate(cmdClearQueue, Snap^.Comm.LatencySec);
  FRenderer.InvalidateOverlay;
  FEngine.RequestSnapshotRefresh;
  FHUD.Invalidate;
end;

// ===========================================================================
// TELEMETRY GRAPH MODE SWITCHERS
// ===========================================================================

procedure TMainForm.btnGraphCombinedClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  PlayClickSFX;
  FGraph.SetMode(tgmCombined);
  Snap := GetActiveSnapshot;
  if Snap <> nil then
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
  pbTelemetryGraph.Invalidate;
end;

procedure TMainForm.btnGraphBatteryClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  PlayClickSFX;
  FGraph.SetMode(tgmBattery);
  Snap := GetActiveSnapshot;
  if Snap <> nil then
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
  pbTelemetryGraph.Invalidate;
end;

procedure TMainForm.btnGraphThermalClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  PlayClickSFX;
  FGraph.SetMode(tgmThermal);
  Snap := GetActiveSnapshot;
  if Snap <> nil then
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
  pbTelemetryGraph.Invalidate;
end;

procedure TMainForm.btnGraphSlopeClick(Sender: TObject);
var
  Snap: PSimSnapshot;
begin
  PlayClickSFX;
  FGraph.SetMode(tgmSlope);
  Snap := GetActiveSnapshot;
  if Snap <> nil then
    FGraph.UpdateFromSnapshot(Snap^, 0.0, True);
  pbTelemetryGraph.Invalidate;
end;

// ===========================================================================
// MAIN MENU, SUMMARY & MODAL OVERLAYS
// ===========================================================================

procedure TMainForm.lstScenariosSelectionChange(Sender: TObject; User: Boolean);
var
  Idx: Integer;
  Scen: TScenarioConfig;
  Unlocked: Boolean;
begin
  Idx := lstScenarios.ItemIndex;
  if (Idx < 0) or (Idx >= FConfig.ScenarioCount) then
    Exit;

  Scen := FConfig.Scenarios[Idx];
  Unlocked := IsScenarioUnlocked(Scen.Id);

  lblScenarioDesc.Caption := Format(
    '%s' + LineEnding +
    'Environment: Day %.0f C / Night %.0f C | Max Sun %.0f deg | Latency %.1fs | Targets: %d',
    [string(Scen.Description), Scen.TempDayMaxC, Scen.TempNightMinC,
     Scen.SunMaxElevationDeg, Scen.CommLatencySec, Scen.SiteCount]
  );

  btnLaunchMission.Enabled := Unlocked;
  if Unlocked then
    btnLaunchMission.Caption := Format('DEPLOY TO SECTOR %2.2d', [Scen.SectorIndex])
  else
    btnLaunchMission.Caption := 'SECTOR LOCKED (CLEAR PREV)';
end;

procedure TMainForm.mnAboutClick( Sender: TObject) ;
begin
  FormAbout.ShowModal ;
end;

procedure TMainForm.btnLaunchMissionClick(Sender: TObject);
var
  Idx: Integer;
  Scen: TScenarioConfig;
begin
  Idx := lstScenarios.ItemIndex;
  if (Idx < 0) or (Idx >= FConfig.ScenarioCount) then
    Exit;

  Scen := FConfig.Scenarios[Idx];
  if not IsScenarioUnlocked(Scen.Id) then
    Exit;

  PlayClickSFX;
  StartScenarioMission(Scen, False);
end;

procedure TMainForm.btnContinueAutosaveClick(Sender: TObject);
var
  Slots: TSaveSlotHeaderArray;
  Hdr: TSaveSlotHeader;
  JsonState: string;
  Scen: TScenarioConfig;
begin
  if (FDatabase = nil) or (not FDatabase.IsOpen) then
    Exit;

  PlayClickSFX;
  if (not FDatabase.ListSaveSlots(Slots)) or (Length(Slots) = 0) then
    Exit;

  if FDatabase.LoadGameSlot(Slots[0].SlotId, Hdr, JsonState) and
     FConfig.FindScenarioById(Hdr.ScenarioId, Scen) then
    StartScenarioMission(Scen, True, Hdr.SlotId, JsonState);
end;

procedure TMainForm.btnMainMenuClick(Sender: TObject);
begin
  PlayClickSFX;
  if FUIState.State = uisMainMenu then
  begin
    if FEngine.MissionLoaded then
      FUIState.TransitionTo(uisMissionPaused);
  end
  else
    FUIState.TransitionTo(uisMainMenu);
end;

procedure TMainForm.btnExitAppClick(Sender: TObject);
begin
  PlayClickSFX;
  Close;
end;

procedure TMainForm.btnSummaryRetryClick(Sender: TObject);
begin
  PlayClickSFX;
  StartScenarioMission(FEngine.ActiveScenario, False);
end;

procedure TMainForm.btnSummaryNextSectorClick(Sender: TObject);
var
  NextIdx: Integer;
begin
  PlayClickSFX;
  NextIdx := FConfig.IndexOfScenario(FEngine.ActiveScenario.Id) + 1;
  if (NextIdx > 0) and (NextIdx < FConfig.ScenarioCount) then
    StartScenarioMission(FConfig.Scenarios[NextIdx], False)
  else
    FUIState.TransitionTo(uisMainMenu);
end;

procedure TMainForm.btnSummaryMenuClick(Sender: TObject);
begin
  PlayClickSFX;
  FUIState.TransitionTo(uisMainMenu);
end;

procedure TMainForm.btnOpenBriefingClick(Sender: TObject);
begin
  PlayClickSFX;
  ShowBriefingModal;
end;

procedure TMainForm.btnOpenUpgradesClick(Sender: TObject);
begin
  PlayClickSFX;
  ShowUpgradesModal;
end;

procedure TMainForm.btnOpenSaveLoadClick(Sender: TObject);
begin
  PlayClickSFX;
  ShowSaveLoadModal;
end;

procedure TMainForm.ApplyUpgradesToLiveMission;
var
  EffSpecs: TRoverSpecs;
begin
  if FEngine.MissionLoaded then
  begin
    EffSpecs := FConfig.BuildEffectiveRoverSpecs(FUpgrades);
    FSimThread.RequestApplySpecs(EffSpecs);
  end;
end;

procedure TMainForm.ShowBriefingModal;
var
  Dlg: TForm;
  Mem: TMemo;
  BtnClose: TButton;
  Scen: TScenarioConfig;
  Snap: PSimSnapshot;
  WasPaused: Boolean;
  I: Integer;
  SiteStatus, PrimaryTag: string;
begin
  if not FEngine.MissionLoaded then
    Exit;

  Snap := GetActiveSnapshot;
  WasPaused := (Snap = nil) or Snap^.Env.IsPaused;
  FSimThread.SetPaused(True);
  FUIState.OpenModal(uisModalBriefing);

  Scen := FEngine.ActiveScenario;
  Dlg := TForm.CreateNew(Self);
  try
    Dlg.Caption := 'MISSION BRIEFING - ' + string(Scen.Title);
    Dlg.Width := 620;
    Dlg.Height := 450;
    Dlg.Position := poMainFormCenter;
    Dlg.BorderStyle := bsDialog;
    Dlg.Color := TColor($002B211A);
    Dlg.Font.Name := 'Consolas';
    Dlg.Font.Color := TColor($00F2E6DA);
    Dlg.Font.Size := 9;

    Mem := TMemo.Create(Dlg);
    Mem.Parent := Dlg;
    Mem.Left := 14;
    Mem.Top := 14;
    Mem.Width := Dlg.ClientWidth - 28;
    Mem.Height := Dlg.ClientHeight - 64;
    Mem.ReadOnly := True;
    Mem.ScrollBars := ssVertical;
    Mem.Color := TColor($001E1410);
    Mem.Font.Color := TColor($00F2E6DA);

    Mem.Lines.Add(Format('SECTOR %2.2d: %s (%s)', [Scen.SectorIndex, string(Scen.Title), string(Scen.Difficulty)]));
    Mem.Lines.Add(StringOfChar('=', 66));
    Mem.Lines.Add(string(Scen.Description));
    Mem.Lines.Add('');
    Mem.Lines.Add(Format('Max Mission Window  : %d Sols (Start Sol %d, %s)',
      [Scen.MaxSols, Scen.StartSol, FormatSolTime(Scen.StartHour)]));
    Mem.Lines.Add(Format('Thermal Profile     : Day %.0f C / Night %.0f C | Max Sun %.0f deg',
      [Scen.TempDayMaxC, Scen.TempNightMinC, Scen.SunMaxElevationDeg]));
    Mem.Lines.Add(Format('Orbiter Relay       : Azimuth %.0f deg | %.1fh Window / %.1fh Cycle | Lat %.1fs',
      [Scen.OrbiterAzimuthDeg, Scen.OrbiterWindowHours, Scen.OrbiterCycleHours, Scen.CommLatencySec]));
    Mem.Lines.Add(Format('Hazard Probabilities: Dust Storm %.0f%%/Sol | Radiation Storm %.0f%%/Sol',
      [Scen.DustStormChancePerSol * 100.0, Scen.RadStormChancePerSol * 100.0]));
    Mem.Lines.Add('');
    Mem.Lines.Add('GEOLOGICAL SCIENCE TARGETS:');
    Mem.Lines.Add(StringOfChar('-', 66));

    for I := 0 to Scen.SiteCount - 1 do
    begin
      if Scen.Sites[I].IsPrimary then PrimaryTag := '[PRIMARY]' else PrimaryTag := '[BONUS]  ';
      if (Snap <> nil) and (I < Snap^.SiteCount) then
      begin
        if Snap^.Sites[I].IsUploaded then SiteStatus := 'UPLOADED'
        else if Snap^.Sites[I].IsCollected then SiteStatus := 'BUFFERED'
        else SiteStatus := 'PENDING';
      end
      else
        SiteStatus := 'PENDING';

      Mem.Lines.Add(Format(' %s %s - %s | Pos (%.0f, %.0f) | %.0f MB | %d pts | %s', [
        PrimaryTag,
        string(Scen.Sites[I].Id),
        string(Scen.Sites[I].Name),
        Scen.Sites[I].Pos.X,
        Scen.Sites[I].Pos.Y,
        Scen.Sites[I].DataSizeMB,
        Scen.Sites[I].SciencePoints,
        SiteStatus
      ]));
    end;

    BtnClose := TButton.Create(Dlg);
    BtnClose.Parent := Dlg;
    BtnClose.Caption := 'CLOSE BRIEFING';
    BtnClose.Width := 150;
    BtnClose.Height := 30;
    BtnClose.Left := (Dlg.ClientWidth - BtnClose.Width) div 2;
    BtnClose.Top := Dlg.ClientHeight - 40;
    BtnClose.ModalResult := mrOK;
    BtnClose.Default := True;
    BtnClose.Cancel := True;

    Dlg.ShowModal;
  finally
    Dlg.Free;
    FUIState.CloseModal;
    if not WasPaused then
      FSimThread.SetPaused(False);
  end;
end;

procedure TMainForm.ShowUpgradesModal;
var
  Dlg: TForm;
  LblRP: TLabel;
  Lst: TListBox;
  BtnBuy, BtnClose: TButton;
  Snap: PSimSnapshot;
  WasPaused, LoopOpen: Boolean;
  SelIdx, RemPts, I: Integer;
  StatusStr: string;
begin
  Snap := GetActiveSnapshot;
  WasPaused := (Snap = nil) or Snap^.Env.IsPaused;
  if FEngine.MissionLoaded then
    FSimThread.SetPaused(True);
  FUIState.OpenModal(uisModalUpgrades);

  ReloadCampaignData;
  Dlg := TForm.CreateNew(Self);
  try
    Dlg.Caption := 'R&D SUBSYSTEM UPGRADES LAB';
    Dlg.Width := 620;
    Dlg.Height := 390;
    Dlg.Position := poMainFormCenter;
    Dlg.BorderStyle := bsDialog;
    Dlg.Color := TColor($002B211A);
    Dlg.Font.Name := 'Consolas';
    Dlg.Font.Color := TColor($00F2E6DA);
    Dlg.Font.Size := 9;

    LblRP := TLabel.Create(Dlg);
    LblRP.Parent := Dlg;
    LblRP.Left := 16;
    LblRP.Top := 14;
    LblRP.Font.Style := [fsBold];
    LblRP.Font.Color := TColor($0068C838);

    Lst := TListBox.Create(Dlg);
    Lst.Parent := Dlg;
    Lst.Left := 16;
    Lst.Top := 40;
    Lst.Width := Dlg.ClientWidth - 32;
    Lst.Height := 270;
    Lst.Color := TColor($001E1410);
    Lst.Font.Color := TColor($00F2E6DA);
    Lst.ItemHeight := 22;

    BtnBuy := TButton.Create(Dlg);
    BtnBuy.Parent := Dlg;
    BtnBuy.Caption := 'UNLOCK SELECTED UPGRADE';
    BtnBuy.Left := 16;
    BtnBuy.Top := 326;
    BtnBuy.Width := 230;
    BtnBuy.Height := 34;
    BtnBuy.ModalResult := mrYes;

    BtnClose := TButton.Create(Dlg);
    BtnClose.Parent := Dlg;
    BtnClose.Caption := 'CLOSE LAB';
    BtnClose.Left := Dlg.ClientWidth - 156;
    BtnClose.Top := 326;
    BtnClose.Width := 140;
    BtnClose.Height := 34;
    BtnClose.ModalResult := mrCancel;
    BtnClose.Cancel := True;

    LoopOpen := True;
    while LoopOpen do
    begin
      LblRP.Caption := Format('AVAILABLE RESEARCH POINTS: %d RP   (LIFETIME: %d RP)',
        [FProfile.AvailableResearchPts, FProfile.LifetimeResearchPts]);

      SelIdx := Lst.ItemIndex;
      Lst.Items.BeginUpdate;
      try
        Lst.Items.Clear;
        for I := 0 to FUpgradeCount - 1 do
        begin
          if FUpgrades[I].IsUnlocked then
            StatusStr := '[INSTALLED]'
          else
            StatusStr := Format('[%3d RP]', [FUpgrades[I].ResearchCost]);

          Lst.Items.Add(Format('%-11s %-34s (%s = %.1f)', [
            StatusStr,
            string(FUpgrades[I].DisplayName),
            string(FUpgrades[I].EffectKey),
            FUpgrades[I].EffectValue
          ]));
        end;
      finally
        Lst.Items.EndUpdate;
      end;

      if (SelIdx >= 0) and (SelIdx < Lst.Items.Count) then
        Lst.ItemIndex := SelIdx
      else if Lst.Items.Count > 0 then
        Lst.ItemIndex := 0;

      if Dlg.ShowModal = mrYes then
      begin
        SelIdx := Lst.ItemIndex;
        if (SelIdx >= 0) and (SelIdx < FUpgradeCount) then
        begin
          if FUpgrades[SelIdx].IsUnlocked then
            MessageDlg('Upgrade Lab', 'This rover subsystem upgrade is already installed.', mtInformation, [mbOK], 0)
          else if (FDatabase <> nil) and FDatabase.IsOpen then
          begin
            if FDatabase.UnlockUpgrade(FUpgrades[SelIdx].Id, RemPts) then
            begin
              FAudio.PlaySFX(sfxUplinkTx, 0.90);
              ReloadCampaignData;
              ApplyUpgradesToLiveMission;
              RefreshMainMenuManifest;
            end
            else
              MessageDlg('Upgrade Lab', FDatabase.LastError, mtWarning, [mbOK], 0);
          end;
        end;
      end
      else
        LoopOpen := False;
    end;
  finally
    Dlg.Free;
    FUIState.CloseModal;
    if FEngine.MissionLoaded and (not WasPaused) then
      FSimThread.SetPaused(False);
  end;
end;

procedure TMainForm.ShowSaveLoadModal;
var
  Dlg: TForm;
  LblInfo: TLabel;
  EdtName: TEdit;
  Lst: TListBox;
  BtnSave, BtnLoad, BtnDel, BtnClose: TButton;
  Snap: PSimSnapshot;
  WasPaused, LoopOpen, LoadedNewMission: Boolean;
  Slots: TSaveSlotHeaderArray;
  Hdr: TSaveSlotHeader;
  JsonState, SlotName: string;
  Scen: TScenarioConfig;
  ModalRes, SelIdx, I: Integer;
begin
  if (FDatabase = nil) or (not FDatabase.IsOpen) then
  begin
    MessageDlg('Mission Archive', 'SQLite persistence database is unavailable.', mtWarning, [mbOK], 0);
    Exit;
  end;

  Snap := GetActiveSnapshot;
  WasPaused := (Snap = nil) or Snap^.Env.IsPaused;
  LoadedNewMission := False;
  if FEngine.MissionLoaded then
    FSimThread.SetPaused(True);
  FUIState.OpenModal(uisModalSaveLoad);

  Dlg := TForm.CreateNew(Self);
  try
    Dlg.Caption := 'MISSION ARCHIVE - SAVE / LOAD CHECKPOINTS';
    Dlg.Width := 680;
    Dlg.Height := 430;
    Dlg.Position := poMainFormCenter;
    Dlg.BorderStyle := bsDialog;
    Dlg.Color := TColor($002B211A);
    Dlg.Font.Name := 'Consolas';
    Dlg.Font.Color := TColor($00F2E6DA);
    Dlg.Font.Size := 9;

    LblInfo := TLabel.Create(Dlg);
    LblInfo.Parent := Dlg;
    LblInfo.Left := 16;
    LblInfo.Top := 14;
    LblInfo.Caption := 'NEW CHECKPOINT LABEL:';
    LblInfo.Font.Style := [fsBold];
    LblInfo.Font.Color := TColor($00E8C840);

    EdtName := TEdit.Create(Dlg);
    EdtName.Parent := Dlg;
    EdtName.Left := 16;
    EdtName.Top := 34;
    EdtName.Width := 460;
    EdtName.Color := TColor($001E1410);
    EdtName.Font.Color := TColor($00F2E6DA);
    if Snap <> nil then
      EdtName.Text := Format('%s - Sol %d %s',
        [string(FEngine.ActiveScenario.Id), Snap^.Env.CurrentSol, FormatSolTime(Snap^.Env.SolHour)])
    else
      EdtName.Text := 'Manual Checkpoint';

    BtnSave := TButton.Create(Dlg);
    BtnSave.Parent := Dlg;
    BtnSave.Caption := 'SAVE NEW SLOT';
    BtnSave.Left := 486;
    BtnSave.Top := 32;
    BtnSave.Width := 176;
    BtnSave.Height := 26;
    BtnSave.Enabled := FEngine.MissionLoaded and (Snap <> nil) and (Snap^.Outcome = moInProgress);
    BtnSave.ModalResult := mrYes;

    Lst := TListBox.Create(Dlg);
    Lst.Parent := Dlg;
    Lst.Left := 16;
    Lst.Top := 72;
    Lst.Width := Dlg.ClientWidth - 32;
    Lst.Height := 290;
    Lst.Color := TColor($001E1410);
    Lst.Font.Color := TColor($00F2E6DA);
    Lst.ItemHeight := 20;

    BtnLoad := TButton.Create(Dlg);
    BtnLoad.Parent := Dlg;
    BtnLoad.Caption := 'LOAD SELECTED';
    BtnLoad.Left := 16;
    BtnLoad.Top := 374;
    BtnLoad.Width := 160;
    BtnLoad.Height := 34;
    BtnLoad.ModalResult := mrOK;

    BtnDel := TButton.Create(Dlg);
    BtnDel.Parent := Dlg;
    BtnDel.Caption := 'DELETE SLOT';
    BtnDel.Left := 188;
    BtnDel.Top := 374;
    BtnDel.Width := 130;
    BtnDel.Height := 34;
    BtnDel.ModalResult := mrNo;

    BtnClose := TButton.Create(Dlg);
    BtnClose.Parent := Dlg;
    BtnClose.Caption := 'CLOSE';
    BtnClose.Left := Dlg.ClientWidth - 136;
    BtnClose.Top := 374;
    BtnClose.Width := 120;
    BtnClose.Height := 34;
    BtnClose.ModalResult := mrCancel;
    BtnClose.Cancel := True;

    LoopOpen := True;
    while LoopOpen do
    begin
      FDatabase.ListSaveSlots(Slots);
      Lst.Items.BeginUpdate;
      try
        Lst.Items.Clear;
        for I := 0 to Length(Slots) - 1 do
        begin
          Lst.Items.Add(Format('#%-3d | %-22s | Sol %d %s | Bat %4.0fWh | Int %3.0f%% | Prog %3.0f%%', [
            Slots[I].SlotId,
            Copy(string(Slots[I].SlotName), 1, 22),
            Slots[I].CurrentSol,
            FormatSolTime(Slots[I].CurrentHour),
            Slots[I].BatteryWh,
            Slots[I].ChassisIntegrityPct,
            Slots[I].PrimaryProgressPct
          ]));
        end;
      finally
        Lst.Items.EndUpdate;
      end;

      if Lst.Items.Count > 0 then
        Lst.ItemIndex := 0;

      BtnLoad.Enabled := (Length(Slots) > 0);
      BtnDel.Enabled := (Length(Slots) > 0);

      ModalRes := Dlg.ShowModal;
      case ModalRes of
        mrYes:
          begin
            SlotName := Trim(EdtName.Text);
            if SlotName = '' then
              SlotName := 'Manual Checkpoint';
            SaveCurrentMissionSlot(SlotName, False, 0);
            FAudio.PlaySFX(sfxUplinkTx, 0.80);
            RefreshMainMenuManifest;
          end;

        mrOK:
          begin
            SelIdx := Lst.ItemIndex;
            if (SelIdx >= 0) and (SelIdx < Length(Slots)) then
            begin
              if FDatabase.LoadGameSlot(Slots[SelIdx].SlotId, Hdr, JsonState) and
                 FConfig.FindScenarioById(Hdr.ScenarioId, Scen) then
              begin
                LoopOpen := False;
                LoadedNewMission := True;
                StartScenarioMission(Scen, True, Hdr.SlotId, JsonState);
              end;
            end;
          end;

        mrNo:
          begin
            SelIdx := Lst.ItemIndex;
            if (SelIdx >= 0) and (SelIdx < Length(Slots)) then
            begin
              FDatabase.DeleteSaveSlot(Slots[SelIdx].SlotId);
              PlayClickSFX;
              RefreshMainMenuManifest;
            end;
          end;
      else
        LoopOpen := False;
      end;
    end;
  finally
    Dlg.Free;
    if not LoadedNewMission then
    begin
      FUIState.CloseModal;
      if FEngine.MissionLoaded and (not WasPaused) then
        FSimThread.SetPaused(False);
    end;
  end;
end;

end.
