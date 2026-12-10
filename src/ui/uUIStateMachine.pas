unit uUIStateMachine;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Types,
  Math,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uCommandQueue,
  uTerrainMap,
  uRoverKinematics,
  uCommOrbiter,
  uViewportCamera,
  uMapRenderer;

type
  // High-level application & modal UI screens
  TAppUIState = (
    uisMainMenu,
    uisLoading,
    uisMissionActive,
    uisMissionPaused,
    uisModalBriefing,
    uisModalUpgrades,
    uisModalSaveLoad,
    uisMissionSummary
  );

  // Interactive tactical map canvas pointer modes
  TCanvasToolMode = (
    ctmSelect,
    ctmPlotWaypoint,
    ctmMeasure
  );

  TUIStateChangeEvent   = procedure(AOldState, ANewState: TAppUIState) of object;
  TToolModeChangeEvent  = procedure(AOldMode, ANewMode: TCanvasToolMode) of object;
  TInspectorUpdateEvent = procedure(const AData: TInspectorData) of object;

  { Central UI state machine, pointer interaction router, hit-tester, and
    control debouncer for the Main Thread.
    Coordinates screen transitions, tactical canvas click-vs-drag disambiguation,
    waypoint plotting previews, entity inspection, and debounced speed commands
    with zero heap allocations during live 60 FPS input events. }
  TUIStateMachine = class
  private
    FState: TAppUIState;
    FReturnState: TAppUIState;
    FToolMode: TCanvasToolMode;

    FInspector: TInspectorData;
    FInspectorDirty: Boolean;

    // Speed TrackBar debounce state (prevents flooding remote command queue on drag)
    FSpeedDebounceMs: Single;
    FSpeedPending: Boolean;
    FSpeedPendingMps: Single;
    FSpeedElapsedMs: Single;

    // Hover throttling to keep cursor route estimation fast on Win32 CPU
    FLastHoverWorld: TVec2f;
    FHasHoverPos: Boolean;
    FHoverDistM: Single;
    FHoverEstTimeSec: Single;
    FHoverEstEnergyWh: Single;
    FHoverMaxSlopeDeg: Single;

    FOnStateChanged: TUIStateChangeEvent;
    FOnToolModeChanged: TToolModeChangeEvent;
    FOnInspectorUpdated: TInspectorUpdateEvent;

    function IsModalState(AState: TAppUIState): Boolean; inline;
    function IsGameplayState(AState: TAppUIState): Boolean; inline;
    function ResolveRouteAnchorPos(const ASnap: TSimSnapshot;
      AQueue: TRoverCommandQueue): TVec2f;
    procedure PopulateTerrainMetrics(const ASnap: TSimSnapshot; ATerrain: TTerrainMap;
      AKinematics: TRoverKinematics; AQueue: TRoverCommandQueue;
      const AWorldPos: TVec2f; var AData: TInspectorData);
    procedure NotifyInspectorChanged; inline;
  public
    constructor Create;

    { Configures input debounce latency from app_settings.ini. }
    procedure Configure(ATrackbarDebounceMs: Integer);

    { Resets tool mode, selection inspector, and pending debounced inputs for a new mission. }
    procedure ResetForMission;

    // --- Application UI & Modal Screen Transitions ---
    function TransitionTo(ANewState: TAppUIState): Boolean;
    function OpenModal(AModalState: TAppUIState): Boolean;
    function CloseModal: Boolean;
    procedure SyncFromSimulationOutcome(AOutcome: TMissionOutcome; AIsPaused: Boolean);

    // --- Tactical Canvas Tool Mode Control ---
    procedure SetToolMode(AMode: TCanvasToolMode; ARenderer: TMapRenderer = nil);
    procedure ToggleWaypointMode(ARenderer: TMapRenderer = nil);

    // --- Debounced Continuous Control Input (Target Speed Slider) ---
    procedure StageTargetSpeed(ASpeedMps: Single);
    { Advances debounce timer; enqueues cmdSetSpeed once slider rests for DebounceMs.
      Returns True if a debounced command was emitted. }
    function TickDebounce(ARealDtSec: Single; AQueue: TRoverCommandQueue;
      ACommLatencySec: Single): Boolean;
    procedure CancelPendingSpeed; inline;

    // --- Tactical Map Pointer Routing (Left/Right Click, Pan Drag, Hover Preview) ---
    procedure HandleCanvasMouseDown(AScreenX, AScreenY: Integer; AIsLeftButton: Boolean;
      ACamera: TViewportCamera);

    { Handles mouse motion: pans camera when dragging past deadzone, or updates
      live route cost / danger slope preview when in Waypoint/Measure tool modes. }
    function HandleCanvasMouseMove(AScreenX, AScreenY: Integer;
      const ASnap: TSimSnapshot; ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
      AQueue: TRoverCommandQueue; ACamera: TViewportCamera;
      ARenderer: TMapRenderer): Boolean;

    { Handles mouse button release: distinguishes pan drags from tactical clicks.
      Returns True if a draft waypoint or selection state changed. }
    function HandleCanvasMouseUp(AScreenX, AScreenY: Integer; AIsLeftButton: Boolean;
      const ASnap: TSimSnapshot; ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
      AQueue: TRoverCommandQueue; ACamera: TViewportCamera;
      ARenderer: TMapRenderer; ATargetSpeedMps: Single): Boolean;

    procedure HandleCanvasMouseLeave(ARenderer: TMapRenderer); inline;

    { Performs prioritized screen-space hit-testing (Rover -> Site -> Hazard -> Waypoint -> Terrain)
      and refreshes FInspector and renderer selection reticle. }
    procedure InspectScreenPoint(AScreenX, AScreenY: Integer;
      const ASnap: TSimSnapshot; ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
      AQueue: TRoverCommandQueue; ACamera: TViewportCamera;
      ARenderer: TMapRenderer);

    { Refreshes dynamic metrics of the currently selected entity (e.g., rover telemetry,
      site upload status, or terrain shadow change) at throttled HUD cadence. }
    procedure RefreshSelectedInspector(const ASnap: TSimSnapshot;
      ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
      AQueue: TRoverCommandQueue);

    { Selects the rover directly and updates the inspector & reticle. }
    procedure SelectRover(const ASnap: TSimSnapshot; ATerrain: TTerrainMap;
      AKinematics: TRoverKinematics; AQueue: TRoverCommandQueue;
      ARenderer: TMapRenderer);

    { Clears active map selection. }
    procedure ClearSelection(ARenderer: TMapRenderer);

    function CanInteractWithMap: Boolean; inline;
    function IsModalOpen: Boolean; inline;

    property State: TAppUIState read FState;
    property ReturnState: TAppUIState read FReturnState;
    property ToolMode: TCanvasToolMode read FToolMode;
    property Inspector: TInspectorData read FInspector;
    property InspectorDirty: Boolean read FInspectorDirty write FInspectorDirty;

    property HoverDistM: Single read FHoverDistM;
    property HoverEstTimeSec: Single read FHoverEstTimeSec;
    property HoverEstEnergyWh: Single read FHoverEstEnergyWh;
    property HoverMaxSlopeDeg: Single read FHoverMaxSlopeDeg;

    property OnStateChanged: TUIStateChangeEvent read FOnStateChanged write FOnStateChanged;
    property OnToolModeChanged: TToolModeChangeEvent read FOnToolModeChanged write FOnToolModeChanged;
    property OnInspectorUpdated: TInspectorUpdateEvent read FOnInspectorUpdated write FOnInspectorUpdated;
  end;

implementation

const
  HIT_RADIUS_ROVER_PX    = 18;
  HIT_RADIUS_SITE_PX     = 16;
  HIT_RADIUS_HAZARD_PX   = 14;
  HIT_RADIUS_WAYPOINT_PX = 12;
  HOVER_RECALC_EPS_SQ    = 1.0; // Recalculate hover segment cost if cursor moved > 1 m

{ TUIStateMachine }

constructor TUIStateMachine.Create;
begin
  inherited Create;
  FState := uisMainMenu;
  FReturnState := uisMainMenu;
  FToolMode := ctmSelect;

  FillChar(FInspector, SizeOf(TInspectorData), 0);
  FInspector.SelectionType := selNone;
  FInspector.TargetIndex := -1;
  FInspectorDirty := False;

  FSpeedDebounceMs := TRACKBAR_DEBOUNCE_MS;
  FSpeedPending := False;
  FSpeedPendingMps := 0.15;
  FSpeedElapsedMs := 0.0;

  FLastHoverWorld := Vec2f(-1000.0, -1000.0);
  FHasHoverPos := False;
  FHoverDistM := 0.0;
  FHoverEstTimeSec := 0.0;
  FHoverEstEnergyWh := 0.0;
  FHoverMaxSlopeDeg := 0.0;
end;

procedure TUIStateMachine.Configure(ATrackbarDebounceMs: Integer);
begin
  FSpeedDebounceMs := Single(EnsureRange(ATrackbarDebounceMs, 50, 500));
end;

procedure TUIStateMachine.ResetForMission;
begin
  FToolMode := ctmSelect;
  FillChar(FInspector, SizeOf(TInspectorData), 0);
  FInspector.SelectionType := selNone;
  FInspector.TargetIndex := -1;
  FInspectorDirty := True;

  FSpeedPending := False;
  FSpeedElapsedMs := 0.0;
  FHasHoverPos := False;
  FHoverDistM := 0.0;
  FHoverEstTimeSec := 0.0;
  FHoverEstEnergyWh := 0.0;
  FHoverMaxSlopeDeg := 0.0;
end;

function TUIStateMachine.IsModalState(AState: TAppUIState): Boolean; inline;
begin
  Result := AState in [uisModalBriefing, uisModalUpgrades, uisModalSaveLoad];
end;

function TUIStateMachine.IsGameplayState(AState: TAppUIState): Boolean; inline;
begin
  Result := AState in [uisMissionActive, uisMissionPaused];
end;

function TUIStateMachine.CanInteractWithMap: Boolean; inline;
begin
  Result := FState in [uisMissionActive, uisMissionPaused];
end;

function TUIStateMachine.IsModalOpen: Boolean; inline;
begin
  Result := IsModalState(FState);
end;

function TUIStateMachine.TransitionTo(ANewState: TAppUIState): Boolean;
var
  OldState: TAppUIState;
begin
  Result := False;
  if FState = ANewState then
    Exit;

  OldState := FState;

  if IsModalState(ANewState) then
  begin
    if not IsModalState(OldState) then
      FReturnState := OldState;
  end
  else if not IsModalState(OldState) then
    FReturnState := OldState;

  FState := ANewState;
  if not IsGameplayState(FState) then
    FHasHoverPos := False;

  if Assigned(FOnStateChanged) then
    FOnStateChanged(OldState, FState);

  Result := True;
end;

function TUIStateMachine.OpenModal(AModalState: TAppUIState): Boolean;
begin
  if not IsModalState(AModalState) then
  begin
    Result := False;
    Exit;
  end;
  Result := TransitionTo(AModalState);
end;

function TUIStateMachine.CloseModal: Boolean;
begin
  if not IsModalState(FState) then
  begin
    Result := False;
    Exit;
  end;
  Result := TransitionTo(FReturnState);
end;

procedure TUIStateMachine.SyncFromSimulationOutcome(AOutcome: TMissionOutcome;
  AIsPaused: Boolean);
begin
  if not IsGameplayState(FState) then
    Exit;

  if AOutcome <> moInProgress then
    TransitionTo(uisMissionSummary)
  else if AIsPaused and (FState = uisMissionActive) then
    TransitionTo(uisMissionPaused)
  else if (not AIsPaused) and (FState = uisMissionPaused) then
    TransitionTo(uisMissionActive);
end;

procedure TUIStateMachine.SetToolMode(AMode: TCanvasToolMode;
  ARenderer: TMapRenderer);
var
  OldMode: TCanvasToolMode;
begin
  if FToolMode = AMode then
    Exit;

  OldMode := FToolMode;
  FToolMode := AMode;
  FHasHoverPos := False;

  if (FToolMode = ctmSelect) and (ARenderer <> nil) then
    ARenderer.SetHoverPreview(False, Vec2f(0.0, 0.0), Vec2f(0.0, 0.0), False);

  if Assigned(FOnToolModeChanged) then
    FOnToolModeChanged(OldMode, FToolMode);
end;

procedure TUIStateMachine.ToggleWaypointMode(ARenderer: TMapRenderer);
begin
  if FToolMode = ctmPlotWaypoint then
    SetToolMode(ctmSelect, ARenderer)
  else
    SetToolMode(ctmPlotWaypoint, ARenderer);
end;

procedure TUIStateMachine.StageTargetSpeed(ASpeedMps: Single);
begin
  FSpeedPendingMps := EnsureRange(ASpeedMps, ROVER_MIN_SPEED_MPS, ROVER_MAX_SPEED_MPS);
  FSpeedPending := True;
  FSpeedElapsedMs := 0.0;
end;

function TUIStateMachine.TickDebounce(ARealDtSec: Single;
  AQueue: TRoverCommandQueue; ACommLatencySec: Single): Boolean;
begin
  Result := False;
  if (not FSpeedPending) or (AQueue = nil) then
    Exit;

  FSpeedElapsedMs := FSpeedElapsedMs + (ARealDtSec * 1000.0);
  if FSpeedElapsedMs >= FSpeedDebounceMs then
  begin
    FSpeedPending := False;
    FSpeedElapsedMs := 0.0;
    AQueue.EnqueueImmediate(cmdSetSpeed, ACommLatencySec, 0, FSpeedPendingMps);
    Result := True;
  end;
end;

procedure TUIStateMachine.CancelPendingSpeed; inline;
begin
  FSpeedPending := False;
  FSpeedElapsedMs := 0.0;
end;

function TUIStateMachine.ResolveRouteAnchorPos(const ASnap: TSimSnapshot;
  AQueue: TRoverCommandQueue): TVec2f;
var
  I: Integer;
  DraftPos: TVec2f;
begin
  // Priority 1: Last staged draft waypoint (continuous multi-leg route chaining)
  if (AQueue <> nil) and AQueue.GetLastDraftWaypointPos(DraftPos) then
  begin
    Result := DraftPos;
    Exit;
  end;

  // Priority 2: Last active/queued/in-transit waypoint in snapshot
  for I := ASnap.CommandCount - 1 downto 0 do
  begin
    if (ASnap.Commands[I].CmdType = cmdMoveTo) and
       (ASnap.Commands[I].Status in [csExecuting, csQueued, csInTransit]) then
    begin
      Result := ASnap.Commands[I].TargetPos;
      Exit;
    end;
  end;

  // Priority 3: Current rover world position
  Result := GetInterpolatedRoverPos(ASnap);
end;

procedure TUIStateMachine.PopulateTerrainMetrics(const ASnap: TSimSnapshot;
  ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
  AQueue: TRoverCommandQueue; const AWorldPos: TVec2f;
  var AData: TInspectorData);
var
  AnchorPos: TVec2f;
  DistM, EstTime, EstWh, MaxSlope: Single;
begin
  AData.WorldPos := AWorldPos;
  AData.ElevationM := 0.0;
  AData.RelElevationM := 0.0;
  AData.SlopeDeg := 0.0;
  AData.Surface := tsCompactRegolith;
  AData.InShadow := False;
  AData.HasLOS := True;
  AData.EstEnergyWh := 0.0;
  AData.EstTimeSec := 0.0;

  if (ATerrain <> nil) and ATerrain.IsGenerated then
  begin
    AData.ElevationM := ATerrain.GetElevation(AWorldPos.X, AWorldPos.Y);
    AData.RelElevationM := AData.ElevationM - ASnap.Rover.ElevationM;
    AData.SlopeDeg := ATerrain.GetSlopeDeg(AWorldPos.X, AWorldPos.Y);
    AData.Surface := ATerrain.GetSurface(AWorldPos.X, AWorldPos.Y);
    AData.InShadow := ATerrain.IsPointInShadow(
      AWorldPos.X, AWorldPos.Y, ASnap.Env.SunAzimuthDeg, ASnap.Env.SunElevationDeg
    );
    AData.HasLOS := ATerrain.HasLineOfSight(
      AWorldPos.X, AWorldPos.Y, ASnap.Comm.OrbiterAzimuthDeg, ORBITER_NOMINAL_ELEV_DEG
    );

    if (AKinematics <> nil) and (AData.SelectionType <> selRover) then
    begin
      AnchorPos := ResolveRouteAnchorPos(ASnap, AQueue);
      AKinematics.EstimateSegmentCost(
        ATerrain,
        AnchorPos,
        AWorldPos,
        Max(ROVER_MIN_SPEED_MPS, ASnap.Rover.TargetSpeedMps),
        ASnap.Rover.ChassisIntegrityPct,
        DistM, EstTime, EstWh, MaxSlope
      );
      AData.EstTimeSec := EstTime;
      AData.EstEnergyWh := EstWh;
    end;
  end;
end;

procedure TUIStateMachine.NotifyInspectorChanged; inline;
begin
  FInspectorDirty := True;
  if Assigned(FOnInspectorUpdated) then
    FOnInspectorUpdated(FInspector);
end;

procedure TUIStateMachine.HandleCanvasMouseDown(AScreenX, AScreenY: Integer;
  AIsLeftButton: Boolean; ACamera: TViewportCamera);
begin
  if (not CanInteractWithMap) or (ACamera = nil) then
    Exit;

  // Begin click-vs-drag tracking on left button (or middle/right pan support)
  if AIsLeftButton then
    ACamera.BeginPointer(AScreenX, AScreenY);
end;

function TUIStateMachine.HandleCanvasMouseMove(AScreenX, AScreenY: Integer;
  const ASnap: TSimSnapshot; ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
  AQueue: TRoverCommandQueue; ACamera: TViewportCamera;
  ARenderer: TMapRenderer): Boolean;
var
  WorldPos, AnchorPos: TVec2f;
  DistSq: Single;
  IsDanger: Boolean;
begin
  Result := False;
  if (not CanInteractWithMap) or (ACamera = nil) then
    Exit;

  // 1. Active pointer drag -> pan tactical camera
  if ACamera.IsPointerDown then
  begin
    if ACamera.MovePointer(AScreenX, AScreenY) then
    begin
      if ARenderer <> nil then
        ARenderer.SetHoverPreview(False, Vec2f(0.0, 0.0), Vec2f(0.0, 0.0), False);
      Result := True;
      Exit;
    end;
  end;

  // 2. Live hover preview when plotting waypoints or measuring terrain routes
  if FToolMode in [ctmPlotWaypoint, ctmMeasure] then
  begin
    WorldPos := ACamera.ScreenToWorld(AScreenX, AScreenY);
    if (ATerrain = nil) or (not ATerrain.IsValidCoord(WorldPos.X, WorldPos.Y)) then
    begin
      if ARenderer <> nil then
        ARenderer.SetHoverPreview(False, Vec2f(0.0, 0.0), Vec2f(0.0, 0.0), False);
      Exit;
    end;

    DistSq := Sqr(WorldPos.X - FLastHoverWorld.X) + Sqr(WorldPos.Y - FLastHoverWorld.Y);
    if (not FHasHoverPos) or (DistSq >= HOVER_RECALC_EPS_SQ) then
    begin
      FLastHoverWorld := WorldPos;
      FHasHoverPos := True;
      AnchorPos := ResolveRouteAnchorPos(ASnap, AQueue);

      if (AKinematics <> nil) and ATerrain.IsGenerated then
      begin
        AKinematics.EstimateSegmentCost(
          ATerrain,
          AnchorPos,
          WorldPos,
          Max(ROVER_MIN_SPEED_MPS, ASnap.Rover.TargetSpeedMps),
          ASnap.Rover.ChassisIntegrityPct,
          FHoverDistM,
          FHoverEstTimeSec,
          FHoverEstEnergyWh,
          FHoverMaxSlopeDeg
        );
      end
      else
      begin
        FHoverDistM := Vec2fDist(AnchorPos, WorldPos);
        FHoverEstTimeSec := FHoverDistM / Max(ROVER_MIN_SPEED_MPS, ASnap.Rover.TargetSpeedMps);
        FHoverEstEnergyWh := 0.0;
        FHoverMaxSlopeDeg := 0.0;
      end;

      IsDanger := FHoverMaxSlopeDeg >= SLOPE_HIGH_SLIP_DEG;
      if ARenderer <> nil then
        ARenderer.SetHoverPreview(True, AnchorPos, WorldPos, IsDanger);
      Result := True;
    end;
  end;
end;

function TUIStateMachine.HandleCanvasMouseUp(AScreenX, AScreenY: Integer;
  AIsLeftButton: Boolean; const ASnap: TSimSnapshot; ATerrain: TTerrainMap;
  AKinematics: TRoverKinematics; AQueue: TRoverCommandQueue;
  ACamera: TViewportCamera; ARenderer: TMapRenderer;
  ATargetSpeedMps: Single): Boolean;
var
  WasDragging: Boolean;
  WorldPos, AnchorPos: TVec2f;
  DistM, EstTime, EstWh, MaxSlope: Single;
  CmdId: Integer;
begin
  Result := False;
  if (not CanInteractWithMap) or (ACamera = nil) then
    Exit;

  if not AIsLeftButton then
  begin
    // Right-click in Waypoint Mode undoes the last draft waypoint (or exits tool mode if none)
    if FToolMode = ctmPlotWaypoint then
    begin
      if (AQueue <> nil) and AQueue.RemoveLastDraft then
      begin
        FHasHoverPos := False;
        if ARenderer <> nil then
          ARenderer.InvalidateOverlay;
        Result := True;
      end
      else
        SetToolMode(ctmSelect, ARenderer);
    end
    else if FToolMode = ctmMeasure then
      SetToolMode(ctmSelect, ARenderer);
    Exit;
  end;

  WasDragging := ACamera.EndPointer;
  if WasDragging then
    Exit;

  // Clean left-click (did not cross pan deadzone)
  WorldPos := ACamera.ScreenToWorld(AScreenX, AScreenY);
  if (ATerrain <> nil) and (not ATerrain.IsValidCoord(WorldPos.X, WorldPos.Y)) then
    Exit;

  if FToolMode = ctmPlotWaypoint then
  begin
    if AQueue <> nil then
    begin
      AnchorPos := ResolveRouteAnchorPos(ASnap, AQueue);
      if (AKinematics <> nil) and (ATerrain <> nil) and ATerrain.IsGenerated then
        AKinematics.EstimateSegmentCost(
          ATerrain, AnchorPos, WorldPos,
          EnsureRange(ATargetSpeedMps, ROVER_MIN_SPEED_MPS, ROVER_MAX_SPEED_MPS),
          ASnap.Rover.ChassisIntegrityPct,
          DistM, EstTime, EstWh, MaxSlope
        )
      else
      begin
        DistM := Vec2fDist(AnchorPos, WorldPos);
        EstTime := DistM / Max(ROVER_MIN_SPEED_MPS, ATargetSpeedMps);
        EstWh := 0.0;
      end;

      CmdId := AQueue.AddDraftWaypoint(WorldPos, ATargetSpeedMps, EstWh, EstTime);
      if CmdId > 0 then
      begin
        FHasHoverPos := False;
        InspectScreenPoint(AScreenX, AScreenY, ASnap, ATerrain, AKinematics, AQueue, ACamera, ARenderer);
        if ARenderer <> nil then
          ARenderer.InvalidateOverlay;
        Result := True;
      end;
    end;
    Exit;
  end;

  // Select / Inspect or Measure click updates inspector panel and selection reticle
  InspectScreenPoint(AScreenX, AScreenY, ASnap, ATerrain, AKinematics, AQueue, ACamera, ARenderer);
  Result := True;
end;

procedure TUIStateMachine.HandleCanvasMouseLeave(ARenderer: TMapRenderer); inline;
begin
  FHasHoverPos := False;
  if ARenderer <> nil then
    ARenderer.SetHoverPreview(False, Vec2f(0.0, 0.0), Vec2f(0.0, 0.0), False);
end;

procedure TUIStateMachine.InspectScreenPoint(AScreenX, AScreenY: Integer;
  const ASnap: TSimSnapshot; ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
  AQueue: TRoverCommandQueue; ACamera: TViewportCamera;
  ARenderer: TMapRenderer);
var
  RoverPos, WorldPos: TVec2f;
  Pt: TPoint;
  I, BestIdx, DistSq, BestDistSq: Integer;
  Data: TInspectorData;
begin
  if ACamera = nil then
    Exit;

  FillChar(Data, SizeOf(TInspectorData), 0);
  Data.SelectionType := selNone;
  Data.TargetIndex := -1;

  // Priority 1: Rover Chassis Hit-Test
  RoverPos := GetInterpolatedRoverPos(ASnap);
  Pt := ACamera.WorldToScreen(RoverPos);
  DistSq := Sqr(AScreenX - Pt.X) + Sqr(AScreenY - Pt.Y);
  if DistSq <= Sqr(HIT_RADIUS_ROVER_PX) then
  begin
    Data.SelectionType := selRover;
    Data.TargetIndex := 0;
    Data.Title := 'RC-6X PATHFINDER ROVER';
    PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, RoverPos, Data);
    Data.ScienceLabel := Format('Mem %.0f / %.0f MB', [ASnap.Rover.StoredDataMB, ASnap.Rover.MaxDataMB]);
    Data.DataSizeMB := ASnap.Rover.StoredDataMB;

    FInspector := Data;
    if ARenderer <> nil then
      ARenderer.SetSelection(selRover, 0, RoverPos);
    NotifyInspectorChanged;
    Exit;
  end;

  // Priority 2: Science Target Site Hit-Test
  BestIdx := -1;
  BestDistSq := Sqr(HIT_RADIUS_SITE_PX);
  for I := 0 to ASnap.SiteCount - 1 do
  begin
    Pt := ACamera.WorldToScreen(ASnap.Sites[I].Pos);
    DistSq := Sqr(AScreenX - Pt.X) + Sqr(AScreenY - Pt.Y);
    if DistSq <= BestDistSq then
    begin
      BestDistSq := DistSq;
      BestIdx := I;
    end;
  end;

  if BestIdx >= 0 then
  begin
    Data.SelectionType := selScienceSite;
    Data.TargetIndex := BestIdx;
    Data.Title := ASnap.Sites[BestIdx].Name;
    PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, ASnap.Sites[BestIdx].Pos, Data);

    if ASnap.Sites[BestIdx].IsUploaded then
      Data.ScienceLabel := string(ASnap.Sites[BestIdx].SampleType) + ' [UPLOADED]'
    else if ASnap.Sites[BestIdx].IsCollected then
      Data.ScienceLabel := string(ASnap.Sites[BestIdx].SampleType) + ' [BUFFERED]'
    else if ASnap.Sites[BestIdx].DrillRequired then
      Data.ScienceLabel := string(ASnap.Sites[BestIdx].SampleType) + ' (DRILL)'
    else
      Data.ScienceLabel := string(ASnap.Sites[BestIdx].SampleType) + ' (SCAN)';

    Data.DataSizeMB := ASnap.Sites[BestIdx].DataSizeMB;

    FInspector := Data;
    if ARenderer <> nil then
      ARenderer.SetSelection(selScienceSite, BestIdx, ASnap.Sites[BestIdx].Pos);
    NotifyInspectorChanged;
    Exit;
  end;

  // Priority 3: Detected Hidden Hazard Hit-Test
  BestIdx := -1;
  BestDistSq := Sqr(HIT_RADIUS_HAZARD_PX);
  for I := 0 to ASnap.HazardCount - 1 do
  begin
    if not ASnap.Hazards[I].Detected then
      Continue;
    Pt := ACamera.WorldToScreen(ASnap.Hazards[I].Pos);
    DistSq := Sqr(AScreenX - Pt.X) + Sqr(AScreenY - Pt.Y);
    if DistSq <= BestDistSq then
    begin
      BestDistSq := DistSq;
      BestIdx := I;
    end;
  end;

  if BestIdx >= 0 then
  begin
    Data.SelectionType := selHazard;
    Data.TargetIndex := BestIdx;
    if ASnap.Hazards[BestIdx].Kind = htHiddenRock then
    begin
      Data.Title := 'DETECTED BOULDER HAZARD';
      Data.ScienceLabel := 'Risk: -12% Chassis Impact';
    end
    else
    begin
      Data.Title := 'SOFT SAND POCKET';
      Data.ScienceLabel := 'Risk: +60% Slip Spike';
    end;
    PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, ASnap.Hazards[BestIdx].Pos, Data);

    FInspector := Data;
    if ARenderer <> nil then
      ARenderer.SetSelection(selHazard, BestIdx, ASnap.Hazards[BestIdx].Pos);
    NotifyInspectorChanged;
    Exit;
  end;

  // Priority 4: Active / Queued / Draft Waypoint Hit-Test
  BestIdx := -1;
  BestDistSq := Sqr(HIT_RADIUS_WAYPOINT_PX);
  for I := 0 to ASnap.CommandCount - 1 do
  begin
    if (ASnap.Commands[I].CmdType <> cmdMoveTo) or
       (not (ASnap.Commands[I].Status in [csDraft, csInTransit, csQueued, csExecuting])) then
      Continue;
    Pt := ACamera.WorldToScreen(ASnap.Commands[I].TargetPos);
    DistSq := Sqr(AScreenX - Pt.X) + Sqr(AScreenY - Pt.Y);
    if DistSq <= BestDistSq then
    begin
      BestDistSq := DistSq;
      BestIdx := I;
    end;
  end;

  if BestIdx >= 0 then
  begin
    Data.SelectionType := selWaypoint;
    Data.TargetIndex := ASnap.Commands[BestIdx].CmdId;
    Data.Title := Format('WAYPOINT #%d (%s)',
      [ASnap.Commands[BestIdx].CmdId, CommandStatusToStr(ASnap.Commands[BestIdx].Status)]);
    PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, ASnap.Commands[BestIdx].TargetPos, Data);
    Data.ScienceLabel := Format('Speed %.2f m/s', [ASnap.Commands[BestIdx].TargetSpeedMps]);

    FInspector := Data;
    if ARenderer <> nil then
      ARenderer.SetSelection(selWaypoint, Data.TargetIndex, ASnap.Commands[BestIdx].TargetPos);
    NotifyInspectorChanged;
    Exit;
  end;

  // Priority 5: Arbitrary Planetary Terrain Cell Inspection
  WorldPos := ACamera.ScreenToWorld(AScreenX, AScreenY);
  WorldPos.X := EnsureRange(WorldPos.X, 0.0, MAP_MAX_COORD);
  WorldPos.Y := EnsureRange(WorldPos.Y, 0.0, MAP_MAX_COORD);

  Data.SelectionType := selTerrain;
  Data.TargetIndex := -1;
  Data.Title := Format('TERRAIN (%.0f, %.0f)', [WorldPos.X, WorldPos.Y]);
  PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, WorldPos, Data);
  Data.ScienceLabel := 'No Geology Target';

  FInspector := Data;
  if ARenderer <> nil then
    ARenderer.SetSelection(selTerrain, -1, WorldPos);
  NotifyInspectorChanged;
end;

procedure TUIStateMachine.RefreshSelectedInspector(const ASnap: TSimSnapshot;
  ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
  AQueue: TRoverCommandQueue);
var
  Idx: Integer;
  Pos: TVec2f;
begin
  case FInspector.SelectionType of
    selNone:
      Exit;

    selRover:
      begin
        Pos := GetInterpolatedRoverPos(ASnap);
        PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, Pos, FInspector);
        FInspector.ScienceLabel := Format('Mem %.0f / %.0f MB', [ASnap.Rover.StoredDataMB, ASnap.Rover.MaxDataMB]);
        FInspector.DataSizeMB := ASnap.Rover.StoredDataMB;
      end;

    selScienceSite:
      begin
        Idx := FInspector.TargetIndex;
        if (Idx >= 0) and (Idx < ASnap.SiteCount) then
        begin
          PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, ASnap.Sites[Idx].Pos, FInspector);
          if ASnap.Sites[Idx].IsUploaded then
            FInspector.ScienceLabel := string(ASnap.Sites[Idx].SampleType) + ' [UPLOADED]'
          else if ASnap.Sites[Idx].IsCollected then
            FInspector.ScienceLabel := string(ASnap.Sites[Idx].SampleType) + ' [BUFFERED]'
          else if ASnap.Sites[Idx].DrillRequired then
            FInspector.ScienceLabel := string(ASnap.Sites[Idx].SampleType) + ' (DRILL)'
          else
            FInspector.ScienceLabel := string(ASnap.Sites[Idx].SampleType) + ' (SCAN)';
        end;
      end;

    selHazard, selWaypoint, selTerrain:
      begin
        PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, FInspector.WorldPos, FInspector);
      end;
  end;

  FInspectorDirty := True;
end;

procedure TUIStateMachine.SelectRover(const ASnap: TSimSnapshot;
  ATerrain: TTerrainMap; AKinematics: TRoverKinematics;
  AQueue: TRoverCommandQueue; ARenderer: TMapRenderer);
var
  Pos: TVec2f;
begin
  Pos := GetInterpolatedRoverPos(ASnap);
  FillChar(FInspector, SizeOf(TInspectorData), 0);
  FInspector.SelectionType := selRover;
  FInspector.TargetIndex := 0;
  FInspector.Title := 'RC-6X PATHFINDER ROVER';
  PopulateTerrainMetrics(ASnap, ATerrain, AKinematics, AQueue, Pos, FInspector);
  FInspector.ScienceLabel := Format('Mem %.0f / %.0f MB', [ASnap.Rover.StoredDataMB, ASnap.Rover.MaxDataMB]);
  FInspector.DataSizeMB := ASnap.Rover.StoredDataMB;

  if ARenderer <> nil then
    ARenderer.SetSelection(selRover, 0, Pos);
  NotifyInspectorChanged;
end;

procedure TUIStateMachine.ClearSelection(ARenderer: TMapRenderer);
begin
  FillChar(FInspector, SizeOf(TInspectorData), 0);
  FInspector.SelectionType := selNone;
  FInspector.TargetIndex := -1;
  if ARenderer <> nil then
    ARenderer.SetSelection(selNone, -1, Vec2f(0.0, 0.0));
  NotifyInspectorChanged;
end;

end.

