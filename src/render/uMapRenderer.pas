unit uMapRenderer;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Types,
  Math,
  Graphics,
  BGRABitmap,
  BGRABitmapTypes,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uTerrainMap,
  uViewportCamera,
  uTerrainCache,
  uOverlayCache;

type
  { Master 2D tactical map rendering pipeline for Win32 CPU execution.
    Orchestrates 4-layer compositing into a reusable viewport-sized TBGRABitmap:
      - Layer 1 & 2: Cached 2048x2048 terrain, wheel tracks, sun shadows, LOS mask (TTerrainCache)
      - Layer 3    : Cached viewport vector overlays: grid, sites, hazards, routes (TOverlayCache)
      - Layer 4    : 60 FPS dynamic pass: live waypoint tether, route hover preview,
                     active LiDAR cone, interpolated 6-wheel rover sprite, dust particles,
                     and screen-space tactical HUD widgets.
    Strictly zero heap allocation per frame once viewport buffers are allocated. }
  TMapRenderer = class
  private
    FFrameBuffer: TBGRABitmap;
    FTerrainCache: TTerrainCache;
    FOverlayCache: TOverlayCache;

    FLayers: TMapLayerFlags;
    FAntialiasVectors: Boolean;
    FAnimTimeSec: Single;

    // Selection state mirrored for live rover reticle tracking
    FSelType: TSelectionType;
    FSelTargetIndex: Integer;
    FSelWorldPos: TVec2f;

    // Interactive route planning preview line (cursor hover)
    FHoverPreviewActive: Boolean;
    FHoverFromPos: TVec2f;
    FHoverToPos: TVec2f;
    FHoverIsDanger: Boolean;

    procedure EnsureFrameBufferSize(AWidth, AHeight: Integer);
    procedure DrawLineOpt(X1, Y1, X2, Y2: Single; AColor: TBGRAPixel; AWidth: Single); inline;
    procedure DrawDashedLine(X1, Y1, X2, Y2, ADashPx, AGapPx: Single;
      AColor: TBGRAPixel; AWidth: Single);
    procedure DrawProgressArc(CX, CY, ARadius, AProgressPct: Single;
      AColor: TBGRAPixel; AWidth: Single);

    procedure DrawLiveRouteTether(const ASnap: TSimSnapshot; ACamera: TViewportCamera;
      const ARoverPos: TVec2f);
    procedure DrawHoverPreview(ACamera: TViewportCamera);
    procedure DrawLidarCone(const ASnap: TSimSnapshot; ACamera: TViewportCamera;
      const ARoverPos: TVec2f; AHeadingDeg, ALidarRangeM: Single);
    procedure DrawRoverSprite(const ASnap: TSimSnapshot; ACamera: TViewportCamera;
      const ARoverPos: TVec2f; AHeadingDeg: Single);
    procedure DrawDustAndAtmosphere(const ASnap: TSimSnapshot; ACamera: TViewportCamera);
    procedure DrawRoverSelectionReticle(ACamera: TViewportCamera; const ARoverPos: TVec2f);
    procedure DrawOperationalBanner(const ASnap: TSimSnapshot);
  public
    constructor Create;
    destructor Destroy; override;

    { Configures shadow redraw step and vector antialiasing from app_settings.ini. }
    procedure Configure(AShadowAngleStepDeg: Single; AAntialiasVectors: Boolean);

    { Rebuilds all static terrain/LOS caches and clears tracks for a newly loaded mission. }
    procedure BuildForMission(ATerrain: TTerrainMap; const AScenario: TScenarioConfig);

    { Sets active map visibility layers (contours, slope heatmap, sun shadows, LOS, tracks). }
    procedure SetLayers(ALayers: TMapLayerFlags);
    { Toggles a single map visibility layer flag. }
    procedure ToggleLayer(ALayer: TMapLayerFlag);

    { Updates selection reticle target across both static overlay cache and live rover pass. }
    procedure SetSelection(ASelType: TSelectionType; ATargetIndex: Integer;
      const AWorldPos: TVec2f);

    { Enables or disables the live cursor-hover waypoint planning preview segment. }
    procedure SetHoverPreview(AActive: Boolean; const AFromPos, AToPos: TVec2f;
      AIsDanger: Boolean = False);

    { Stamps a batch of drained wheel track segments onto Layer 2 persistent track cache. }
    procedure ApplyWheelTracks(const AStamps: array of TWheelTrackStamp; ACount: Integer); inline;
    { Clears all persistent wheel tracks on Layer 2. }
    procedure ClearWheelTracks; inline;
    { Forces Layer 3 vector overlay cache regeneration on the next RenderFrame call. }
    procedure InvalidateOverlay; inline;

    { Executes the full 4-layer CPU render pass into FFrameBuffer using the latest snapshot. }
    procedure RenderFrame(const ASnap: TSimSnapshot; ATerrain: TTerrainMap;
      ACamera: TViewportCamera; ALidarRangeM: Single; ARealDtSec: Single);

    { Performs a fast opaque GDI BitBlt of the finished frame buffer to a TPaintBox canvas. }
    procedure PresentToCanvas(ACanvas: TCanvas; AX: Integer = 0; AY: Integer = 0); inline;

    property Layers: TMapLayerFlags read FLayers write SetLayers;
    property TerrainCache: TTerrainCache read FTerrainCache;
    property OverlayCache: TOverlayCache read FOverlayCache;
    property FrameBuffer: TBGRABitmap read FFrameBuffer;
  end;

implementation

const
  DEG_TO_RAD         = Pi / 180.0;
  LIDAR_ARC_SEGMENTS = 16;
  PROGRESS_ARC_SEGS  = 24;

function PtF(AX, AY: Single): TPointF; inline;
begin
  Result.x := AX;
  Result.y := AY;
end;

{ TMapRenderer }

constructor TMapRenderer.Create;
begin
  inherited Create;
  FFrameBuffer := TBGRABitmap.Create(1, 1);
  FTerrainCache := TTerrainCache.Create;
  FOverlayCache := TOverlayCache.Create;

  FLayers := [mlContours, mlSlopeHeatmap, mlSunShadows, mlWheelTracks];
  FAntialiasVectors := True;
  FAnimTimeSec := 0.0;

  FSelType := selNone;
  FSelTargetIndex := -1;
  FSelWorldPos := Vec2f(0.0, 0.0);

  FHoverPreviewActive := False;
  FHoverFromPos := Vec2f(0.0, 0.0);
  FHoverToPos := Vec2f(0.0, 0.0);
  FHoverIsDanger := False;
end;

destructor TMapRenderer.Destroy;
begin
  FOverlayCache.Free;
  FTerrainCache.Free;
  FFrameBuffer.Free;
  inherited Destroy;
end;

procedure TMapRenderer.Configure(AShadowAngleStepDeg: Single;
  AAntialiasVectors: Boolean);
begin
  FAntialiasVectors := AAntialiasVectors;
  FTerrainCache.Configure(AShadowAngleStepDeg);
  FOverlayCache.Configure(AAntialiasVectors, True, True);
end;

procedure TMapRenderer.BuildForMission(ATerrain: TTerrainMap;
  const AScenario: TScenarioConfig);
begin
  FTerrainCache.BuildForMission(ATerrain, AScenario, FLayers);
  FOverlayCache.Invalidate;
  FHoverPreviewActive := False;
end;

procedure TMapRenderer.SetLayers(ALayers: TMapLayerFlags);
begin
  if FLayers = ALayers then
    Exit;
  FLayers := ALayers;
  FOverlayCache.Invalidate;
end;

procedure TMapRenderer.ToggleLayer(ALayer: TMapLayerFlag);
begin
  if ALayer in FLayers then
    Exclude(FLayers, ALayer)
  else
    Include(FLayers, ALayer);
  FOverlayCache.Invalidate;
end;

procedure TMapRenderer.SetSelection(ASelType: TSelectionType;
  ATargetIndex: Integer; const AWorldPos: TVec2f);
begin
  FSelType := ASelType;
  FSelTargetIndex := ATargetIndex;
  FSelWorldPos := AWorldPos;
  FOverlayCache.SetSelection(ASelType, ATargetIndex, AWorldPos);
end;

procedure TMapRenderer.SetHoverPreview(AActive: Boolean;
  const AFromPos, AToPos: TVec2f; AIsDanger: Boolean);
begin
  FHoverPreviewActive := AActive;
  FHoverFromPos := AFromPos;
  FHoverToPos := AToPos;
  FHoverIsDanger := AIsDanger;
end;

procedure TMapRenderer.ApplyWheelTracks(const AStamps: array of TWheelTrackStamp;
  ACount: Integer); inline;
begin
  if ACount > 0 then
    FTerrainCache.StampWheelTracks(AStamps, ACount);
end;

procedure TMapRenderer.ClearWheelTracks; inline;
begin
  FTerrainCache.ClearWheelTracks;
end;

procedure TMapRenderer.InvalidateOverlay; inline;
begin
  FOverlayCache.Invalidate;
end;

procedure TMapRenderer.EnsureFrameBufferSize(AWidth, AHeight: Integer);
begin
  if AWidth < 1 then AWidth := 1;
  if AHeight < 1 then AHeight := 1;

  if (FFrameBuffer.Width <> AWidth) or (FFrameBuffer.Height <> AHeight) then
  begin
    FFrameBuffer.SetSize(AWidth, AHeight);
    FFrameBuffer.FontName := 'Consolas';
    FFrameBuffer.FontQuality := fqFineAntialiasing;
  end;
end;

procedure TMapRenderer.DrawLineOpt(X1, Y1, X2, Y2: Single; AColor: TBGRAPixel;
  AWidth: Single); inline;
begin
  if FAntialiasVectors then
    FFrameBuffer.DrawLineAntialias(X1, Y1, X2, Y2, AColor, AWidth)
  else
    FFrameBuffer.DrawLine(Round(X1), Round(Y1), Round(X2), Round(Y2), AColor, True);
end;

procedure TMapRenderer.DrawDashedLine(X1, Y1, X2, Y2, ADashPx, AGapPx: Single;
  AColor: TBGRAPixel; AWidth: Single);
var
  DX, DY, Dist, InvDist, UX, UY, Pos, NextPos, Step: Single;
begin
  DX := X2 - X1;
  DY := Y2 - Y1;
  Dist := Sqrt(DX * DX + DY * DY);
  if Dist < 1.0 then
    Exit;

  InvDist := 1.0 / Dist;
  UX := DX * InvDist;
  UY := DY * InvDist;
  Step := Max(2.0, ADashPx + AGapPx);
  Pos := 0.0;

  while Pos < Dist do
  begin
    NextPos := Pos + ADashPx;
    if NextPos > Dist then
      NextPos := Dist;

    DrawLineOpt(
      X1 + UX * Pos, Y1 + UY * Pos,
      X1 + UX * NextPos, Y1 + UY * NextPos,
      AColor, AWidth
    );
    Pos := Pos + Step;
  end;
end;

procedure TMapRenderer.DrawProgressArc(CX, CY, ARadius, AProgressPct: Single;
  AColor: TBGRAPixel; AWidth: Single);
var
  Frac, TotalRad, StepRad, Ang0, Ang1: Single;
  Segs, I: Integer;
begin
  Frac := EnsureRange(AProgressPct * 0.01, 0.0, 1.0);
  if (Frac <= 0.005) or (ARadius < 4.0) then
    Exit;

  // Faint background ring
  FFrameBuffer.EllipseAntialias(CX, CY, ARadius, ARadius, BGRA(20, 32, 46, 150), AWidth);

  Segs := Max(2, Ceil(PROGRESS_ARC_SEGS * Frac));
  TotalRad := Frac * (2.0 * Pi);
  StepRad := TotalRad / Single(Segs);

  for I := 0 to Segs - 1 do
  begin
    // Start at 12 o'clock (-Pi/2) and sweep clockwise
    Ang0 := -Pi * 0.5 + Single(I) * StepRad;
    Ang1 := Ang0 + StepRad;
    DrawLineOpt(
      CX + Cos(Ang0) * ARadius, CY + Sin(Ang0) * ARadius,
      CX + Cos(Ang1) * ARadius, CY + Sin(Ang1) * ARadius,
      AColor, AWidth
    );
  end;
end;

procedure TMapRenderer.DrawLiveRouteTether(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera; const ARoverPos: TVec2f);
var
  I: Integer;
  Cmd: TRoverCommand;
  X1, Y1, X2, Y2: Single;
  Clr: TBGRAPixel;
begin
  // Connect interpolated rover position directly to the first active/queued/draft waypoint
  for I := 0 to ASnap.CommandCount - 1 do
  begin
    Cmd := ASnap.Commands[I];
    if (Cmd.CmdType = cmdMoveTo) and
       (Cmd.Status in [csExecuting, csQueued, csInTransit, csDraft]) then
    begin
      if (not ACamera.IsWorldPointVisible(ARoverPos, 48.0)) and
         (not ACamera.IsWorldPointVisible(Cmd.TargetPos, 48.0)) then
        Exit;

      ACamera.WorldToScreenF(ARoverPos, X1, Y1);
      ACamera.WorldToScreenF(Cmd.TargetPos, X2, Y2);

      case Cmd.Status of
        csExecuting: Clr := BGRA(56, 224, 132, 235);
        csQueued:    Clr := BGRA(64, 200, 232, 215);
        csInTransit: Clr := BGRA(232, 168, 48, 215);
      else
        Clr := BGRA(120, 216, 242, 185);
      end;

      if Cmd.Status in [csDraft, csInTransit] then
        DrawDashedLine(X1, Y1, X2, Y2, 7.0, 5.0, Clr, 2.0)
      else
        DrawLineOpt(X1, Y1, X2, Y2, Clr, 2.3);
      Exit;
    end;
  end;
end;

procedure TMapRenderer.DrawHoverPreview(ACamera: TViewportCamera);
var
  X1, Y1, X2, Y2: Single;
  Clr: TBGRAPixel;
begin
  if not FHoverPreviewActive then
    Exit;

  if (not ACamera.IsWorldPointVisible(FHoverFromPos, 40.0)) and
     (not ACamera.IsWorldPointVisible(FHoverToPos, 40.0)) then
    Exit;

  ACamera.WorldToScreenF(FHoverFromPos, X1, Y1);
  ACamera.WorldToScreenF(FHoverToPos, X2, Y2);

  if FHoverIsDanger then
    Clr := BGRA(235, 86, 68, 210)
  else
    Clr := BGRA(92, 220, 248, 185);

  DrawDashedLine(X1, Y1, X2, Y2, 6.0, 5.0, Clr, 1.8);
  FFrameBuffer.EllipseAntialias(X2, Y2, 5.5, 5.5, Clr, 1.5);
end;

procedure TMapRenderer.DrawLidarCone(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera; const ARoverPos: TVec2f; AHeadingDeg, ALidarRangeM: Single);
var
  RangePx, SX, SY, StartDeg, StepDeg, AngRad, SweepDeg, SweepRad: Single;
  Poly: array[0..LIDAR_ARC_SEGMENTS + 1] of TPointF;
  I: Integer;
begin
  if (not ASnap.Rover.LidarEnabled) or
     (not (ASnap.Rover.PowerMode in [pmExploration, pmPowerSave])) or
     (ASnap.Rover.State in [rsHibernating, rsFailed]) then
    Exit;

  if not ACamera.IsWorldCircleVisible(ARoverPos, ALidarRangeM + 8.0) then
    Exit;

  ACamera.WorldToScreenF(ARoverPos, SX, SY);
  RangePx := Max(10.0, ACamera.MetersToPixels(ALidarRangeM));

  // Build fan polygon on stack (zero heap allocation)
  Poly[0] := PtF(SX, SY);
  StartDeg := AHeadingDeg - LIDAR_FOV_HALF_DEG;
  StepDeg := (LIDAR_FOV_HALF_DEG * 2.0) / Single(LIDAR_ARC_SEGMENTS);

  for I := 0 to LIDAR_ARC_SEGMENTS do
  begin
    AngRad := (StartDeg + Single(I) * StepDeg) * DEG_TO_RAD;
    Poly[I + 1] := PtF(SX + Sin(AngRad) * RangePx, SY - Cos(AngRad) * RangePx);
  end;

  FFrameBuffer.FillPolyAntialias(Poly, BGRA(56, 208, 240, 34));
  FFrameBuffer.DrawPolygonAntialias(Poly, BGRA(72, 220, 250, 128), 1.2);

  // Subtle animated radar sweep beam oscillating across the LiDAR FOV
  SweepDeg := AHeadingDeg + Sin(FAnimTimeSec * 2.4) * (LIDAR_FOV_HALF_DEG * 0.92);
  SweepRad := SweepDeg * DEG_TO_RAD;
  DrawLineOpt(
    SX, SY,
    SX + Sin(SweepRad) * RangePx, SY - Cos(SweepRad) * RangePx,
    BGRA(130, 240, 255, 175), 1.4
  );
end;

procedure TMapRenderer.DrawRoverSprite(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera; const ARoverPos: TVec2f; AHeadingDeg: Single);
var
  CX, CY, Scale, Rad, FwdX, FwdY, RightX, RightY: Single;
  SunRad, ShdOffX, ShdOffY: Single;
  AntRad, AntX, AntY, DishCX, DishCY: Single;
  PulseFrac, PulseR, ActiveProg: Single;
  BodyQuad: array[0..3] of TPointF;
  SolarQuad: array[0..3] of TPointF;
  ShadowQuad: array[0..3] of TPointF;
  DustFrac, ChargeBoost: Single;
  PanelR, PanelG, PanelB: Byte;
  LedClr, RingClr: TBGRAPixel;
  SteerRad, VibX, VibY: Single;
  I: Integer;

  function LocalToScreen(ALocalRight, ALocalFwd: Single): TPointF; inline;
  begin
    Result.x := CX + ALocalRight * RightX + ALocalFwd * FwdX;
    Result.y := CY + ALocalRight * RightY + ALocalFwd * FwdY;
  end;

  procedure DrawWheel(ALocalRight, ALocalFwd, ASteerRad: Single; ASlipGlow: Boolean);
  var
    WCenter: TPointF;
    WFwdX, WFwdY, WRightX, WRightY: Single;
    CosS, SinS, WL, WW: Single;
    Quad: array[0..3] of TPointF;
    WFill, WEdge: TBGRAPixel;
  begin
    WCenter := LocalToScreen(ALocalRight, ALocalFwd);
    if Abs(ASteerRad) > 0.001 then
    begin
      CosS := Cos(ASteerRad);
      SinS := Sin(ASteerRad);
      // Rotate heading forward vector clockwise by steer angle in screen space
      WFwdX := FwdX * CosS + RightX * SinS;
      WFwdY := FwdY * CosS + RightY * SinS;
      WRightX := RightX * CosS - FwdX * SinS;
      WRightY := RightY * CosS - FwdY * SinS;
    end
    else
    begin
      WFwdX := FwdX;
      WFwdY := FwdY;
      WRightX := RightX;
      WRightY := RightY;
    end;

    WL := 2.4 * Scale;
    WW := 1.25 * Scale;

    Quad[0] := PtF(WCenter.x - WRightX * WW + WFwdX * WL, WCenter.y - WRightY * WW + WFwdY * WL);
    Quad[1] := PtF(WCenter.x + WRightX * WW + WFwdX * WL, WCenter.y + WRightY * WW + WFwdY * WL);
    Quad[2] := PtF(WCenter.x + WRightX * WW - WFwdX * WL, WCenter.y + WRightY * WW - WFwdY * WL);
    Quad[3] := PtF(WCenter.x - WRightX * WW - WFwdX * WL, WCenter.y - WRightY * WW - WFwdY * WL);

    if ASlipGlow then
    begin
      WFill := BGRA(148, 72, 34, 245);
      WEdge := BGRA(245, 162, 58, 255);
    end
    else
    begin
      WFill := BGRA(34, 40, 48, 250);
      WEdge := BGRA(94, 108, 122, 235);
    end;

    FFrameBuffer.FillPolyAntialias(Quad, WFill);
    FFrameBuffer.DrawPolygonAntialias(Quad, WEdge, 1.0);
  end;

begin
  if not ACamera.IsWorldCircleVisible(ARoverPos, 24.0) then
    Exit;

  ACamera.WorldToScreenF(ARoverPos, CX, CY);

  // Subtle mechanical vibration feedback during drilling or piezoelectric dust shedding
  if ASnap.Rover.State in [rsDrilling, rsSheddingDust] then
  begin
    VibX := Sin(FAnimTimeSec * 42.0) * 0.9;
    VibY := Cos(FAnimTimeSec * 37.0) * 0.9;
    CX := CX + VibX;
    CY := CY + VibY;
  end;

  // Keep rover legible across all zoom levels (50%..200%)
  Scale := EnsureRange(ACamera.Zoom * 1.15, 0.72, 2.15);

  Rad := AHeadingDeg * DEG_TO_RAD;
  FwdX := Sin(Rad);
  FwdY := -Cos(Rad);
  RightX := Cos(Rad);
  RightY := Sin(Rad);

  // 1. Directional chassis drop shadow cast opposite to current Sun azimuth
  if (ASnap.Env.SunElevationDeg > 1.0) and (not ASnap.Rover.InShadow) then
  begin
    SunRad := ASnap.Env.SunAzimuthDeg * DEG_TO_RAD;
    ShdOffX := -Sin(SunRad) * (3.2 * Scale);
    ShdOffY := Cos(SunRad) * (3.2 * Scale);
  end
  else
  begin
    ShdOffX := 1.6 * Scale;
    ShdOffY := 1.8 * Scale;
  end;

  ShadowQuad[0] := LocalToScreen(-6.2 * Scale, 7.6 * Scale);
  ShadowQuad[1] := LocalToScreen( 6.2 * Scale, 7.6 * Scale);
  ShadowQuad[2] := LocalToScreen( 6.2 * Scale,-7.6 * Scale);
  ShadowQuad[3] := LocalToScreen(-6.2 * Scale,-7.6 * Scale);
  for I := 0 to 3 do
  begin
    ShadowQuad[I].x := ShadowQuad[I].x + ShdOffX;
    ShadowQuad[I].y := ShadowQuad[I].y + ShdOffY;
  end;
  FFrameBuffer.FillPolyAntialias(ShadowQuad, BGRA(8, 10, 14, 105));

  // 2. Six rocker-bogie wheels (front & rear pairs articulate with SteerAngleDeg)
  SteerRad := ASnap.Rover.SteerAngleDeg * DEG_TO_RAD;
  DrawWheel(-5.4 * Scale,  5.0 * Scale,  SteerRad, ASnap.Rover.SlipPct >= SLIP_WARN_PCT);
  DrawWheel( 5.4 * Scale,  5.0 * Scale,  SteerRad, ASnap.Rover.SlipPct >= SLIP_WARN_PCT);
  DrawWheel(-5.8 * Scale,  0.0,          0.0,      ASnap.Rover.SlipPct >= SLIP_WARN_PCT);
  DrawWheel( 5.8 * Scale,  0.0,          0.0,      ASnap.Rover.SlipPct >= SLIP_WARN_PCT);
  DrawWheel(-5.4 * Scale, -5.0 * Scale, -SteerRad * 0.5, ASnap.Rover.SlipPct >= SLIP_WARN_PCT);
  DrawWheel( 5.4 * Scale, -5.0 * Scale, -SteerRad * 0.5, ASnap.Rover.SlipPct >= SLIP_WARN_PCT);

  // 3. Main insulated warm electronics chassis deck (tapered forward nose)
  BodyQuad[0] := LocalToScreen(-3.6 * Scale,  7.2 * Scale);
  BodyQuad[1] := LocalToScreen( 3.6 * Scale,  7.2 * Scale);
  BodyQuad[2] := LocalToScreen( 4.3 * Scale, -6.4 * Scale);
  BodyQuad[3] := LocalToScreen(-4.3 * Scale, -6.4 * Scale);
  FFrameBuffer.FillPolyAntialias(BodyQuad, BGRA(206, 212, 220, 255));
  FFrameBuffer.DrawPolygonAntialias(BodyQuad, BGRA(46, 56, 68, 255), 1.4);

  // 4. Solar array deck (deep photovoltaic blue blended with regolith dust coverage)
  DustFrac := EnsureRange(ASnap.Rover.DustPct * 0.01, 0.0, 1.0);
  if ASnap.Rover.SolarInputW > 20.0 then
    ChargeBoost := 24.0
  else
    ChargeBoost := 0.0;

  PanelR := Byte(EnsureRange(Round(28  + DustFrac * 114), 0, 255));
  PanelG := Byte(EnsureRange(Round(68  + ChargeBoost * 0.4 + DustFrac * 42), 0, 255));
  PanelB := Byte(EnsureRange(Round(126 + ChargeBoost - DustFrac * 56), 0, 255));

  SolarQuad[0] := LocalToScreen(-3.5 * Scale,  2.2 * Scale);
  SolarQuad[1] := LocalToScreen( 3.5 * Scale,  2.2 * Scale);
  SolarQuad[2] := LocalToScreen( 3.7 * Scale, -5.6 * Scale);
  SolarQuad[3] := LocalToScreen(-3.7 * Scale, -5.6 * Scale);
  FFrameBuffer.FillPolyAntialias(SolarQuad, BGRA(PanelR, PanelG, PanelB, 255));
  FFrameBuffer.DrawPolygonAntialias(SolarQuad, BGRA(140, 185, 220, 210), 1.0);

  // Forward mast camera / heading chevron indicator
  DrawLineOpt(
    LocalToScreen(-2.0 * Scale, 4.4 * Scale).x, LocalToScreen(-2.0 * Scale, 4.4 * Scale).y,
    LocalToScreen( 0.0,         6.6 * Scale).x, LocalToScreen( 0.0,         6.6 * Scale).y,
    BGRA(34, 46, 58, 240), 1.6
  );
  DrawLineOpt(
    LocalToScreen( 2.0 * Scale, 4.4 * Scale).x, LocalToScreen( 2.0 * Scale, 4.4 * Scale).y,
    LocalToScreen( 0.0,         6.6 * Scale).x, LocalToScreen( 0.0,         6.6 * Scale).y,
    BGRA(34, 46, 58, 240), 1.6
  );

  // 5. Rotating high-gain dish antenna (tracks orbiter azimuth when window is open)
  DishCX := LocalToScreen(1.4 * Scale, -2.0 * Scale).x;
  DishCY := LocalToScreen(1.4 * Scale, -2.0 * Scale).y;
  AntRad := ASnap.Rover.AntennaAngleDeg * DEG_TO_RAD;
  AntX := Sin(AntRad);
  AntY := -Cos(AntRad);

  FFrameBuffer.FillEllipseAntialias(DishCX, DishCY, 2.3 * Scale, 2.3 * Scale, BGRA(236, 240, 246, 255));
  FFrameBuffer.EllipseAntialias(DishCX, DishCY, 2.3 * Scale, 2.3 * Scale, BGRA(64, 84, 104, 240), 1.1);
  DrawLineOpt(DishCX, DishCY, DishCX + AntX * (4.6 * Scale), DishCY + AntY * (4.6 * Scale),
    BGRA(64, 200, 232, 240), 1.4);

  // Pulsing RF uplink rings while actively transmitting science payload
  if ASnap.Comm.IsTransmitting then
  begin
    PulseFrac := Frac(FAnimTimeSec * 1.15);
    PulseR := (6.0 + PulseFrac * 24.0) * Scale;
    FFrameBuffer.EllipseAntialias(
      DishCX, DishCY, PulseR, PulseR,
      BGRA(64, 212, 248, Byte(Round((1.0 - PulseFrac) * 210.0))),
      1.6
    );
  end;

  // 6. Operational status LED beacon on forward deck
  if (ASnap.Outcome <> moInProgress) and (ASnap.Outcome <> moVictory) then
    LedClr := BGRA(230, 56, 56, 255)
  else if (afTempCrit in ASnap.Alerts) or (afSteepSlope in ASnap.Alerts) or
          (afActuatorJam in ASnap.Alerts) or (afRadBlackout in ASnap.Alerts) then
    LedClr := BGRA(236, 64, 64, 255)
  else if (afLowBattery in ASnap.Alerts) or (afHighSlip in ASnap.Alerts) or
          (afTempWarn in ASnap.Alerts) or (afDustStorm in ASnap.Alerts) then
    LedClr := BGRA(242, 174, 48, 255)
  else if ASnap.Rover.State = rsHibernating then
    LedClr := BGRA(64, 152, 238, 255)
  else
    LedClr := BGRA(56, 216, 112, 255);

  FFrameBuffer.FillEllipseAntialias(
    LocalToScreen(-1.6 * Scale, 3.0 * Scale).x,
    LocalToScreen(-1.6 * Scale, 3.0 * Scale).y,
    2.0 * Scale, 2.0 * Scale, LedClr
  );

  // 7. Continuous subsystem activity progress arc (Drilling / Scanning / Upload / Dust Shed / Recal)
  if ASnap.Rover.State in [rsDrilling, rsScanning, rsUploading, rsSheddingDust, rsRecalibrating] then
  begin
    ActiveProg := 0.0;
    for I := 0 to ASnap.CommandCount - 1 do
    begin
      if ASnap.Commands[I].Status = csExecuting then
      begin
        ActiveProg := ASnap.Commands[I].ProgressPct;
        Break;
      end;
    end;

    case ASnap.Rover.State of
      rsDrilling:      RingClr := BGRA(242, 184, 56, 245);
      rsScanning:      RingClr := BGRA(88, 224, 152, 245);
      rsUploading:     RingClr := BGRA(64, 214, 248, 245);
      rsSheddingDust:  RingClr := BGRA(218, 226, 240, 235);
      rsRecalibrating: RingClr := BGRA(240, 128, 64, 245);
    else
      RingClr := BGRA(64, 200, 232, 230);
    end;

    DrawProgressArc(CX, CY, 13.5 * Scale, ActiveProg, RingClr, 2.4);
  end;
end;

procedure TMapRenderer.DrawDustAndAtmosphere(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera);
var
  I: Integer;
  P: TDustParticle;
  SX, SY, LifeFrac, AlphaF, Rpx: Single;
  AlphaB: Byte;
  WashClr: TBGRAPixel;
begin
  // Subtle atmospheric haze overlay during dusty weather or regional dust storm
  case ASnap.Env.Weather of
    wsDustStorm:
      begin
        WashClr := BGRA(176, 112, 62, 62);
        FFrameBuffer.FillRect(0, 0, FFrameBuffer.Width, FFrameBuffer.Height, WashClr, dmDrawWithTransparency);
      end;
    wsDusty:
      begin
        WashClr := BGRA(168, 118, 74, 24);
        FFrameBuffer.FillRect(0, 0, FFrameBuffer.Width, FFrameBuffer.Height, WashClr, dmDrawWithTransparency);
      end;
  else
    ;
  end;

  // Render pre-capped Win32 dust particle pool (max 40 particles)
  for I := 0 to ASnap.ParticleCount - 1 do
  begin
    P := ASnap.Particles[I];
    if (not P.Active) or (P.MaxLifeSec <= 0.01) then
      Continue;
    if not ACamera.IsWorldPointVisible(P.Pos, 12.0) then
      Continue;

    ACamera.WorldToScreenF(P.Pos, SX, SY);
    LifeFrac := EnsureRange(P.LifeSec / P.MaxLifeSec, 0.0, 1.0);
    AlphaF := Sin(LifeFrac * Pi);
    if ASnap.Env.Weather = wsDustStorm then
      AlphaB := Byte(Round(AlphaF * 165.0))
    else
      AlphaB := Byte(Round(AlphaF * 105.0));

    if AlphaB < 8 then
      Continue;

    Rpx := Max(1.2, P.SizePx * EnsureRange(ACamera.Zoom, 0.7, 1.6));
    FFrameBuffer.FillEllipseAntialias(SX, SY, Rpx, Rpx * 0.72, BGRA(218, 166, 118, AlphaB));
  end;
end;

procedure TMapRenderer.DrawRoverSelectionReticle(ACamera: TViewportCamera;
  const ARoverPos: TVec2f);
var
  SX, SY, HalfSz, Arm: Single;
  Clr: TBGRAPixel;
begin
  if FSelType <> selRover then
    Exit;
  if not ACamera.IsWorldPointVisible(ARoverPos, 32.0) then
    Exit;

  ACamera.WorldToScreenF(ARoverPos, SX, SY);
  HalfSz := 18.0 * EnsureRange(ACamera.Zoom, 0.85, 1.6);
  Arm := 6.5;
  Clr := BGRA(64, 224, 255, 245);

  DrawLineOpt(SX - HalfSz, SY - HalfSz, SX - HalfSz + Arm, SY - HalfSz, Clr, 2.0);
  DrawLineOpt(SX - HalfSz, SY - HalfSz, SX - HalfSz, SY - HalfSz + Arm, Clr, 2.0);

  DrawLineOpt(SX + HalfSz, SY - HalfSz, SX + HalfSz - Arm, SY - HalfSz, Clr, 2.0);
  DrawLineOpt(SX + HalfSz, SY - HalfSz, SX + HalfSz, SY - HalfSz + Arm, Clr, 2.0);

  DrawLineOpt(SX - HalfSz, SY + HalfSz, SX - HalfSz + Arm, SY + HalfSz, Clr, 2.0);
  DrawLineOpt(SX - HalfSz, SY + HalfSz, SX - HalfSz, SY + HalfSz - Arm, Clr, 2.0);

  DrawLineOpt(SX + HalfSz, SY + HalfSz, SX + HalfSz - Arm, SY + HalfSz, Clr, 2.0);
  DrawLineOpt(SX + HalfSz, SY + HalfSz, SX + HalfSz, SY + HalfSz - Arm, Clr, 2.0);
end;

procedure TMapRenderer.DrawOperationalBanner(const ASnap: TSimSnapshot);
var
  Msg: string;
  BgClr, BorderClr, TextClr: TBGRAPixel;
  W, BoxW, BoxL, BoxT: Integer;
begin
  Msg := '';
  BgClr := BGRA(20, 26, 36, 215);
  BorderClr := BGRA(232, 168, 48, 240);
  TextClr := BGRA(255, 224, 128, 255);

  if ASnap.Outcome <> moInProgress then
  begin
    case ASnap.Outcome of
      moVictory:
        begin
          Msg := 'MISSION ACCOMPLISHED — ALL PRIMARY TELEMETRY UPLOADED';
          BorderClr := BGRA(56, 210, 112, 250);
          TextClr := BGRA(168, 255, 192, 255);
        end;
      moFailThermal:
        begin
          Msg := 'MISSION FAILED — CRYOGENIC AVIONICS FREEZE';
          BorderClr := BGRA(230, 64, 64, 250);
          TextClr := BGRA(255, 168, 168, 255);
        end;
      moFailRollover:
        begin
          Msg := 'MISSION FAILED — CHASSIS ROLLOVER ON STEEP SLOPE';
          BorderClr := BGRA(230, 64, 64, 250);
          TextClr := BGRA(255, 168, 168, 255);
        end;
      moFailStructural:
        begin
          Msg := 'MISSION FAILED — STRUCTURAL INTEGRITY EXHAUSTED';
          BorderClr := BGRA(230, 64, 64, 250);
          TextClr := BGRA(255, 168, 168, 255);
        end;
      moFailImmobilized:
        begin
          Msg := 'MISSION FAILED — ROVER IMMOBILIZED IN LOOSE SAND';
          BorderClr := BGRA(230, 64, 64, 250);
          TextClr := BGRA(255, 168, 168, 255);
        end;
      moFailTimeout:
        begin
          Msg := 'MISSION FAILED — SOL DEADLINE EXCEEDED';
          BorderClr := BGRA(230, 64, 64, 250);
          TextClr := BGRA(255, 168, 168, 255);
        end;
    else
      ;
    end;
  end
  else if ASnap.Env.RadBlackoutActive then
  begin
    Msg := Format('SOLAR RADIATION BLACKOUT — RF LINK OFFLINE (%s)',
      [FormatDurationMMSS(ASnap.Env.RadEventRemSec)]);
    BorderClr := BGRA(232, 68, 68, 245);
    TextClr := BGRA(255, 178, 178, 255);
  end
  else if ASnap.Env.RadWarningActive then
  begin
    Msg := Format('RADIATION STORM WARNING (%s) — SWITCH TO SAFE MODE',
      [FormatDurationMMSS(ASnap.Env.RadEventRemSec)]);
    BorderClr := BGRA(236, 168, 48, 245);
    TextClr := BGRA(255, 224, 130, 255);
  end
  else if ASnap.Env.IsPaused then
  begin
    Msg := 'SIMULATION PAUSED — TACTICAL PLANNING MODE';
    BorderClr := BGRA(64, 192, 232, 225);
    TextClr := BGRA(190, 236, 252, 245);
  end;

  if Msg = '' then
    Exit;

  W := FFrameBuffer.Width;
  if W < 280 then
    Exit;

  FFrameBuffer.FontName := 'Consolas';
  FFrameBuffer.FontHeight := 12;
  FFrameBuffer.FontStyle := [fsBold];

  BoxW := Min(W - 40, FFrameBuffer.TextSize(Msg).cx + 28);
  BoxL := (W - BoxW) div 2;
  BoxT := 14;

  FFrameBuffer.FillRect(BoxL, BoxT, BoxL + BoxW, BoxT + 26, BgClr, dmDrawWithTransparency);
  FFrameBuffer.Rectangle(BoxL, BoxT, BoxL + BoxW, BoxT + 26, BorderClr, dmDrawWithTransparency);
  FFrameBuffer.TextOut(W div 2, BoxT + 6, Msg, TextClr, taCenter);
end;

procedure TMapRenderer.RenderFrame(const ASnap: TSimSnapshot;
  ATerrain: TTerrainMap; ACamera: TViewportCamera; ALidarRangeM: Single;
  ARealDtSec: Single);
var
  InterpPos: TVec2f;
  InterpHeading: Single;
begin
  if ACamera = nil then
    Exit;

  EnsureFrameBufferSize(ACamera.ViewportWidth, ACamera.ViewportHeight);

  if ARealDtSec > 0.0 then
  begin
    FAnimTimeSec := FAnimTimeSec + ARealDtSec;
    if FAnimTimeSec > 10000.0 then
      FAnimTimeSec := FAnimTimeSec - 10000.0;
  end;

  // Keep static base map and dynamic sun shadow caches synchronized before compositing
  if (ATerrain <> nil) and ATerrain.IsGenerated then
  begin
    FTerrainCache.SyncStaticLayers(ATerrain, FLayers);
    if mlSunShadows in FLayers then
      FTerrainCache.UpdateSunShadows(ATerrain, ASnap.Env.SunAzimuthDeg, ASnap.Env.SunElevationDeg);
  end;

  // Layer 1 & Layer 2: Base terrain + wheel tracks + sun shadows + LOS comm-block
  FTerrainCache.CompositeToViewport(FFrameBuffer, ACamera, FLayers);

  if not FTerrainCache.IsReady then
    Exit;

  // Layer 3: Cached tactical grid, detected hazards, science sites, static route polylines
  FOverlayCache.UpdateCache(ASnap, ACamera);
  FOverlayCache.CompositeToViewport(FFrameBuffer);

  // Layer 4: 60 FPS dynamic interpolated entities & atmospheric effects
  InterpPos := GetInterpolatedRoverPos(ASnap);
  InterpHeading := GetInterpolatedRoverHeading(ASnap);

  DrawLiveRouteTether(ASnap, ACamera, InterpPos);
  DrawHoverPreview(ACamera);
  DrawLidarCone(ASnap, ACamera, InterpPos, InterpHeading, ALidarRangeM);
  DrawRoverSprite(ASnap, ACamera, InterpPos, InterpHeading);
  DrawRoverSelectionReticle(ACamera, InterpPos);
  DrawDustAndAtmosphere(ASnap, ACamera);

  // Screen-space scale bar, azimuth compass, and critical operational banners
  FOverlayCache.DrawViewportHUDWidgets(
    FFrameBuffer,
    ACamera,
    ASnap.Env.SunAzimuthDeg,
    ASnap.Env.SunElevationDeg,
    ASnap.Comm.OrbiterAzimuthDeg,
    ASnap.Comm.OrbiterWindowOpen
  );
  DrawOperationalBanner(ASnap);
end;

procedure TMapRenderer.PresentToCanvas(ACanvas: TCanvas; AX: Integer;
  AY: Integer); inline;
begin
  if (ACanvas <> nil) and (FFrameBuffer <> nil) and (FFrameBuffer.Width > 0) then
    FFrameBuffer.Draw(ACanvas, AX, AY, True);
end;

end.

