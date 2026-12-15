unit uViewportCamera;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Types,
  Math,
  uAppConsts,
  uAppTypes;

type
  { Axis-aligned visible world bounding box in planetary meters (+X East, +Y North). }
  TWorldRect = record
    MinX: Single;
    MinY: Single;
    MaxX: Single;
    MaxY: Single;
  end;

  { High-efficiency 2D tactical viewport camera for Win32 CPU rendering.
    Handles pan/zoom transforms, cursor-anchored discrete zoom levels (50%..200%),
    deadzone drag detection, smooth rover auto-follow, world-space frustum culling,
    and integer-aligned source/destination blit rectangles for 2048x2048 map caches.
    Zero heap allocation during all per-frame operations. }
  TViewportCamera = class
  private
    FViewportW: Integer;
    FViewportH: Integer;
    FHalfW: Single;
    FHalfH: Single;

    FMapSizeInt: Integer;
    FMapSizeF: Single;

    FCenter: TVec2f;
    FZoomIndex: Integer;
    FZoom: Single;
    FInvZoom: Single;

    FFollowRover: Boolean;
    FFollowRate: Single;

    // Pointer pan gesture state with pixel deadzone to distinguish clicks from drags
    FPanThresholdPx: Integer;
    FPanThresholdSq: Integer;
    FIsPointerDown: Boolean;
    FIsDragging: Boolean;
    FDownScreenX: Integer;
    FDownScreenY: Integer;
    FLastScreenX: Integer;
    FLastScreenY: Integer;

    FVisibleRect: TWorldRect;
    FDirtyBounds: Boolean;

    procedure UpdateVisibleBounds; inline;
    function GetZoomPercent: Integer; inline;
  public
    constructor Create;

    { Applies user preferences from app_settings.ini (pan threshold, default zoom, map size). }
    procedure Configure(APanThresholdPx, ADefaultZoomIndex: Integer;
      AMapSizePx: Integer = MAP_SIZE_PX);

    { Updates viewport dimensions (in pixels) whenever the tactical TPaintBox resizes. }
    procedure SetViewportSize(AWidth, AHeight: Integer);

    { Centers the camera immediately on the given planetary world position (meters). }
    procedure CenterOn(const AWorldPos: TVec2f); overload;
    procedure CenterOn(AX, AY: Single); overload;

    { Clamps camera center so the viewport stays cleanly within planetary map bounds. }
    procedure ClampToMapBounds;

    { Sets discrete zoom level by index [0..ZOOM_LEVEL_COUNT - 1] around viewport center. }
    procedure SetZoomIndex(AIndex: Integer);
    { Steps zoom level while keeping the world coordinate under (AScreenX, AScreenY) fixed. }
    function ZoomAtScreenPoint(ADeltaStep, AScreenX, AScreenY: Integer): Boolean;
    function ZoomIn(AScreenX, AScreenY: Integer): Boolean; inline;
    function ZoomOut(AScreenX, AScreenY: Integer): Boolean; inline;
    procedure ResetZoom;

    { Pans camera by screen-space pixel delta (dragging right shifts view left). }
    procedure PanByScreenDelta(ADxPx, ADyPx: Integer);

    { Smoothly tracks rover position when FollowRover is enabled (framerate-independent). }
    procedure UpdateFollow(const ARoverPos: TVec2f; ARealDtSec: Single);

    // --- Mouse Drag / Click Disambiguation Helpers ---
    procedure BeginPointer(AScreenX, AScreenY: Integer);
    { Updates active pointer gesture; returns True if the camera actually panned. }
    function MovePointer(AScreenX, AScreenY: Integer): Boolean;
    { Finalizes pointer gesture; returns True if gesture was a pan drag (False = click). }
    function EndPointer: Boolean;
    procedure CancelPointer; inline;

    // --- Fast Coordinate Transformations (+X East, +Y North; Screen +Y Down) ---
    function WorldToScreen(const AWorldPos: TVec2f): TPoint; inline;
    procedure WorldToScreenF(const AWorldPos: TVec2f; out ASX, ASY: Single); inline;
    function ScreenToWorld(AScreenX, AScreenY: Integer): TVec2f; inline;

    { Maps world coordinates (meters) to Layer 1/2 top-down bitmap pixel indices. }
    function WorldToMapPixel(const AWorldPos: TVec2f): TPoint; inline;
    { Maps Layer 1/2 bitmap pixel coordinates back to world meter coordinates. }
    function MapPixelToWorld(AMapX, AMapY: Integer): TVec2f; inline;

    function MetersToPixels(AMeters: Single): Single; inline;
    function PixelsToMeters(APixels: Single): Single; inline;

    // --- Viewport Culling & Blit Geometry ---
    function GetVisibleWorldRect: TWorldRect; inline;
    function IsWorldPointVisible(const AWorldPos: TVec2f; AMarginM: Single = 0.0): Boolean; inline;
    function IsWorldCircleVisible(const ACenter: TVec2f; ARadiusM: Single): Boolean; inline;

    { Computes integer-aligned source rectangle on the 2048x2048 terrain cache bitmap
      and matching destination rectangle on the viewport canvas for zero-shimmer blitting. }
    function ComputeMapBlitRects(out ASrcRect, ADstRect: TRect): Boolean;

    property ViewportWidth: Integer read FViewportW;
    property ViewportHeight: Integer read FViewportH;
    property Center: TVec2f read FCenter;
    property ZoomIndex: Integer read FZoomIndex write SetZoomIndex;
    property Zoom: Single read FZoom;
    property InvZoom: Single read FInvZoom;
    property ZoomPercent: Integer read GetZoomPercent;
    property FollowRover: Boolean read FFollowRover write FFollowRover;
    property FollowRate: Single read FFollowRate write FFollowRate;
    property IsPointerDown: Boolean read FIsPointerDown;
    property IsDragging: Boolean read FIsDragging;
  end;

implementation

const
  DEFAULT_FOLLOW_RATE = 7.5; // Exponential smoothing factor for rover auto-follow

{ TViewportCamera }

constructor TViewportCamera.Create;
begin
  inherited Create;
  FViewportW := 800;
  FViewportH := 600;
  FHalfW := 400.0;
  FHalfH := 300.0;

  FMapSizeInt := MAP_SIZE_PX;
  FMapSizeF := Single(MAP_SIZE_PX);

  FCenter := Vec2f(FMapSizeF * 0.5, FMapSizeF * 0.5);
  FZoomIndex := DEFAULT_ZOOM_INDEX;
  FZoom := ZOOM_LEVELS[FZoomIndex];
  FInvZoom := 1.0 / FZoom;

  FFollowRover := False;
  FFollowRate := DEFAULT_FOLLOW_RATE;

  FPanThresholdPx := PAN_DRAG_THRESHOLD_PX;
  FPanThresholdSq := FPanThresholdPx * FPanThresholdPx;
  FIsPointerDown := False;
  FIsDragging := False;
  FDownScreenX := 0;
  FDownScreenY := 0;
  FLastScreenX := 0;
  FLastScreenY := 0;

  FDirtyBounds := True;
  UpdateVisibleBounds;
end;

procedure TViewportCamera.Configure(APanThresholdPx, ADefaultZoomIndex: Integer;
  AMapSizePx: Integer);
begin
  FPanThresholdPx := EnsureRange(APanThresholdPx, 2, 32);
  FPanThresholdSq := FPanThresholdPx * FPanThresholdPx;

  FMapSizeInt := Max(256, AMapSizePx);
  FMapSizeF := Single(FMapSizeInt);

  FZoomIndex := EnsureRange(ADefaultZoomIndex, 0, ZOOM_LEVEL_COUNT - 1);
  FZoom := ZOOM_LEVELS[FZoomIndex];
  FInvZoom := 1.0 / FZoom;

  ClampToMapBounds;
  FDirtyBounds := True;
end;

procedure TViewportCamera.SetViewportSize(AWidth, AHeight: Integer);
begin
  if AWidth < 1 then
    AWidth := 1;
  if AHeight < 1 then
    AHeight := 1;

  if (FViewportW = AWidth) and (FViewportH = AHeight) then
    Exit;

  FViewportW := AWidth;
  FViewportH := AHeight;
  FHalfW := FViewportW * 0.5;
  FHalfH := FViewportH * 0.5;

  ClampToMapBounds;
  FDirtyBounds := True;
end;

procedure TViewportCamera.UpdateVisibleBounds; inline;
var
  HalfVisW, HalfVisH: Single;
begin
  if not FDirtyBounds then
    Exit;

  HalfVisW := FHalfW * FInvZoom;
  HalfVisH := FHalfH * FInvZoom;

  FVisibleRect.MinX := FCenter.X - HalfVisW;
  FVisibleRect.MaxX := FCenter.X + HalfVisW;
  FVisibleRect.MinY := FCenter.Y - HalfVisH;
  FVisibleRect.MaxY := FCenter.Y + HalfVisH;
  FDirtyBounds := False;
end;

function TViewportCamera.GetZoomPercent: Integer; inline;
begin
  Result := Round(FZoom * 100.0);
end;

procedure TViewportCamera.CenterOn(const AWorldPos: TVec2f);
begin
  FCenter := AWorldPos;
  ClampToMapBounds;
  FDirtyBounds := True;
end;

procedure TViewportCamera.CenterOn(AX, AY: Single);
begin
  FCenter.X := AX;
  FCenter.Y := AY;
  ClampToMapBounds;
  FDirtyBounds := True;
end;

procedure TViewportCamera.ClampToMapBounds;
var
  HalfVisW, HalfVisH: Single;
begin
  HalfVisW := FHalfW * FInvZoom;
  HalfVisH := FHalfH * FInvZoom;

  if HalfVisW >= (FMapSizeF * 0.5) then
    FCenter.X := FMapSizeF * 0.5
  else
    FCenter.X := EnsureRange(FCenter.X, HalfVisW, FMapSizeF - HalfVisW);

  if HalfVisH >= (FMapSizeF * 0.5) then
    FCenter.Y := FMapSizeF * 0.5
  else
    FCenter.Y := EnsureRange(FCenter.Y, HalfVisH, FMapSizeF - HalfVisH);

  FDirtyBounds := True;
end;

procedure TViewportCamera.SetZoomIndex(AIndex: Integer);
var
  Clamped: Integer;
begin
  Clamped := EnsureRange(AIndex, 0, ZOOM_LEVEL_COUNT - 1);
  if Clamped = FZoomIndex then
    Exit;

  FZoomIndex := Clamped;
  FZoom := ZOOM_LEVELS[FZoomIndex];
  FInvZoom := 1.0 / FZoom;

  ClampToMapBounds;
  FDirtyBounds := True;
end;

function TViewportCamera.ZoomAtScreenPoint(ADeltaStep, AScreenX,
  AScreenY: Integer): Boolean;
var
  NewIdx: Integer;
  AnchorWorld: TVec2f;
begin
  Result := False;
  if ADeltaStep = 0 then
    Exit;

  NewIdx := EnsureRange(FZoomIndex + ADeltaStep, 0, ZOOM_LEVEL_COUNT - 1);
  if NewIdx = FZoomIndex then
    Exit;

  // Preserve the exact world point currently beneath the mouse cursor
  AnchorWorld := ScreenToWorld(AScreenX, AScreenY);

  FZoomIndex := NewIdx;
  FZoom := ZOOM_LEVELS[FZoomIndex];
  FInvZoom := 1.0 / FZoom;

  FCenter.X := AnchorWorld.X - (Single(AScreenX) - FHalfW) * FInvZoom;
  FCenter.Y := AnchorWorld.Y + (Single(AScreenY) - FHalfH) * FInvZoom;

  ClampToMapBounds;
  FDirtyBounds := True;
  Result := True;
end;

function TViewportCamera.ZoomIn(AScreenX, AScreenY: Integer): Boolean; inline;
begin
  Result := ZoomAtScreenPoint(1, AScreenX, AScreenY);
end;

function TViewportCamera.ZoomOut(AScreenX, AScreenY: Integer): Boolean; inline;
begin
  Result := ZoomAtScreenPoint(-1, AScreenX, AScreenY);
end;

procedure TViewportCamera.ResetZoom;
begin
  SetZoomIndex(DEFAULT_ZOOM_INDEX);
end;

procedure TViewportCamera.PanByScreenDelta(ADxPx, ADyPx: Integer);
begin
  if (ADxPx = 0) and (ADyPx = 0) then
    Exit;

  FCenter.X := FCenter.X - Single(ADxPx) * FInvZoom;
  FCenter.Y := FCenter.Y + Single(ADyPx) * FInvZoom;
  ClampToMapBounds;
  FDirtyBounds := True;
end;

procedure TViewportCamera.UpdateFollow(const ARoverPos: TVec2f; ARealDtSec: Single);
var
  Alpha, DX, DY: Single;
begin
  if (not FFollowRover) or FIsDragging or (ARealDtSec <= 0.0) then
    Exit;

  DX := ARoverPos.X - FCenter.X;
  DY := ARoverPos.Y - FCenter.Y;

  if (DX * DX + DY * DY) < 0.01 then
  begin
    FCenter := ARoverPos;
    ClampToMapBounds;
    Exit;
  end;

  Alpha := 1.0 - Exp(-FFollowRate * ARealDtSec);
  if Alpha > 1.0 then
    Alpha := 1.0;

  FCenter.X := FCenter.X + DX * Alpha;
  FCenter.Y := FCenter.Y + DY * Alpha;
  ClampToMapBounds;
end;

procedure TViewportCamera.BeginPointer(AScreenX, AScreenY: Integer);
begin
  FIsPointerDown := True;
  FIsDragging := False;
  FDownScreenX := AScreenX;
  FDownScreenY := AScreenY;
  FLastScreenX := AScreenX;
  FLastScreenY := AScreenY;
end;

function TViewportCamera.MovePointer(AScreenX, AScreenY: Integer): Boolean;
var
  TotalDx, TotalDy, StepDx, StepDy: Integer;
begin
  Result := False;
  if not FIsPointerDown then
    Exit;

  if not FIsDragging then
  begin
    TotalDx := AScreenX - FDownScreenX;
    TotalDy := AScreenY - FDownScreenY;
    if (TotalDx * TotalDx + TotalDy * TotalDy) < FPanThresholdSq then
      Exit;

    // Crossed deadzone threshold: transition from click candidate to active pan drag
    FIsDragging := True;
    FFollowRover := False;
    StepDx := AScreenX - FDownScreenX;
    StepDy := AScreenY - FDownScreenY;
  end
  else
  begin
    StepDx := AScreenX - FLastScreenX;
    StepDy := AScreenY - FLastScreenY;
  end;

  FLastScreenX := AScreenX;
  FLastScreenY := AScreenY;

  if (StepDx <> 0) or (StepDy <> 0) then
  begin
    PanByScreenDelta(StepDx, StepDy);
    Result := True;
  end;
end;

function TViewportCamera.EndPointer: Boolean;
begin
  Result := FIsDragging;
  FIsPointerDown := False;
  FIsDragging := False;
end;

procedure TViewportCamera.CancelPointer; inline;
begin
  FIsPointerDown := False;
  FIsDragging := False;
end;

function TViewportCamera.WorldToScreen(const AWorldPos: TVec2f): TPoint; inline;
begin
  Result.X := Round(FHalfW + (AWorldPos.X - FCenter.X) * FZoom);
  Result.Y := Round(FHalfH - (AWorldPos.Y - FCenter.Y) * FZoom);
end;

procedure TViewportCamera.WorldToScreenF(const AWorldPos: TVec2f;
  out ASX, ASY: Single); inline;
begin
  ASX := FHalfW + (AWorldPos.X - FCenter.X) * FZoom;
  ASY := FHalfH - (AWorldPos.Y - FCenter.Y) * FZoom;
end;

function TViewportCamera.ScreenToWorld(AScreenX, AScreenY: Integer): TVec2f; inline;
begin
  Result.X := FCenter.X + (Single(AScreenX) - FHalfW) * FInvZoom;
  Result.Y := FCenter.Y - (Single(AScreenY) - FHalfH) * FInvZoom;
end;

function TViewportCamera.WorldToMapPixel(const AWorldPos: TVec2f): TPoint; inline;
var
  PX, PY: Integer;
begin
  PX := Trunc(AWorldPos.X);
  PY := (FMapSizeInt - 1) - Trunc(AWorldPos.Y);

  if PX < 0 then
    PX := 0
  else if PX >= FMapSizeInt then
    PX := FMapSizeInt - 1;

  if PY < 0 then
    PY := 0
  else if PY >= FMapSizeInt then
    PY := FMapSizeInt - 1;

  Result.X := PX;
  Result.Y := PY;
end;

function TViewportCamera.MapPixelToWorld(AMapX, AMapY: Integer): TVec2f; inline;
begin
  Result.X := Single(AMapX) + 0.5;
  Result.Y := Single((FMapSizeInt - 1) - AMapY) + 0.5;
end;

function TViewportCamera.MetersToPixels(AMeters: Single): Single; inline;
begin
  Result := AMeters * FZoom;
end;

function TViewportCamera.PixelsToMeters(APixels: Single): Single; inline;
begin
  Result := APixels * FInvZoom;
end;

function TViewportCamera.GetVisibleWorldRect: TWorldRect; inline;
begin
  if FDirtyBounds then
    UpdateVisibleBounds;
  Result := FVisibleRect;
end;

function TViewportCamera.IsWorldPointVisible(const AWorldPos: TVec2f;
  AMarginM: Single): Boolean; inline;
begin
  if FDirtyBounds then
    UpdateVisibleBounds;
  Result := (AWorldPos.X >= FVisibleRect.MinX - AMarginM) and
            (AWorldPos.X <= FVisibleRect.MaxX + AMarginM) and
            (AWorldPos.Y >= FVisibleRect.MinY - AMarginM) and
            (AWorldPos.Y <= FVisibleRect.MaxY + AMarginM);
end;

function TViewportCamera.IsWorldCircleVisible(const ACenter: TVec2f;
  ARadiusM: Single): Boolean; inline;
begin
  Result := IsWorldPointVisible(ACenter, ARadiusM);
end;

function TViewportCamera.ComputeMapBlitRects(out ASrcRect, ADstRect: TRect): Boolean;
var
  SrcL, SrcT, SrcR, SrcB: Integer;
begin
  if FDirtyBounds then
    UpdateVisibleBounds;

  SrcL := Max(0, Floor(FVisibleRect.MinX));
  SrcR := Min(FMapSizeInt, Ceil(FVisibleRect.MaxX));
  SrcT := Max(0, Floor(FMapSizeF - FVisibleRect.MaxY));
  SrcB := Min(FMapSizeInt, Ceil(FMapSizeF - FVisibleRect.MinY));

  if (SrcL >= SrcR) or (SrcT >= SrcB) then
  begin
    ASrcRect := Rect(0, 0, 0, 0);
    ADstRect := Rect(0, 0, 0, 0);
    Result := False;
    Exit;
  end;

  ASrcRect.Left   := SrcL;
  ASrcRect.Top    := SrcT;
  ASrcRect.Right  := SrcR;
  ASrcRect.Bottom := SrcB;

  ADstRect.Left   := Round(FHalfW + (Single(SrcL) - FCenter.X) * FZoom);
  ADstRect.Right  := Round(FHalfW + (Single(SrcR) - FCenter.X) * FZoom);
  ADstRect.Top    := Round(FHalfH - ((FMapSizeF - Single(SrcT)) - FCenter.Y) * FZoom);
  ADstRect.Bottom := Round(FHalfH - ((FMapSizeF - Single(SrcB)) - FCenter.Y) * FZoom);

  Result := (ADstRect.Right > ADstRect.Left) and (ADstRect.Bottom > ADstRect.Top);
end;

end.

