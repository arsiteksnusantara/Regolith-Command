unit uOverlayCache;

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
  uViewportCamera;

type
  { Viewport-sized cached vector overlay layer for Win32 CPU rendering.
    Renders tactical 100m coordinate grids, geology science target sites,
    LiDAR-detected hidden hazards, queued/draft waypoint polylines, and
    static selection reticles into a transparent TBGRABitmap.
    Redraws only when camera transform or tactical state hashes change, and
    composites onto the frame buffer via a sparse-zero scanline blender. }
  TOverlayCache = class
  private
    FBuffer: TBGRABitmap;
    FWidth: Integer;
    FHeight: Integer;

    FAntialiasVectors: Boolean;
    FShowGrid: Boolean;
    FShowSiteLabels: Boolean;
    FDirty: Boolean;

    // Cached camera & tactical state fingerprint for dirty detection
    FLastCamCenter: TVec2f;
    FLastCamZoom: Single;
    FLastStateHash: Cardinal;

    // Selected entity metadata synced from UI input handler
    FSelType: TSelectionType;
    FSelTargetIndex: Integer;
    FSelWorldPos: TVec2f;

    procedure EnsureBufferSize(AWidth, AHeight: Integer);
    function ComputeTacticalHash(const ASnap: TSimSnapshot): Cardinal;

    procedure DrawLineOpt(ABmp: TBGRABitmap; X1, Y1, X2, Y2: Single;
      AColor: TBGRAPixel; AWidth: Single); inline;
    procedure DrawDashedLine(ABmp: TBGRABitmap; X1, Y1, X2, Y2, ADashPx, AGapPx: Single;
      AColor: TBGRAPixel; AWidth: Single);
    procedure DrawDashedCircle(ABmp: TBGRABitmap; CX, CY, ARadius: Single;
      ASegments: Integer; AColor: TBGRAPixel; AWidth: Single);
    procedure DrawTextPill(ABmp: TBGRABitmap; AX, AY: Integer; const AText: string;
      ATextColor, ABgColor: TBGRAPixel; AAlign: TAlignment = taCenter);

    procedure DrawTacticalGrid(ACamera: TViewportCamera);
    procedure DrawDetectedHazards(const ASnap: TSimSnapshot; ACamera: TViewportCamera);
    procedure DrawScienceSites(const ASnap: TSimSnapshot; ACamera: TViewportCamera);
    procedure DrawCommandRoutes(const ASnap: TSimSnapshot; ACamera: TViewportCamera);
    procedure DrawSelectionReticle(const ASnap: TSimSnapshot; ACamera: TViewportCamera);
  public
    constructor Create;
    destructor Destroy; override;

    { Configures vector antialiasing and visibility toggles from app_settings.ini. }
    procedure Configure(AAntialiasVectors: Boolean; AShowGrid: Boolean = True;
      AShowSiteLabels: Boolean = True);

    { Marks the cached overlay dirty so the next UpdateCache forces a redraw. }
    procedure Invalidate; inline;

    { Updates the active map selection reticle state and marks dirty on change. }
    procedure SetSelection(ASelType: TSelectionType; ATargetIndex: Integer;
      const AWorldPos: TVec2f);

    { Rebuilds the cached overlay bitmap only when camera transform, viewport size,
      or tactical snapshot hash changed (or when AForce = True). Returns True if redrawn. }
    function UpdateCache(const ASnap: TSimSnapshot; ACamera: TViewportCamera;
      AForce: Boolean = False): Boolean;

    { Fast sparse-zero scanline alpha composite onto the active viewport frame buffer. }
    procedure CompositeToViewport(ADest: TBGRABitmap);

    { Draws lightweight screen-space tactical HUD widgets (bottom-left metric scale bar
      and top-right compact North/Sun/Orbiter azimuth compass) directly onto ADest. }
    procedure DrawViewportHUDWidgets(ADest: TBGRABitmap; ACamera: TViewportCamera;
      ASunAzimuthDeg, ASunElevationDeg, AOrbiterAzimuthDeg: Single;
      AOrbiterWindowOpen: Boolean);

    property AntialiasVectors: Boolean read FAntialiasVectors write FAntialiasVectors;
    property ShowGrid: Boolean read FShowGrid write FShowGrid;
    property ShowSiteLabels: Boolean read FShowSiteLabels write FShowSiteLabels;
    property Buffer: TBGRABitmap read FBuffer;
  end;

implementation

const
  DEG_TO_RAD = Pi / 180.0;

function PtF(AX, AY: Single): TPointF; inline;
begin
  Result.x := AX;
  Result.y := AY;
end;

{$PUSH}
{$R-}
{$Q-}
procedure HashMixCardinal(var AHash: Cardinal; AVal: Cardinal); inline;
begin
  AHash := (AHash xor AVal) * 16777619;
end;

procedure HashMixSingle(var AHash: Cardinal; AVal: Single); inline;
var
  Bits: Cardinal;
begin
  Bits := PCardinal(@AVal)^;
  AHash := (AHash xor Bits) * 16777619;
end;
{$POP}

{ TOverlayCache }

constructor TOverlayCache.Create;
begin
  inherited Create;
  FBuffer := nil;
  FWidth := 0;
  FHeight := 0;

  FAntialiasVectors := True;
  FShowGrid := True;
  FShowSiteLabels := True;
  FDirty := True;

  FLastCamCenter := Vec2f(-1.0, -1.0);
  FLastCamZoom := -1.0;
  FLastStateHash := 0;

  FSelType := selNone;
  FSelTargetIndex := -1;
  FSelWorldPos := Vec2f(0.0, 0.0);
end;

destructor TOverlayCache.Destroy;
begin
  FreeAndNil(FBuffer);
  inherited Destroy;
end;

procedure TOverlayCache.Configure(AAntialiasVectors: Boolean;
  AShowGrid: Boolean; AShowSiteLabels: Boolean);
begin
  if (FAntialiasVectors <> AAntialiasVectors) or
     (FShowGrid <> AShowGrid) or
     (FShowSiteLabels <> AShowSiteLabels) then
  begin
    FAntialiasVectors := AAntialiasVectors;
    FShowGrid := AShowGrid;
    FShowSiteLabels := AShowSiteLabels;
    FDirty := True;
  end;
end;

procedure TOverlayCache.Invalidate; inline;
begin
  FDirty := True;
end;

procedure TOverlayCache.SetSelection(ASelType: TSelectionType;
  ATargetIndex: Integer; const AWorldPos: TVec2f);
begin
  if (FSelType <> ASelType) or
     (FSelTargetIndex <> ATargetIndex) or
     (Abs(FSelWorldPos.X - AWorldPos.X) > 0.05) or
     (Abs(FSelWorldPos.Y - AWorldPos.Y) > 0.05) then
  begin
    FSelType := ASelType;
    FSelTargetIndex := ATargetIndex;
    FSelWorldPos := AWorldPos;
    FDirty := True;
  end;
end;

procedure TOverlayCache.EnsureBufferSize(AWidth, AHeight: Integer);
begin
  if AWidth < 1 then AWidth := 1;
  if AHeight < 1 then AHeight := 1;

  if (FBuffer <> nil) and (FWidth = AWidth) and (FHeight = AHeight) then
    Exit;

  FWidth := AWidth;
  FHeight := AHeight;

  if FBuffer = nil then
    FBuffer := TBGRABitmap.Create(FWidth, FHeight)
  else
    FBuffer.SetSize(FWidth, FHeight);

  FBuffer.FontName := 'Consolas';
  FBuffer.FontQuality := fqFineAntialiasing;
  FDirty := True;
end;

function TOverlayCache.ComputeTacticalHash(const ASnap: TSimSnapshot): Cardinal;
var
  I: Integer;
  H: Cardinal;
begin
  H := 2166136261;

  // Science site visual states (exclude smooth progress ticks to avoid per-frame redraws)
  HashMixCardinal(H, Cardinal(ASnap.SiteCount));
  for I := 0 to ASnap.SiteCount - 1 do
  begin
    HashMixSingle(H, ASnap.Sites[I].Pos.X);
    HashMixSingle(H, ASnap.Sites[I].Pos.Y);
    HashMixCardinal(H,
      Cardinal(Ord(ASnap.Sites[I].IsPrimary)) or
      (Cardinal(Ord(ASnap.Sites[I].IsCollected)) shl 1) or
      (Cardinal(Ord(ASnap.Sites[I].IsUploaded)) shl 2)
    );
  end;

  // Detected micro-hazards only
  HashMixCardinal(H, Cardinal(ASnap.HazardCount));
  for I := 0 to ASnap.HazardCount - 1 do
  begin
    if ASnap.Hazards[I].Detected then
    begin
      HashMixCardinal(H, Cardinal(I) or (Cardinal(Ord(ASnap.Hazards[I].Kind)) shl 8) or
        (Cardinal(Ord(ASnap.Hazards[I].Triggered)) shl 16));
      HashMixSingle(H, ASnap.Hazards[I].Pos.X);
      HashMixSingle(H, ASnap.Hazards[I].Pos.Y);
    end;
  end;

  // Active, queued, in-transit, and draft waypoint routes
  HashMixCardinal(H, Cardinal(ASnap.CommandCount));
  for I := 0 to ASnap.CommandCount - 1 do
  begin
    if (ASnap.Commands[I].CmdType = cmdMoveTo) and
       (ASnap.Commands[I].Status in [csDraft, csInTransit, csQueued, csExecuting]) then
    begin
      HashMixCardinal(H, Cardinal(ASnap.Commands[I].CmdId));
      HashMixCardinal(H, Cardinal(Ord(ASnap.Commands[I].Status)));
      HashMixSingle(H, ASnap.Commands[I].TargetPos.X);
      HashMixSingle(H, ASnap.Commands[I].TargetPos.Y);
    end;
  end;

  // Static selection state (selRover is rendered dynamically on live rover pose)
  HashMixCardinal(H, Cardinal(Ord(FSelType)));
  HashMixCardinal(H, Cardinal(FSelTargetIndex));
  if FSelType <> selRover then
  begin
    HashMixSingle(H, FSelWorldPos.X);
    HashMixSingle(H, FSelWorldPos.Y);
  end;

  Result := H;
end;

procedure TOverlayCache.DrawLineOpt(ABmp: TBGRABitmap; X1, Y1, X2, Y2: Single;
  AColor: TBGRAPixel; AWidth: Single); inline;
begin
  if FAntialiasVectors then
    ABmp.DrawLineAntialias(X1, Y1, X2, Y2, AColor, AWidth)
  else
    ABmp.DrawLine(Round(X1), Round(Y1), Round(X2), Round(Y2), AColor, True);
end;

procedure TOverlayCache.DrawDashedLine(ABmp: TBGRABitmap; X1, Y1, X2, Y2,
  ADashPx, AGapPx: Single; AColor: TBGRAPixel; AWidth: Single);
var
  DX, DY, Dist, InvDist, UX, UY, Pos, NextPos, Step: Single;
begin
  DX := X2 - X1;
  DY := Y2 - Y1;
  Dist := Sqrt(DX * DX + DY * DY);
  if Dist < 0.5 then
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
      ABmp,
      X1 + UX * Pos, Y1 + UY * Pos,
      X1 + UX * NextPos, Y1 + UY * NextPos,
      AColor, AWidth
    );
    Pos := Pos + Step;
  end;
end;

procedure TOverlayCache.DrawDashedCircle(ABmp: TBGRABitmap; CX, CY, ARadius: Single;
  ASegments: Integer; AColor: TBGRAPixel; AWidth: Single);
var
  I: Integer;
  Ang0, Ang1, StepAng: Single;
begin
  if (ARadius < 2.0) or (ASegments < 4) then
    Exit;

  StepAng := (2.0 * Pi) / Single(ASegments);
  for I := 0 to ASegments - 1 do
  begin
    if (I and 1) <> 0 then
      Continue;
    Ang0 := Single(I) * StepAng;
    Ang1 := Ang0 + StepAng * 0.85;
    DrawLineOpt(
      ABmp,
      CX + Cos(Ang0) * ARadius, CY + Sin(Ang0) * ARadius,
      CX + Cos(Ang1) * ARadius, CY + Sin(Ang1) * ARadius,
      AColor, AWidth
    );
  end;
end;

procedure TOverlayCache.DrawTextPill(ABmp: TBGRABitmap; AX, AY: Integer;
  const AText: string; ATextColor, ABgColor: TBGRAPixel; AAlign: TAlignment);
var
  TS: TSize;
  BoxL, BoxT, BoxR, BoxB: Integer;
begin
  if AText = '' then
    Exit;

  TS := ABmp.TextSize(AText);
  case AAlign of
    taCenter:       BoxL := AX - (TS.cx div 2) - 4;
    taRightJustify: BoxL := AX - TS.cx - 6;
  else
    BoxL := AX - 3;
  end;

  BoxT := AY - 1;
  BoxR := BoxL + TS.cx + 8;
  BoxB := BoxT + TS.cy + 2;

  ABmp.FillRect(BoxL, BoxT, BoxR, BoxB, ABgColor, dmDrawWithTransparency);
  ABmp.TextOut(BoxL + 4, BoxT + 1, AText, ATextColor, taLeftJustify);
end;

procedure TOverlayCache.DrawTacticalGrid(ACamera: TViewportCamera);
var
  Vis: TWorldRect;
  StepM, GX, GY, SX, SY: Integer;
  GridClr, BorderClr, LabelClr, PillBg: TBGRAPixel;
  Pt: TPoint;
begin
  if not FShowGrid then
    Exit;

  Vis := ACamera.GetVisibleWorldRect;

  // Adapt grid spacing automatically at 50% zoom so lines never clutter the viewport
  if ACamera.Zoom < 0.65 then
    StepM := MAP_GRID_SPACING_M * 2
  else
    StepM := MAP_GRID_SPACING_M;

  GridClr   := BGRA(140, 175, 200, 34);
  BorderClr := BGRA(64, 200, 232, 95);
  LabelClr  := BGRA(165, 190, 208, 170);
  PillBg    := BGRA(16, 22, 30, 155);

  FBuffer.FontHeight := 11;
  FBuffer.FontStyle := [];

  // Vertical Easting grid lines (+X)
  GX := Max(0, Floor(Vis.MinX / StepM) * StepM);
  while GX <= Min(MAP_SIZE_PX, Ceil(Vis.MaxX)) do
  begin
    Pt := ACamera.WorldToScreen(Vec2f(Single(GX), 0.0));
    SX := Pt.X;
    if (SX >= 0) and (SX < FWidth) then
    begin
      if (GX = 0) or (GX = MAP_SIZE_PX) then
        FBuffer.DrawLine(SX, 0, SX, FHeight - 1, BorderClr, True)
      else
        FBuffer.DrawLine(SX, 0, SX, FHeight - 1, GridClr, True);

      if (SX > 34) and (SX < FWidth - 34) then
        DrawTextPill(FBuffer, SX, 5, IntToStr(GX) + 'm', LabelClr, PillBg, taCenter);
    end;
    Inc(GX, StepM);
  end;

  // Horizontal Northing grid lines (+Y)
  GY := Max(0, Floor(Vis.MinY / StepM) * StepM);
  while GY <= Min(MAP_SIZE_PX, Ceil(Vis.MaxY)) do
  begin
    Pt := ACamera.WorldToScreen(Vec2f(0.0, Single(GY)));
    SY := Pt.Y;
    if (SY >= 0) and (SY < FHeight) then
    begin
      if (GY = 0) or (GY = MAP_SIZE_PX) then
        FBuffer.DrawLine(0, SY, FWidth - 1, SY, BorderClr, True)
      else
        FBuffer.DrawLine(0, SY, FWidth - 1, SY, GridClr, True);

      if (SY > 22) and (SY < FHeight - 28) then
        DrawTextPill(FBuffer, 8, SY - 7, IntToStr(GY) + 'm', LabelClr, PillBg, taLeftJustify);
    end;
    Inc(GY, StepM);
  end;
end;

procedure TOverlayCache.DrawDetectedHazards(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera);
var
  I: Integer;
  H: THiddenHazard;
  SX, SY, Rpx: Single;
  Tri: array[0..2] of TPointF;
  FillClr, EdgeClr: TBGRAPixel;
begin
  for I := 0 to ASnap.HazardCount - 1 do
  begin
    H := ASnap.Hazards[I];
    if not H.Detected then
      Continue;
    if not ACamera.IsWorldCircleVisible(H.Pos, H.RadiusM + 10.0) then
      Continue;

    ACamera.WorldToScreenF(H.Pos, SX, SY);
    Rpx := Max(5.0, ACamera.MetersToPixels(H.RadiusM));

    case H.Kind of
      htHiddenRock:
        begin
          if H.Triggered then
          begin
            FillClr := BGRA(224, 64, 64, 150);
            EdgeClr := BGRA(255, 110, 110, 235);
          end
          else
          begin
            FillClr := BGRA(232, 148, 42, 130);
            EdgeClr := BGRA(248, 188, 68, 235);
          end;

          // Tactical warning triangle for LiDAR-detected hidden boulder
          Tri[0] := PtF(SX, SY - Rpx);
          Tri[1] := PtF(SX - Rpx * 0.92, SY + Rpx * 0.72);
          Tri[2] := PtF(SX + Rpx * 0.92, SY + Rpx * 0.72);

          FBuffer.FillPolyAntialias(Tri, FillClr);
          FBuffer.DrawPolygonAntialias(Tri, EdgeClr, 1.5);
        end;

      htSoftSandPocket:
        begin
          if H.Triggered then
          begin
            FillClr := BGRA(220, 108, 48, 85);
            EdgeClr := BGRA(245, 140, 62, 225);
          end
          else
          begin
            FillClr := BGRA(218, 168, 64, 62);
            EdgeClr := BGRA(238, 192, 84, 210);
          end;

          FBuffer.FillEllipseAntialias(SX, SY, Rpx, Rpx, FillClr);
          DrawDashedCircle(FBuffer, SX, SY, Rpx, 16, EdgeClr, 1.4);
        end;
    end;
  end;
end;

procedure TOverlayCache.DrawScienceSites(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera);
var
  I: Integer;
  Site: TScienceSite;
  SX, SY, RingPx, Sz: Single;
  Diamond: array[0..3] of TPointF;
  FillClr, EdgeClr, RingClr, TextClr, PillBg: TBGRAPixel;
  TagStr: string;
begin
  FBuffer.FontHeight := 11;
  FBuffer.FontStyle := [fsBold];
  PillBg := BGRA(14, 20, 28, 195);

  for I := 0 to ASnap.SiteCount - 1 do
  begin
    Site := ASnap.Sites[I];
    if not ACamera.IsWorldCircleVisible(Site.Pos, SITE_INTERACT_RADIUS_M + 36.0) then
      Continue;

    ACamera.WorldToScreenF(Site.Pos, SX, SY);
    RingPx := ACamera.MetersToPixels(SITE_INTERACT_RADIUS_M);

    // Status-coded tactical color scheme
    if Site.IsUploaded then
    begin
      FillClr := BGRA(56, 200, 104, 195);
      EdgeClr := BGRA(140, 245, 170, 255);
      RingClr := BGRA(56, 200, 104, 85);
      TextClr := BGRA(140, 240, 172, 245);
      TagStr  := string(Site.Id) + ' [UP]';
    end
    else if Site.IsCollected then
    begin
      FillClr := BGRA(232, 168, 48, 205);
      EdgeClr := BGRA(255, 220, 118, 255);
      RingClr := BGRA(232, 168, 48, 100);
      TextClr := BGRA(248, 208, 100, 245);
      TagStr  := string(Site.Id) + ' [BUF]';
    end
    else if Site.IsPrimary then
    begin
      FillClr := BGRA(64, 200, 232, 190);
      EdgeClr := BGRA(180, 242, 255, 255);
      RingClr := BGRA(64, 200, 232, 105);
      TextClr := BGRA(224, 236, 246, 250);
      TagStr  := string(Site.Id);
    end
    else
    begin
      FillClr := BGRA(128, 168, 196, 155);
      EdgeClr := BGRA(192, 218, 236, 235);
      RingClr := BGRA(128, 168, 196, 75);
      TextClr := BGRA(184, 204, 220, 230);
      TagStr  := string(Site.Id) + ' (B)';
    end;

    // 12m drill/spectrometer operational radius halo
    if RingPx >= 5.0 then
      DrawDashedCircle(FBuffer, SX, SY, RingPx, 20, RingClr, 1.2);

    // Primary target = crisp diamond; Bonus target = compact beacon circle
    if Site.IsPrimary then
    begin
      Sz := 8.5;
      Diamond[0] := PtF(SX, SY - Sz);
      Diamond[1] := PtF(SX + Sz, SY);
      Diamond[2] := PtF(SX, SY + Sz);
      Diamond[3] := PtF(SX - Sz, SY);
      FBuffer.FillPolyAntialias(Diamond, FillClr);
      FBuffer.DrawPolygonAntialias(Diamond, EdgeClr, 1.8);
      FBuffer.FillEllipseAntialias(SX, SY, 2.2, 2.2, BGRA(16, 22, 30, 240));
    end
    else
    begin
      FBuffer.FillEllipseAntialias(SX, SY, 6.0, 6.0, FillClr);
      FBuffer.EllipseAntialias(SX, SY, 6.0, 6.0, EdgeClr, 1.6);
    end;

    if FShowSiteLabels then
      DrawTextPill(FBuffer, Round(SX), Round(SY + 12.0), TagStr, TextClr, PillBg, taCenter);
  end;
end;

procedure TOverlayCache.DrawCommandRoutes(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera);
var
  I, WpNum: Integer;
  Cmd: TRoverCommand;
  HasPrev: Boolean;
  PrevPos: TVec2f;
  X1, Y1, X2, Y2: Single;
  LineClr, NodeFill, NodeEdge, TextClr, PillBg: TBGRAPixel;
  Badge: string;
begin
  HasPrev := False;
  PrevPos := Vec2f(0.0, 0.0);
  WpNum := 0;

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [fsBold];
  PillBg := BGRA(16, 22, 30, 195);

  for I := 0 to ASnap.CommandCount - 1 do
  begin
    Cmd := ASnap.Commands[I];
    if Cmd.CmdType <> cmdMoveTo then
      Continue;
    if not (Cmd.Status in [csDraft, csInTransit, csQueued, csExecuting]) then
      Continue;

    Inc(WpNum);

    case Cmd.Status of
      csExecuting:
        begin
          LineClr  := BGRA(56, 220, 128, 225);
          NodeFill := BGRA(40, 188, 96, 230);
          NodeEdge := BGRA(170, 255, 196, 255);
          TextClr  := BGRA(160, 250, 188, 250);
        end;
      csQueued:
        begin
          LineClr  := BGRA(64, 200, 232, 210);
          NodeFill := BGRA(32, 136, 174, 225);
          NodeEdge := BGRA(148, 234, 255, 255);
          TextClr  := BGRA(170, 238, 255, 245);
        end;
      csInTransit:
        begin
          LineClr  := BGRA(232, 168, 48, 205);
          NodeFill := BGRA(176, 118, 24, 220);
          NodeEdge := BGRA(255, 214, 112, 255);
          TextClr  := BGRA(255, 214, 112, 245);
        end;
    else
      begin
        // csDraft (staged local planning path prior to Uplink)
        LineClr  := BGRA(120, 216, 242, 175);
        NodeFill := BGRA(28, 62, 82, 205);
        NodeEdge := BGRA(138, 224, 248, 235);
        TextClr  := BGRA(190, 235, 248, 235);
      end;
    end;

    ACamera.WorldToScreenF(Cmd.TargetPos, X2, Y2);

    // Draw waypoint-to-waypoint static chain segment
    if HasPrev then
    begin
      if ACamera.IsWorldPointVisible(PrevPos, 64.0) or
         ACamera.IsWorldPointVisible(Cmd.TargetPos, 64.0) then
      begin
        ACamera.WorldToScreenF(PrevPos, X1, Y1);
        if Cmd.Status in [csDraft, csInTransit] then
          DrawDashedLine(FBuffer, X1, Y1, X2, Y2, 7.0, 5.0, LineClr, 2.0)
        else
          DrawLineOpt(FBuffer, X1, Y1, X2, Y2, LineClr, 2.2);
      end;
    end;

    // Draw waypoint marker node & index badge
    if ACamera.IsWorldPointVisible(Cmd.TargetPos, 24.0) then
    begin
      FBuffer.FillEllipseAntialias(X2, Y2, 5.2, 5.2, NodeFill);
      FBuffer.EllipseAntialias(X2, Y2, 5.2, 5.2, NodeEdge, 1.5);

      if Cmd.Status = csDraft then
        Badge := 'D' + IntToStr(WpNum)
      else
        Badge := 'W' + IntToStr(WpNum);

      DrawTextPill(FBuffer, Round(X2 + 9.0), Round(Y2 - 14.0), Badge, TextClr, PillBg, taLeftJustify);
    end;

    PrevPos := Cmd.TargetPos;
    HasPrev := True;
  end;
end;

procedure TOverlayCache.DrawSelectionReticle(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera);
var
  TargetPos: TVec2f;
  SX, SY, HalfSz, Arm: Single;
  Clr: TBGRAPixel;
begin
  // Live rover selection reticle is drawn in the dynamic pass so it follows interpolation
  if FSelType in [selNone, selRover] then
    Exit;

  TargetPos := FSelWorldPos;
  if (FSelType = selScienceSite) and
     (FSelTargetIndex >= 0) and (FSelTargetIndex < ASnap.SiteCount) then
    TargetPos := ASnap.Sites[FSelTargetIndex].Pos
  else if (FSelType = selHazard) and
          (FSelTargetIndex >= 0) and (FSelTargetIndex < ASnap.HazardCount) then
    TargetPos := ASnap.Hazards[FSelTargetIndex].Pos;

  if not ACamera.IsWorldPointVisible(TargetPos, 32.0) then
    Exit;

  ACamera.WorldToScreenF(TargetPos, SX, SY);
  HalfSz := 16.0;
  Arm := 6.0;
  Clr := BGRA(64, 224, 255, 245);

  // Four crisp tactical corner brackets around selected world coordinate/entity
  DrawLineOpt(FBuffer, SX - HalfSz, SY - HalfSz, SX - HalfSz + Arm, SY - HalfSz, Clr, 2.0);
  DrawLineOpt(FBuffer, SX - HalfSz, SY - HalfSz, SX - HalfSz, SY - HalfSz + Arm, Clr, 2.0);

  DrawLineOpt(FBuffer, SX + HalfSz, SY - HalfSz, SX + HalfSz - Arm, SY - HalfSz, Clr, 2.0);
  DrawLineOpt(FBuffer, SX + HalfSz, SY - HalfSz, SX + HalfSz, SY - HalfSz + Arm, Clr, 2.0);

  DrawLineOpt(FBuffer, SX - HalfSz, SY + HalfSz, SX - HalfSz + Arm, SY + HalfSz, Clr, 2.0);
  DrawLineOpt(FBuffer, SX - HalfSz, SY + HalfSz, SX - HalfSz, SY + HalfSz - Arm, Clr, 2.0);

  DrawLineOpt(FBuffer, SX + HalfSz, SY + HalfSz, SX + HalfSz - Arm, SY + HalfSz, Clr, 2.0);
  DrawLineOpt(FBuffer, SX + HalfSz, SY + HalfSz, SX + HalfSz, SY + HalfSz - Arm, Clr, 2.0);
end;

function TOverlayCache.UpdateCache(const ASnap: TSimSnapshot;
  ACamera: TViewportCamera; AForce: Boolean): Boolean;
var
  CamMoved: Boolean;
  CurHash: Cardinal;
begin
  Result := False;
  if ACamera = nil then
    Exit;

  EnsureBufferSize(ACamera.ViewportWidth, ACamera.ViewportHeight);

  CamMoved := (Abs(ACamera.Center.X - FLastCamCenter.X) > 0.01) or
              (Abs(ACamera.Center.Y - FLastCamCenter.Y) > 0.01) or
              (Abs(ACamera.Zoom - FLastCamZoom) > 0.0001);

  CurHash := ComputeTacticalHash(ASnap);

  if (not AForce) and (not FDirty) and (not CamMoved) and (CurHash = FLastStateHash) then
    Exit;

  FBuffer.FillTransparent;

  DrawTacticalGrid(ACamera);
  DrawDetectedHazards(ASnap, ACamera);
  DrawCommandRoutes(ASnap, ACamera);
  DrawScienceSites(ASnap, ACamera);
  DrawSelectionReticle(ASnap, ACamera);

  FBuffer.InvalidateBitmap;

  FLastCamCenter := ACamera.Center;
  FLastCamZoom := ACamera.Zoom;
  FLastStateHash := CurHash;
  FDirty := False;
  Result := True;
end;

procedure TOverlayCache.CompositeToViewport(ADest: TBGRABitmap);
var
  W, H, X, Y, A, InvA: Integer;
  SrcRow, DstRow: PBGRAPixel;
begin
  if (ADest = nil) or (FBuffer = nil) then
    Exit;

  W := Min(ADest.Width, FBuffer.Width);
  H := Min(ADest.Height, FBuffer.Height);
  if (W <= 0) or (H <= 0) then
    Exit;

  // Sparse-zero scanline blender skips >95% empty transparent pixels on Win32 CPU
  for Y := 0 to H - 1 do
  begin
    SrcRow := FBuffer.ScanLine[Y];
    DstRow := ADest.ScanLine[Y];
    for X := 0 to W - 1 do
    begin
      if PLongWord(SrcRow)^ <> 0 then
      begin
        A := SrcRow^.alpha;
        if A = 255 then
        begin
          DstRow^ := SrcRow^;
        end
        else if A > 0 then
        begin
          InvA := 256 - A;
          DstRow^.red   := Byte((DstRow^.red   * InvA + SrcRow^.red   * A) shr 8);
          DstRow^.green := Byte((DstRow^.green * InvA + SrcRow^.green * A) shr 8);
          DstRow^.blue  := Byte((DstRow^.blue  * InvA + SrcRow^.blue  * A) shr 8);
        end;
      end;
      Inc(SrcRow);
      Inc(DstRow);
    end;
  end;

  ADest.InvalidateBitmap;
end;

procedure TOverlayCache.DrawViewportHUDWidgets(ADest: TBGRABitmap;
  ACamera: TViewportCamera; ASunAzimuthDeg, ASunElevationDeg,
  AOrbiterAzimuthDeg: Single; AOrbiterWindowOpen: Boolean);
var
  BarMeters, BarPx, BaseX, BaseY: Integer;
  CX, CY, R, Rad, UX, UY: Single;
  BgClr, BorderClr, TextClr, SunClr, OrbClr: TBGRAPixel;
begin
  if (ADest = nil) or (ACamera = nil) then
    Exit;
  if (ADest.Width < 200) or (ADest.Height < 140) then
    Exit;

  BgClr     := BGRA(18, 24, 34, 195);
  BorderClr := BGRA(78, 102, 126, 210);
  TextClr   := BGRA(218, 230, 242, 235);

  ADest.FontName := 'Consolas';
  ADest.FontQuality := fqFineAntialiasing;
  ADest.FontHeight := 11;
  ADest.FontStyle := [fsBold];

  // 1. Bottom-left metric scale bar (adapts cleanly to 50%..200% zoom)
  if ACamera.Zoom >= 1.50 then
    BarMeters := 50
  else if ACamera.Zoom >= 0.75 then
    BarMeters := 100
  else
    BarMeters := 200;

  BarPx := Round(ACamera.MetersToPixels(Single(BarMeters)));
  BaseX := 16;
  BaseY := ADest.Height - 24;

  ADest.FillRect(BaseX - 8, BaseY - 20, BaseX + BarPx + 14, BaseY + 12, BgClr, dmDrawWithTransparency);
  ADest.Rectangle(BaseX - 8, BaseY - 20, BaseX + BarPx + 14, BaseY + 12, BorderClr, dmDrawWithTransparency);

  ADest.DrawLine(BaseX, BaseY, BaseX + BarPx, BaseY, TextClr, True);
  ADest.DrawLine(BaseX, BaseY - 5, BaseX, BaseY + 3, TextClr, True);
  ADest.DrawLine(BaseX + (BarPx div 2), BaseY - 3, BaseX + (BarPx div 2), BaseY + 2, BorderClr, True);
  ADest.DrawLine(BaseX + BarPx, BaseY - 5, BaseX + BarPx, BaseY + 3, TextClr, True);

  ADest.TextOut(BaseX + (BarPx div 2), BaseY - 17,
    Format('%d m  (%d%%)', [BarMeters, ACamera.ZoomPercent]), TextClr, taCenter);

  // 2. Top-right mini tactical compass (North + Sun azimuth + Orbiter azimuth)
  R := 24.0;
  CX := Single(ADest.Width) - 42.0;
  CY := 42.0;

  ADest.FillEllipseAntialias(CX, CY, R + 4.0, R + 4.0, BgClr);
  ADest.EllipseAntialias(CX, CY, R + 4.0, R + 4.0, BorderClr, 1.4);

  // North reference tick & label
  DrawLineOpt(ADest, CX, CY - R + 5.0, CX, CY - R - 2.0, BGRA(235, 92, 82, 240), 1.8);
  ADest.TextOut(Round(CX), Round(CY - R + 5.0), 'N', BGRA(235, 110, 98, 245), taCenter);

  // Orbiter relay azimuth vector (cyan if window open, muted slate if closed)
  Rad := AOrbiterAzimuthDeg * DEG_TO_RAD;
  UX := Sin(Rad);
  UY := -Cos(Rad);
  if AOrbiterWindowOpen then
    OrbClr := BGRA(64, 212, 245, 240)
  else
    OrbClr := BGRA(124, 146, 168, 165);
  DrawLineOpt(ADest, CX, CY, CX + UX * (R - 3.0), CY + UY * (R - 3.0), OrbClr, 1.8);
  ADest.FillEllipseAntialias(CX + UX * (R - 3.0), CY + UY * (R - 3.0), 2.8, 2.8, OrbClr);

  // Sun azimuth vector (golden-amber when above horizon)
  if ASunElevationDeg > 0.5 then
  begin
    Rad := ASunAzimuthDeg * DEG_TO_RAD;
    UX := Sin(Rad);
    UY := -Cos(Rad);
    SunClr := BGRA(250, 204, 72, 245);
    DrawLineOpt(ADest, CX, CY, CX + UX * (R - 5.0), CY + UY * (R - 5.0), SunClr, 2.0);
    ADest.FillEllipseAntialias(CX + UX * (R - 5.0), CY + UY * (R - 5.0), 3.4, 3.4, SunClr);
  end;

  ADest.FillEllipseAntialias(CX, CY, 2.0, 2.0, TextClr);
end;

end.

