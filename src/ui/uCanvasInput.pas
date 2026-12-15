unit uCanvasInput;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Types,
  Math,
  Controls,
  LCLType,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uSimEngine,
  uViewportCamera,
  uMapRenderer,
  uUIStateMachine,
  uAudioManager;

type
  TCanvasInputNotifyEvent = procedure of object;

  { Dedicated tactical viewport mouse, wheel, and keyboard input controller.
    Translates LCL pointer & hotkey events into camera pan/zoom, waypoint plotting,
    entity inspection, and immediate subsystem shortcuts with dirty-checked cursor
    updates and zero per-event heap allocations on Win32. }
  TCanvasInputController = class
  private
    FTargetControl: TControl;
    FEngine: TSimEngine;
    FCamera: TViewportCamera;
    FRenderer: TMapRenderer;
    FUIState: TUIStateMachine;
    FAudio: TAudioManager;

    FTargetSpeedMps: Single;
    FLastCursor: TCursor;

    // Middle-button pan state (allows panning during Waypoint/Measure modes without cancelling)
    FMiddlePanning: Boolean;
    FLastMidX: Integer;
    FLastMidY: Integer;

    // Live cursor tracking for status bar coordinates & cursor-anchored keyboard zoom
    FMouseInside: Boolean;
    FLastMouseX: Integer;
    FLastMouseY: Integer;
    FHoverWorldPos: TVec2f;
    FHasHoverWorld: Boolean;

    // Bitmask for smooth frame-rate-independent arrow-key panning (bits: 0=L, 1=R, 2=U, 3=D)
    FPanKeyMask: Byte;
    FFastPanHeld: Boolean;

    FOnQueueMutated: TCanvasInputNotifyEvent;
    FOnCameraChanged: TCanvasInputNotifyEvent;
    FOnLayersChanged: TCanvasInputNotifyEvent;
    FOnPlaybackChanged: TCanvasInputNotifyEvent;

    procedure ApplyCursor(ACursor: TCursor); inline;
    procedure RefreshCursor; inline;
    function AcquireSnapshot: PSimSnapshot; inline;
    procedure NotifyQueueMutated; inline;
    procedure NotifyCameraChanged; inline;
    procedure NotifyLayersChanged; inline;
    procedure NotifyPlaybackChanged; inline;
  public
    constructor Create;

    { Binds core simulation, camera, rendering, UI state, and optional audio references. }
    procedure Bind(ATargetControl: TControl; AEngine: TSimEngine;
      ACamera: TViewportCamera; ARenderer: TMapRenderer;
      AUIState: TUIStateMachine; AAudio: TAudioManager = nil);

    { Resets active drags, cursor state, and held keyboard pan keys (call on focus loss). }
    procedure ResetInputState;

    // --- LCL PaintBox Mouse & Wheel Event Handlers ---
    procedure HandleMouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure HandleMouseMove(Shift: TShiftState; X, Y: Integer);
    procedure HandleMouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure HandleMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      const MousePos: TPoint; var Handled: Boolean);
    procedure HandleMouseLeave;
    procedure HandleDoubleClick;

    // --- Form-Level Keyboard Hotkeys & Continuous Camera Panning ---
    { Processes tactical hotkeys and arrow pan presses. Returns True if key was consumed. }
    function HandleKeyDown(var Key: Word; Shift: TShiftState): Boolean;
    { Releases held arrow pan keys. }
    procedure HandleKeyUp(var Key: Word; Shift: TShiftState);
    { Applies smooth keyboard camera panning inside the 60 FPS frame tick.
      Returns True if camera position changed. }
    function UpdateContinuousPan(ARealDtSec: Single): Boolean;

    property TargetSpeedMps: Single read FTargetSpeedMps write FTargetSpeedMps;
    property MouseInside: Boolean read FMouseInside;
    property HoverWorldPos: TVec2f read FHoverWorldPos;
    property HasHoverWorld: Boolean read FHasHoverWorld;

    property OnQueueMutated: TCanvasInputNotifyEvent read FOnQueueMutated write FOnQueueMutated;
    property OnCameraChanged: TCanvasInputNotifyEvent read FOnCameraChanged write FOnCameraChanged;
    property OnLayersChanged: TCanvasInputNotifyEvent read FOnLayersChanged write FOnLayersChanged;
    property OnPlaybackChanged: TCanvasInputNotifyEvent read FOnPlaybackChanged write FOnPlaybackChanged;
  end;

implementation

const
  PAN_BIT_LEFT      = 1 shl 0;
  PAN_BIT_RIGHT     = 1 shl 1;
  PAN_BIT_UP        = 1 shl 2;
  PAN_BIT_DOWN      = 1 shl 3;
  KEY_PAN_SPEED_PX  = 460.0; // Base smooth keyboard pan speed (screen px/sec)
  KEY_PAN_FAST_MULT = 2.0;   // Shift-accelerated keyboard pan multiplier

  WARP_HOTKEY_STEPS: array[1..4] of Integer = (1, 5, 20, 60);

{ TCanvasInputController }

constructor TCanvasInputController.Create;
begin
  inherited Create;
  FTargetControl := nil;
  FEngine := nil;
  FCamera := nil;
  FRenderer := nil;
  FUIState := nil;
  FAudio := nil;

  FTargetSpeedMps := 0.15;
  FLastCursor := crDefault;

  FMiddlePanning := False;
  FLastMidX := 0;
  FLastMidY := 0;

  FMouseInside := False;
  FLastMouseX := 0;
  FLastMouseY := 0;
  FHoverWorldPos := Vec2f(0.0, 0.0);
  FHasHoverWorld := False;

  FPanKeyMask := 0;
  FFastPanHeld := False;
end;

procedure TCanvasInputController.Bind(ATargetControl: TControl; AEngine: TSimEngine;
  ACamera: TViewportCamera; ARenderer: TMapRenderer;
  AUIState: TUIStateMachine; AAudio: TAudioManager);
begin
  FTargetControl := ATargetControl;
  FEngine := AEngine;
  FCamera := ACamera;
  FRenderer := ARenderer;
  FUIState := AUIState;
  FAudio := AAudio;
  ResetInputState;
end;

procedure TCanvasInputController.ApplyCursor(ACursor: TCursor); inline;
begin
  if (FTargetControl = nil) or (FLastCursor = ACursor) then
    Exit;
  FLastCursor := ACursor;
  FTargetControl.Cursor := ACursor;
end;

procedure TCanvasInputController.RefreshCursor; inline;
begin
  if FMiddlePanning or ((FCamera <> nil) and FCamera.IsDragging) then
    ApplyCursor(crSizeAll)
  else if (FUIState <> nil) and (FUIState.ToolMode in [ctmPlotWaypoint, ctmMeasure]) then
    ApplyCursor(crCross)
  else
    ApplyCursor(crDefault);
end;

function TCanvasInputController.AcquireSnapshot: PSimSnapshot; inline;
begin
  if (FEngine <> nil) and FEngine.MissionLoaded then
    Result := FEngine.SnapshotBuffer.GetCurrentFront
  else
    Result := nil;
end;

procedure TCanvasInputController.NotifyQueueMutated; inline;
begin
  if FEngine <> nil then
    FEngine.RequestSnapshotRefresh;
  if Assigned(FOnQueueMutated) then
    FOnQueueMutated();
end;

procedure TCanvasInputController.NotifyCameraChanged; inline;
begin
  if Assigned(FOnCameraChanged) then
    FOnCameraChanged();
end;

procedure TCanvasInputController.NotifyLayersChanged; inline;
begin
  if Assigned(FOnLayersChanged) then
    FOnLayersChanged();
end;

procedure TCanvasInputController.NotifyPlaybackChanged; inline;
begin
  if Assigned(FOnPlaybackChanged) then
    FOnPlaybackChanged();
end;

procedure TCanvasInputController.ResetInputState;
begin
  FMiddlePanning := False;
  FPanKeyMask := 0;
  FFastPanHeld := False;
  FMouseInside := False;
  FHasHoverWorld := False;

  if FCamera <> nil then
    FCamera.CancelPointer;
  if FUIState <> nil then
    FUIState.HandleCanvasMouseLeave(FRenderer);

  RefreshCursor;
end;

procedure TCanvasInputController.HandleMouseDown(Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  FMouseInside := True;
  FLastMouseX := X;
  FLastMouseY := Y;

  if (FUIState = nil) or (FCamera = nil) or (not FUIState.CanInteractWithMap) then
    Exit;

  case Button of
    mbLeft:
      begin
        FUIState.HandleCanvasMouseDown(X, Y, True, FCamera);
      end;

    mbMiddle:
      begin
        FMiddlePanning := True;
        FLastMidX := X;
        FLastMidY := Y;
        FCamera.FollowRover := False;
        if FRenderer <> nil then
          FRenderer.SetHoverPreview(False, Vec2f(0.0, 0.0), Vec2f(0.0, 0.0), False);
      end;

    mbRight:
      begin
        FUIState.HandleCanvasMouseDown(X, Y, False, FCamera);
      end;
  end;

  RefreshCursor;
end;

procedure TCanvasInputController.HandleMouseMove(Shift: TShiftState; X, Y: Integer);
var
  Snap: PSimSnapshot;
  DX, DY: Integer;
  WorldPt: TVec2f;
begin
  FMouseInside := True;
  FLastMouseX := X;
  FLastMouseY := Y;

  if (FUIState = nil) or (FCamera = nil) or (not FUIState.CanInteractWithMap) then
    Exit;

  // Update live world coordinates under cursor for HUD status display
  WorldPt := FCamera.ScreenToWorld(X, Y);
  if (FEngine <> nil) and FEngine.Terrain.IsValidCoord(WorldPt.X, WorldPt.Y) then
  begin
    FHoverWorldPos := WorldPt;
    FHasHoverWorld := True;
  end
  else
    FHasHoverWorld := False;

  // Dedicated middle-button pan (non-destructive across all canvas tool modes)
  if FMiddlePanning then
  begin
    DX := X - FLastMidX;
    DY := Y - FLastMidY;
    FLastMidX := X;
    FLastMidY := Y;
    if (DX <> 0) or (DY <> 0) then
    begin
      FCamera.PanByScreenDelta(DX, DY);
      NotifyCameraChanged;
    end;
    RefreshCursor;
    Exit;
  end;

  Snap := AcquireSnapshot;
  if Snap = nil then
    Exit;

  if FUIState.HandleCanvasMouseMove(
    X, Y, Snap^, FEngine.Terrain, FEngine.Kinematics,
    FEngine.CommandQueue, FCamera, FRenderer) then
  begin
    if FCamera.IsDragging then
      NotifyCameraChanged;
  end;

  RefreshCursor;
end;

procedure TCanvasInputController.HandleMouseUp(Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  Snap: PSimSnapshot;
  Changed: Boolean;
  EffSpeed: Single;
begin
  FLastMouseX := X;
  FLastMouseY := Y;

  if Button = mbMiddle then
  begin
    FMiddlePanning := False;
    RefreshCursor;
    Exit;
  end;

  if (FUIState = nil) or (FCamera = nil) or (not FUIState.CanInteractWithMap) then
  begin
    RefreshCursor;
    Exit;
  end;

  Snap := AcquireSnapshot;
  if Snap = nil then
  begin
    RefreshCursor;
    Exit;
  end;

  EffSpeed := EnsureRange(FTargetSpeedMps, ROVER_MIN_SPEED_MPS, ROVER_MAX_SPEED_MPS);
  Changed := FUIState.HandleCanvasMouseUp(
    X, Y, Button = mbLeft, Snap^, FEngine.Terrain, FEngine.Kinematics,
    FEngine.CommandQueue, FCamera, FRenderer, EffSpeed
  );

  if Changed then
  begin
    if FAudio <> nil then
      FAudio.PlaySFX(sfxUIClick, 0.75);
    NotifyQueueMutated;
  end;

  RefreshCursor;
end;

procedure TCanvasInputController.HandleMouseWheel(Shift: TShiftState;
  WheelDelta: Integer; const MousePos: TPoint; var Handled: Boolean);
var
  Step: Integer;
begin
  Handled := False;
  if (FUIState = nil) or (FCamera = nil) or (not FUIState.CanInteractWithMap) then
    Exit;
  if WheelDelta = 0 then
    Exit;

  if WheelDelta > 0 then
    Step := 1
  else
    Step := -1;

  if FCamera.ZoomAtScreenPoint(Step, MousePos.X, MousePos.Y) then
    NotifyCameraChanged;

  Handled := True;
end;

procedure TCanvasInputController.HandleMouseLeave;
begin
  FMouseInside := False;
  FHasHoverWorld := False;
  FMiddlePanning := False;

  if FCamera <> nil then
    FCamera.CancelPointer;
  if FUIState <> nil then
    FUIState.HandleCanvasMouseLeave(FRenderer);

  ApplyCursor(crDefault);
end;

procedure TCanvasInputController.HandleDoubleClick;
var
  Snap: PSimSnapshot;
begin
  if (FUIState = nil) or (FCamera = nil) or (not FUIState.CanInteractWithMap) then
    Exit;

  // Double-click in Select mode centers and smoothly follows the rover if selected,
  // or zooms in smoothly at the double-clicked terrain location
  if FUIState.ToolMode <> ctmSelect then
    Exit;

  Snap := AcquireSnapshot;
  if Snap = nil then
    Exit;

  if FUIState.Inspector.SelectionType = selRover then
  begin
    FCamera.FollowRover := True;
    FCamera.CenterOn(GetInterpolatedRoverPos(Snap^));
    NotifyCameraChanged;
  end
  else if FCamera.ZoomIn(FLastMouseX, FLastMouseY) then
    NotifyCameraChanged;
end;

function TCanvasInputController.HandleKeyDown(var Key: Word;
  Shift: TShiftState): Boolean;
var
  Snap: PSimSnapshot;
  AnchorX, AnchorY, WarpIdx, SentCount: Integer;
  NewLidarInt: Integer;
begin
  Result := False;
  if FUIState = nil then
    Exit;

  if ssShift in Shift then
    FFastPanHeld := True;

  // Escape always closes active modals first
  if FUIState.IsModalOpen then
  begin
    if Key = VK_ESCAPE then
    begin
      FUIState.CloseModal;
      if FAudio <> nil then
        FAudio.PlaySFX(sfxUIClick, 0.70);
      Key := 0;
      Result := True;
    end;
    Exit;
  end;

  if not FUIState.CanInteractWithMap then
    Exit;

  // Arrow keys drive smooth continuous camera panning
  case Key of
    VK_LEFT:
      begin
        FPanKeyMask := FPanKeyMask or PAN_BIT_LEFT;
        Key := 0;
        Result := True;
        Exit;
      end;
    VK_RIGHT:
      begin
        FPanKeyMask := FPanKeyMask or PAN_BIT_RIGHT;
        Key := 0;
        Result := True;
        Exit;
      end;
    VK_UP:
      begin
        FPanKeyMask := FPanKeyMask or PAN_BIT_UP;
        Key := 0;
        Result := True;
        Exit;
      end;
    VK_DOWN:
      begin
        FPanKeyMask := FPanKeyMask or PAN_BIT_DOWN;
        Key := 0;
        Result := True;
        Exit;
      end;
  end;

  Snap := AcquireSnapshot;
  if Snap = nil then
    Exit;

  // Ignore letter hotkeys when Ctrl or Alt modifier is held (reserved for menu shortcuts)
  if (ssCtrl in Shift) or (ssAlt in Shift) then
    Exit;

  case Key of
    // Simulation Playback: Pause/Resume & Time Warp (1x, 5x, 20x, 60x)
    VK_SPACE:
      begin
        FEngine.SetPaused(not Snap^.Env.IsPaused);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxUIClick, 0.80);
        NotifyPlaybackChanged;
        Key := 0;
        Result := True;
      end;

    VK_1..VK_4:
      begin
        WarpIdx := Integer(Key - VK_1) + 1;
        FEngine.SetTimeWarp(WARP_HOTKEY_STEPS[WarpIdx]);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxUIClick, 0.75);
        NotifyPlaybackChanged;
        Key := 0;
        Result := True;
      end;

    // Camera Zoom & Center/Follow Shortcuts
    VK_ADD, VK_OEM_PLUS:
      begin
        if FCamera <> nil then
        begin
          if FMouseInside then
          begin
            AnchorX := FLastMouseX;
            AnchorY := FLastMouseY;
          end
          else
          begin
            AnchorX := FCamera.ViewportWidth div 2;
            AnchorY := FCamera.ViewportHeight div 2;
          end;
          if FCamera.ZoomIn(AnchorX, AnchorY) then
            NotifyCameraChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_SUBTRACT, VK_OEM_MINUS:
      begin
        if FCamera <> nil then
        begin
          if FMouseInside then
          begin
            AnchorX := FLastMouseX;
            AnchorY := FLastMouseY;
          end
          else
          begin
            AnchorX := FCamera.ViewportWidth div 2;
            AnchorY := FCamera.ViewportHeight div 2;
          end;
          if FCamera.ZoomOut(AnchorX, AnchorY) then
            NotifyCameraChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_0, VK_NUMPAD0:
      begin
        if FCamera <> nil then
        begin
          FCamera.ResetZoom;
          NotifyCameraChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_C, VK_HOME:
      begin
        if FCamera <> nil then
        begin
          FCamera.CenterOn(GetInterpolatedRoverPos(Snap^));
          FUIState.SelectRover(Snap^, FEngine.Terrain, FEngine.Kinematics,
            FEngine.CommandQueue, FRenderer);
          NotifyCameraChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_F:
      begin
        if FCamera <> nil then
        begin
          FCamera.FollowRover := not FCamera.FollowRover;
          if FCamera.FollowRover then
            FCamera.CenterOn(GetInterpolatedRoverPos(Snap^));
          if FAudio <> nil then
            FAudio.PlaySFX(sfxUIClick, 0.70);
          NotifyCameraChanged;
        end;
        Key := 0;
        Result := True;
      end;

    // Canvas Planning Modes & Command Queue Operations
    VK_W:
      begin
        FUIState.ToggleWaypointMode(FRenderer);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxUIClick, 0.75);
        RefreshCursor;
        Key := 0;
        Result := True;
      end;

    VK_M:
      begin
        if FUIState.ToolMode = ctmMeasure then
          FUIState.SetToolMode(ctmSelect, FRenderer)
        else
          FUIState.SetToolMode(ctmMeasure, FRenderer);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxUIClick, 0.75);
        RefreshCursor;
        Key := 0;
        Result := True;
      end;

    VK_RETURN:
      begin
        SentCount := FEngine.CommandQueue.TransmitDrafts(Snap^.Comm.LatencySec);
        if SentCount > 0 then
        begin
          if FAudio <> nil then
            FAudio.PlaySFX(sfxUplinkTx, 0.90);
          if FRenderer <> nil then
            FRenderer.InvalidateOverlay;
          NotifyQueueMutated;
        end;
        Key := 0;
        Result := True;
      end;

    VK_BACK:
      begin
        if FEngine.CommandQueue.RemoveLastDraft then
        begin
          if FAudio <> nil then
            FAudio.PlaySFX(sfxUIClick, 0.70);
          if FRenderer <> nil then
            FRenderer.InvalidateOverlay;
          NotifyQueueMutated;
        end;
        Key := 0;
        Result := True;
      end;

    VK_ESCAPE:
      begin
        if FUIState.ToolMode <> ctmSelect then
        begin
          FUIState.SetToolMode(ctmSelect, FRenderer);
          RefreshCursor;
        end
        else if FEngine.CommandQueue.GetDraftCount > 0 then
        begin
          FEngine.CommandQueue.ClearDrafts;
          if FRenderer <> nil then
            FRenderer.InvalidateOverlay;
          NotifyQueueMutated;
        end
        else
          FUIState.ClearSelection(FRenderer);

        if FAudio <> nil then
          FAudio.PlaySFX(sfxUIClick, 0.65);
        Key := 0;
        Result := True;
      end;

    // Immediate Tactical Subsystem Shortcuts
    VK_L:
      begin
        if Snap^.Rover.LidarEnabled then
          NewLidarInt := 0
        else
          NewLidarInt := 1;
        FEngine.CommandQueue.EnqueueImmediate(cmdSetLidar, Snap^.Comm.LatencySec, NewLidarInt);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxUplinkTx, 0.75);
        NotifyQueueMutated;
        Key := 0;
        Result := True;
      end;

    VK_H:
      begin
        FEngine.CommandQueue.EnqueueImmediate(cmdEmergencyHalt, Snap^.Comm.LatencySec);
        if FAudio <> nil then
          FAudio.PlaySFX(sfxAlarmWarning, 0.80);
        if FRenderer <> nil then
          FRenderer.InvalidateOverlay;
        NotifyQueueMutated;
        Key := 0;
        Result := True;
      end;

    // Tactical Map Layer Toggles (F1..F5)
    VK_F1:
      begin
        if FRenderer <> nil then
        begin
          FRenderer.ToggleLayer(mlContours);
          NotifyLayersChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_F2:
      begin
        if FRenderer <> nil then
        begin
          FRenderer.ToggleLayer(mlSlopeHeatmap);
          NotifyLayersChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_F3:
      begin
        if FRenderer <> nil then
        begin
          FRenderer.ToggleLayer(mlSunShadows);
          NotifyLayersChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_F4:
      begin
        if FRenderer <> nil then
        begin
          FRenderer.ToggleLayer(mlLOSBlock);
          NotifyLayersChanged;
        end;
        Key := 0;
        Result := True;
      end;

    VK_F5:
      begin
        if FRenderer <> nil then
        begin
          FRenderer.ToggleLayer(mlWheelTracks);
          NotifyLayersChanged;
        end;
        Key := 0;
        Result := True;
      end;
  end;
end;

procedure TCanvasInputController.HandleKeyUp(var Key: Word; Shift: TShiftState);
begin
  if not (ssShift in Shift) then
    FFastPanHeld := False;

  case Key of
    VK_LEFT:  FPanKeyMask := FPanKeyMask and (not PAN_BIT_LEFT);
    VK_RIGHT: FPanKeyMask := FPanKeyMask and (not PAN_BIT_RIGHT);
    VK_UP:    FPanKeyMask := FPanKeyMask and (not PAN_BIT_UP);
    VK_DOWN:  FPanKeyMask := FPanKeyMask and (not PAN_BIT_DOWN);
  end;
end;

function TCanvasInputController.UpdateContinuousPan(ARealDtSec: Single): Boolean;
var
  DirX, DirY, SpeedPx, DxPx, DyPx: Single;
  StepX, StepY: Integer;
begin
  Result := False;
  if (FPanKeyMask = 0) or (ARealDtSec <= 0.0) then
    Exit;
  if (FCamera = nil) or (FUIState = nil) or (not FUIState.CanInteractWithMap) then
    Exit;

  DirX := 0.0;
  DirY := 0.0;
  if (FPanKeyMask and PAN_BIT_LEFT)  <> 0 then DirX := DirX + 1.0;
  if (FPanKeyMask and PAN_BIT_RIGHT) <> 0 then DirX := DirX - 1.0;
  if (FPanKeyMask and PAN_BIT_UP)    <> 0 then DirY := DirY + 1.0;
  if (FPanKeyMask and PAN_BIT_DOWN)  <> 0 then DirY := DirY - 1.0;

  if (DirX = 0.0) and (DirY = 0.0) then
    Exit;

  // Normalize diagonal keyboard panning vector
  if (DirX <> 0.0) and (DirY <> 0.0) then
  begin
    DirX := DirX * 0.70710678;
    DirY := DirY * 0.70710678;
  end;

  SpeedPx := KEY_PAN_SPEED_PX;
  if FFastPanHeld then
    SpeedPx := SpeedPx * KEY_PAN_FAST_MULT;

  DxPx := DirX * SpeedPx * ARealDtSec;
  DyPx := DirY * SpeedPx * ARealDtSec;

  StepX := Round(DxPx);
  StepY := Round(DyPx);
  if (StepX <> 0) or (StepY <> 0) then
  begin
    FCamera.FollowRover := False;
    FCamera.PanByScreenDelta(StepX, StepY);
    NotifyCameraChanged;
    Result := True;
  end;
end;

end.

