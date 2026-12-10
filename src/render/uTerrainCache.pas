unit uTerrainCache;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Types,
  Math,
  BGRABitmap,
  BGRABitmapTypes,
  uAppConsts,
  uAppTypes,
  uSimSnapshot,
  uTerrainMap,
  uCommOrbiter,
  uViewportCamera;

type
  { Multi-layer Win32 CPU-optimized planetary map cache and single-pass viewport compositor.
    Memory footprint (~32.5 MB total for 2048x2048 tactical map):
      - FBaseMap    : 2048x2048 TBGRABitmap (16 MB) — Albedo + Hillshade + Contours + Slope Heatmap
      - FTrackMap   : 2048x2048 TBGRABitmap (16 MB) — Persistent rover wheel tracks
      - FShadowGrid :  512x512  Byte mask  (256 KB) — Dynamic sun shadows (bilinearly smoothed)
      - FLosGrid    :  512x512  Byte mask  (256 KB) — Static orbiter LOS comm-block mask
    Zero heap allocation during 60 FPS CompositeToViewport passes. }
  TTerrainCache = class
  private
    FWidth: Integer;
    FHeight: Integer;
    FMaskSize: Integer;
    FIsReady: Boolean;

    FBaseMap: TBGRABitmap;
    FTrackMap: TBGRABitmap;
    FShadowGrid: array of Byte;
    FLosGrid: array of Byte;

    // Dirty-tracking state to eliminate redundant rebuilds
    FBuiltStaticLayers: TMapLayerFlags;
    FBuiltSeed: Cardinal;
    FShadowAngleStepDeg: Single;
    FLastShadowSunAz: Single;
    FLastShadowSunEl: Single;
    FHasShadowData: Boolean;
    FLastLosAzimuthDeg: Single;
    FHasLosData: Boolean;

    procedure EnsureBuffersAllocated(AWidth, AHeight: Integer);
    procedure BlendTrackPixel(AX, AY: Integer; AR, AG, AB, AAlpha: Byte); inline;
    procedure StampTrackSegment(AX0, AY0, AX1, AY1: Integer; AR, AG, AB, AAlpha: Byte;
      AWide: Boolean);
    procedure BuildBaseMap(ATerrain: TTerrainMap; ALayers: TMapLayerFlags);
  public
    constructor Create;
    destructor Destroy; override;

    { Configures dynamic shadow redraw angle step threshold (degrees). }
    procedure Configure(AShadowAngleStepDeg: Single);

    { Builds all static terrain caches (Layer 1 base, LOS occlusion mask) and clears
      persistent Layer 2 wheel tracks when loading or restarting a mission. }
    procedure BuildForMission(ATerrain: TTerrainMap; const AScenario: TScenarioConfig;
      ALayers: TMapLayerFlags);

    { Rebuilds Layer 1 base bitmap only when static overlay flags (mlContours,
      mlSlopeHeatmap) change. }
    procedure SyncStaticLayers(ATerrain: TTerrainMap; ALayers: TMapLayerFlags);

    { Recomputes 512x512 sun shadow mask only when solar azimuth or elevation shifts
      beyond ShadowAngleStepDeg (or when AForce = True). }
    function UpdateSunShadows(ATerrain: TTerrainMap; ASunAzimuthDeg,
      ASunElevationDeg: Single; AForce: Boolean = False): Boolean;

    { Recomputes 512x512 orbiter line-of-sight communication occlusion mask. }
    procedure UpdateLOSMap(ATerrain: TTerrainMap; AOrbiterAzimuthDeg: Single;
      AOrbiterElevDeg: Single = ORBITER_NOMINAL_ELEV_DEG; AForce: Boolean = False);

    { Clears persistent Layer 2 rover wheel tracks. }
    procedure ClearWheelTracks;

    { Permanently stamps a single rover wheel track segment onto Layer 2. }
    procedure StampWheelTrack(const AStamp: TWheelTrackStamp);

    { Permanently stamps a batch of drained wheel track segments onto Layer 2. }
    procedure StampWheelTracks(const AStamps: array of TWheelTrackStamp; ACount: Integer);

    { Zero-allocation single-pass fixed-point compositor blitting visible Layer 1 terrain,
      Layer 2 tracks, bilinearly smoothed sun shadows, and LOS comm-block overlay
      directly into the viewport TBGRABitmap. }
    procedure CompositeToViewport(ADest: TBGRABitmap; ACamera: TViewportCamera;
      ALayers: TMapLayerFlags);

    property IsReady: Boolean read FIsReady;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property BaseMap: TBGRABitmap read FBaseMap;
    property LastShadowSunAz: Single read FLastShadowSunAz;
    property LastShadowSunEl: Single read FLastShadowSunEl;
  end;

implementation

const
  MASK_SHIFT        = 2;                     // 2048 -> 512 (4 meters per mask cell)
  MASK_STEP         = 1 shl MASK_SHIFT;      // 4
  MASK_SUB_MASK     = MASK_STEP - 1;         // 3
  DEG_TO_RAD        = Pi / 180.0;
  STATIC_BASE_MASK  = [mlContours, mlSlopeHeatmap];

  SHADOW_DAY_ALPHA  = 132;                   // Daytime terrain shadow darkening strength
  SHADOW_NIGHT_ALPHA = 156;                  // Planetary night ambient darkening strength
  CONTOUR_MINOR_M   = 2.5;                   // Minor elevation contour interval (meters)
  CONTOUR_MAJOR_M   = 10.0;                  // Major elevation contour interval (meters)

{ TTerrainCache }

constructor TTerrainCache.Create;
begin
  inherited Create;
  FWidth := 0;
  FHeight := 0;
  FMaskSize := 0;
  FIsReady := False;

  FBaseMap := nil;
  FTrackMap := nil;
  SetLength(FShadowGrid, 0);
  SetLength(FLosGrid, 0);

  FBuiltStaticLayers := [];
  FBuiltSeed := 0;
  FShadowAngleStepDeg := SHADOW_ANGLE_STEP_DEG;
  FLastShadowSunAz := -999.0;
  FLastShadowSunEl := -999.0;
  FHasShadowData := False;
  FLastLosAzimuthDeg := -999.0;
  FHasLosData := False;
end;

destructor TTerrainCache.Destroy;
begin
  FreeAndNil(FBaseMap);
  FreeAndNil(FTrackMap);
  SetLength(FShadowGrid, 0);
  SetLength(FLosGrid, 0);
  inherited Destroy;
end;

procedure TTerrainCache.Configure(AShadowAngleStepDeg: Single);
begin
  FShadowAngleStepDeg := EnsureRange(AShadowAngleStepDeg, 0.25, 10.0);
end;

procedure TTerrainCache.EnsureBuffersAllocated(AWidth, AHeight: Integer);
begin
  if (FBaseMap <> nil) and (FWidth = AWidth) and (FHeight = AHeight) then
    Exit;

  FWidth := AWidth;
  FHeight := AHeight;
  FMaskSize := FWidth shr MASK_SHIFT;

  if FBaseMap = nil then
    FBaseMap := TBGRABitmap.Create(FWidth, FHeight)
  else
    FBaseMap.SetSize(FWidth, FHeight);

  if FTrackMap = nil then
    FTrackMap := TBGRABitmap.Create(FWidth, FHeight)
  else
    FTrackMap.SetSize(FWidth, FHeight);

  SetLength(FShadowGrid, FMaskSize * FMaskSize);
  SetLength(FLosGrid, FMaskSize * FMaskSize);
end;

procedure TTerrainCache.BuildBaseMap(ATerrain: TTerrainMap; ALayers: TMapLayerFlags);
var
  ElevPtr: PSingle;
  SurfPtr, SlopePtr: PByte;
  ShowContours, ShowSlope: Boolean;
  MinElev, InvElevRange: Single;
  W, H, X, WorldY, BmpY: Integer;
  RowIdx, PrevRow, NextRow, XPrev, XNext, Idx: Integer;
  DstRow: PBGRAPixel;
  ElevC, ElevR, ElevU, ElevNorm: Single;
  Gx, Gy, Shade: Single;
  BaseR, BaseG, BaseB, Grain, CIntR, CIntG, CIntB: Integer;
  SlopeVal: Byte;
  MinorC, MinorR, MinorU, MajorC, MajorR, MajorU: Integer;
  TintA, InvA, OverlayR, OverlayG, OverlayB: Integer;
  Hash: Cardinal;
begin
  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
    Exit;

  W := ATerrain.Width;
  H := ATerrain.Height;
  EnsureBuffersAllocated(W, H);

  ElevPtr := ATerrain.GetElevPtr;
  SurfPtr := ATerrain.GetSurfacePtr;
  SlopePtr := ATerrain.GetSlopePtr;
  if (ElevPtr = nil) or (SurfPtr = nil) or (SlopePtr = nil) then
    Exit;

  ShowContours := mlContours in ALayers;
  ShowSlope := mlSlopeHeatmap in ALayers;

  MinElev := ATerrain.MinElevation;
  if (ATerrain.MaxElevation - MinElev) > 0.01 then
    InvElevRange := 1.0 / (ATerrain.MaxElevation - MinElev)
  else
    InvElevRange := 0.0;

  // Render full 2048x2048 Layer 1 via direct scanline pointers (World +Y North -> Bitmap top)
  for WorldY := 0 to H - 1 do
  begin
    BmpY := (H - 1) - WorldY;
    DstRow := FBaseMap.ScanLine[BmpY];

    RowIdx := WorldY * W;
    if WorldY > 0 then
      PrevRow := (WorldY - 1) * W
    else
      PrevRow := RowIdx;
    if WorldY < H - 1 then
      NextRow := (WorldY + 1) * W
    else
      NextRow := RowIdx;

    for X := 0 to W - 1 do
    begin
      Idx := RowIdx + X;
      ElevC := ElevPtr[Idx];

      // 1. Soil surface base albedo
      case TTerrainSurface(SurfPtr[Idx]) of
        tsBedrock:
          begin
            BaseR := 96;
            BaseG := 86;
            BaseB := 78;
          end;
        tsLooseSand:
          begin
            BaseR := 168;
            BaseG := 124;
            BaseB := 84;
          end;
      else
        begin
          // Compact regolith
          BaseR := 134;
          BaseG := 94;
          BaseB := 68;
        end;
      end;

      // 2. Subtle hypsometric elevation gradient & deterministic micro-grain texture
     // 2. Subtle hypsometric elevation gradient & deterministic micro-grain texture
      ElevNorm := (ElevC - MinElev) * InvElevRange;
      Hash := Cardinal(((QWord(X) * 73856093) xor (QWord(WorldY) * 19349663)) and $FFFFFFFF);
      Hash := (Hash xor (Hash shr 13)) and 15;
      Grain := Integer(Hash) - 7;

      // 3. Static NW directional hillshading for crisp crater/ridge 3D readability
      if X > 0 then
        XPrev := X - 1
      else
        XPrev := X;
      if X < W - 1 then
        XNext := X + 1
      else
        XNext := X;

      ElevR := ElevPtr[RowIdx + XNext];
      ElevU := ElevPtr[NextRow + X];
      Gx := (ElevR - ElevPtr[RowIdx + XPrev]) * 0.5;
      Gy := (ElevU - ElevPtr[PrevRow + X]) * 0.5;

      // Dot surface normal against NW light direction (-0.55, +0.55, 0.63)
      Shade := 0.84 + (0.20 * ElevNorm) + ((-Gx * 0.52) + (Gy * 0.52));
      if Shade < 0.42 then
        Shade := 0.42
      else if Shade > 1.32 then
        Shade := 1.32;

      CIntR := Round(BaseR * Shade) + Grain;
      CIntG := Round(BaseG * Shade) + Grain;
      CIntB := Round(BaseB * Shade) + (Grain div 2);

      // 4. Optional slope risk heatmap (encoded in 0.25 deg units: 60=15d, 92=23d, 128=32d)
      if ShowSlope then
      begin
        SlopeVal := SlopePtr[Idx];
        if SlopeVal >= 128 then
        begin
          // Fatal rollover zone (>= 32 deg): high-visibility crimson
          TintA := 128;
          OverlayR := 228;
          OverlayG := 44;
          OverlayB := 44;
        end
        else if SlopeVal >= 92 then
        begin
          // High-slip danger zone (23..31.75 deg): vivid tactical orange
          TintA := 96;
          OverlayR := 236;
          OverlayG := 132;
          OverlayB := 32;
        end
        else if SlopeVal >= 60 then
        begin
          // Caution slope band (15..22.75 deg): subtle amber wash
          TintA := 46;
          OverlayR := 224;
          OverlayG := 184;
          OverlayB := 56;
        end
        else
          TintA := 0;

        if TintA > 0 then
        begin
          InvA := 256 - TintA;
          CIntR := (CIntR * InvA + OverlayR * TintA) shr 8;
          CIntG := (CIntG * InvA + OverlayG * TintA) shr 8;
          CIntB := (CIntB * InvA + OverlayB * TintA) shr 8;
        end;
      end;

      // 5. Optional topographic contour isolines (minor 2.5m, major 10.0m)
      if ShowContours then
      begin
        MajorC := Floor(ElevC / CONTOUR_MAJOR_M);
        MajorR := Floor(ElevR / CONTOUR_MAJOR_M);
        MajorU := Floor(ElevU / CONTOUR_MAJOR_M);

        if (MajorC <> MajorR) or (MajorC <> MajorU) then
        begin
          CIntR := (CIntR * 155) shr 8;
          CIntG := (CIntG * 155) shr 8;
          CIntB := (CIntB * 165) shr 8;
        end
        else
        begin
          MinorC := Floor(ElevC / CONTOUR_MINOR_M);
          MinorR := Floor(ElevR / CONTOUR_MINOR_M);
          MinorU := Floor(ElevU / CONTOUR_MINOR_M);
          if (MinorC <> MinorR) or (MinorC <> MinorU) then
          begin
            CIntR := (CIntR * 212) shr 8;
            CIntG := (CIntG * 212) shr 8;
            CIntB := (CIntB * 218) shr 8;
          end;
        end;
      end;

      // Clamp to byte channel range and store directly
      if CIntR < 0 then CIntR := 0 else if CIntR > 255 then CIntR := 255;
      if CIntG < 0 then CIntG := 0 else if CIntG > 255 then CIntG := 255;
      if CIntB < 0 then CIntB := 0 else if CIntB > 255 then CIntB := 255;

      DstRow^.red := Byte(CIntR);
      DstRow^.green := Byte(CIntG);
      DstRow^.blue := Byte(CIntB);
      DstRow^.alpha := 255;
      Inc(DstRow);
    end;
  end;

  FBaseMap.InvalidateBitmap;
  FBuiltStaticLayers := ALayers * STATIC_BASE_MASK;
  FBuiltSeed := ATerrain.Seed;
end;

procedure TTerrainCache.BuildForMission(ATerrain: TTerrainMap;
  const AScenario: TScenarioConfig; ALayers: TMapLayerFlags);
begin
  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
    Exit;

  EnsureBuffersAllocated(ATerrain.Width, ATerrain.Height);
  BuildBaseMap(ATerrain, ALayers);
  ClearWheelTracks;

  FHasShadowData := False;
  FLastShadowSunAz := -999.0;
  FLastShadowSunEl := -999.0;
  FillChar(FShadowGrid[0], Length(FShadowGrid), 0);

  UpdateLOSMap(ATerrain, AScenario.OrbiterAzimuthDeg, ORBITER_NOMINAL_ELEV_DEG, True);
  FIsReady := True;
end;

procedure TTerrainCache.SyncStaticLayers(ATerrain: TTerrainMap;
  ALayers: TMapLayerFlags);
var
  DesiredStatic: TMapLayerFlags;
begin
  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
    Exit;

  DesiredStatic := ALayers * STATIC_BASE_MASK;
  if (not FIsReady) or (FBuiltSeed <> ATerrain.Seed) or (DesiredStatic <> FBuiltStaticLayers) then
  begin
    BuildBaseMap(ATerrain, ALayers);
    FIsReady := True;
  end;
end;

function TTerrainCache.UpdateSunShadows(ATerrain: TTerrainMap;
  ASunAzimuthDeg, ASunElevationDeg: Single; AForce: Boolean): Boolean;
var
  ElevPtr: PSingle;
  W, H, MaskN, MX, MY, RowOut, IX, IY: Integer;
  AzRad, DX, DY, TanEl, MaxElev: Single;
  WX, WY, BaseH, Dist, StepM, RayH, SX, SY: Single;
  Occluded: Boolean;
begin
  Result := False;
  if (ATerrain = nil) or (not ATerrain.IsGenerated) or (Length(FShadowGrid) = 0) then
    Exit;

  // Throttle dynamic shadow regeneration to configured angle step (default 1.0 deg)
  if (not AForce) and FHasShadowData then
  begin
    if (Abs(ASunAzimuthDeg - FLastShadowSunAz) < FShadowAngleStepDeg) and
       (Abs(ASunElevationDeg - FLastShadowSunEl) < FShadowAngleStepDeg) then
      Exit;
  end;

  FLastShadowSunAz := ASunAzimuthDeg;
  FLastShadowSunEl := ASunElevationDeg;
  FHasShadowData := True;
  Result := True;

  // Fast-path planetary night: uniform deep ambient shadow without raymarching
  if ASunElevationDeg <= 0.5 then
  begin
    FillChar(FShadowGrid[0], Length(FShadowGrid), SHADOW_NIGHT_ALPHA);
    Exit;
  end;

  // Fast-path near-zenith sun: negligible terrain shadows
  if ASunElevationDeg >= 83.0 then
  begin
    FillChar(FShadowGrid[0], Length(FShadowGrid), 0);
    Exit;
  end;

  W := ATerrain.Width;
  H := ATerrain.Height;
  MaskN := FMaskSize;
  ElevPtr := ATerrain.GetElevPtr;
  MaxElev := ATerrain.MaxElevation;
  if ElevPtr = nil then
    Exit;

  // Hoist ray direction and slope constants once outside the 512x512 grid loop
  AzRad := ASunAzimuthDeg * DEG_TO_RAD;
  DX := Sin(AzRad);
  DY := Cos(AzRad);
  TanEl := Tan(ASunElevationDeg * DEG_TO_RAD);

  for MY := 0 to MaskN - 1 do
  begin
    RowOut := MY * MaskN;
    WY := Single((H - 1) - (MY shl MASK_SHIFT) - 2);
    if WY < 0.0 then
      WY := 0.0;

    for MX := 0 to MaskN - 1 do
    begin
      WX := Single((MX shl MASK_SHIFT) + 2);
      BaseH := ElevPtr[Trunc(WY) * W + Trunc(WX)] + 0.6;

      Occluded := False;
      Dist := 4.0;
      StepM := 4.0;

      while Dist <= 360.0 do
      begin
        SX := WX + DX * Dist;
        SY := WY + DY * Dist;
        IX := Trunc(SX);
        IY := Trunc(SY);

        if (IX < 0) or (IX >= W) or (IY < 0) or (IY >= H) then
          Break;

        RayH := BaseH + Dist * TanEl;
        if RayH > MaxElev then
          Break;

        if ElevPtr[IY * W + IX] > RayH then
        begin
          Occluded := True;
          Break;
        end;

        if Dist > 120.0 then
          StepM := 10.0
        else if Dist > 44.0 then
          StepM := 6.0;

        Dist := Dist + StepM;
      end;

      if Occluded then
        FShadowGrid[RowOut + MX] := SHADOW_DAY_ALPHA
      else
        FShadowGrid[RowOut + MX] := 0;
    end;
  end;
end;

procedure TTerrainCache.UpdateLOSMap(ATerrain: TTerrainMap;
  AOrbiterAzimuthDeg: Single; AOrbiterElevDeg: Single; AForce: Boolean);
var
  ElevPtr: PSingle;
  W, H, MaskN, MX, MY, RowOut, IX, IY: Integer;
  AzRad, DX, DY, TanEl, MaxElev: Single;
  WX, WY, BaseH, Dist, StepM, RayH, SX, SY: Single;
  Blocked: Boolean;
begin
  if (ATerrain = nil) or (not ATerrain.IsGenerated) or (Length(FLosGrid) = 0) then
    Exit;

  if (not AForce) and FHasLosData and (Abs(AOrbiterAzimuthDeg - FLastLosAzimuthDeg) < 0.25) then
    Exit;

  FLastLosAzimuthDeg := AOrbiterAzimuthDeg;
  FHasLosData := True;

  W := ATerrain.Width;
  H := ATerrain.Height;
  MaskN := FMaskSize;
  ElevPtr := ATerrain.GetElevPtr;
  MaxElev := ATerrain.MaxElevation;
  if ElevPtr = nil then
    Exit;

  AzRad := AOrbiterAzimuthDeg * DEG_TO_RAD;
  DX := Sin(AzRad);
  DY := Cos(AzRad);
  TanEl := Tan(EnsureRange(AOrbiterElevDeg, 5.0, 85.0) * DEG_TO_RAD);

  for MY := 0 to MaskN - 1 do
  begin
    RowOut := MY * MaskN;
    WY := Single((H - 1) - (MY shl MASK_SHIFT) - 2);
    if WY < 0.0 then
      WY := 0.0;

    for MX := 0 to MaskN - 1 do
    begin
      WX := Single((MX shl MASK_SHIFT) + 2);
      BaseH := ElevPtr[Trunc(WY) * W + Trunc(WX)] + 0.8;

      Blocked := False;
      Dist := 4.0;
      StepM := 4.0;

      while Dist <= 520.0 do
      begin
        SX := WX + DX * Dist;
        SY := WY + DY * Dist;
        IX := Trunc(SX);
        IY := Trunc(SY);

        if (IX < 0) or (IX >= W) or (IY < 0) or (IY >= H) then
          Break;

        RayH := BaseH + Dist * TanEl;
        if RayH > MaxElev then
          Break;

        if ElevPtr[IY * W + IX] > RayH then
        begin
          Blocked := True;
          Break;
        end;

        if Dist > 140.0 then
          StepM := 10.0
        else if Dist > 48.0 then
          StepM := 6.0;

        Dist := Dist + StepM;
      end;

      if Blocked then
        FLosGrid[RowOut + MX] := 255
      else
        FLosGrid[RowOut + MX] := 0;
    end;
  end;
end;

procedure TTerrainCache.ClearWheelTracks;
begin
  if FTrackMap <> nil then
  begin
    FTrackMap.Fill(BGRAPixelTransparent);
    FTrackMap.InvalidateBitmap;
  end;
end;

procedure TTerrainCache.BlendTrackPixel(AX, AY: Integer;
  AR, AG, AB, AAlpha: Byte); inline;
var
  Px: PBGRAPixel;
begin
  if (AX < 0) or (AX >= FWidth) or (AY < 0) or (AY >= FHeight) then
    Exit;

  Px := FTrackMap.ScanLine[AY] + AX;
  // Use max-alpha retention so consecutive track stamps remain smooth without dark dots
  if AAlpha > Px^.alpha then
  begin
    Px^.red := AR;
    Px^.green := AG;
    Px^.blue := AB;
    Px^.alpha := AAlpha;
  end;
end;

procedure TTerrainCache.StampTrackSegment(AX0, AY0, AX1, AY1: Integer;
  AR, AG, AB, AAlpha: Byte; AWide: Boolean);
var
  DX, DY, SX, SY, Err, E2: Integer;
begin
  DX := Abs(AX1 - AX0);
  DY := -Abs(AY1 - AY0);
  if AX0 < AX1 then SX := 1 else SX := -1;
  if AY0 < AY1 then SY := 1 else SY := -1;
  Err := DX + DY;

  while True do
  begin
    BlendTrackPixel(AX0, AY0, AR, AG, AB, AAlpha);
    if AWide then
    begin
      BlendTrackPixel(AX0 + 1, AY0, AR, AG, AB, Byte((AAlpha * 3) shr 2));
      BlendTrackPixel(AX0, AY0 + 1, AR, AG, AB, Byte((AAlpha * 3) shr 2));
    end;

    if (AX0 = AX1) and (AY0 = AY1) then
      Break;

    E2 := Err shl 1;
    if E2 >= DY then
    begin
      Err := Err + DY;
      AX0 := AX0 + SX;
    end;
    if E2 <= DX then
    begin
      Err := Err + DX;
      AY0 := AY0 + SY;
    end;
  end;
end;

procedure TTerrainCache.StampWheelTrack(const AStamp: TWheelTrackStamp);
var
  Rad, RightX, RightY, HalfTrack: Single;
  LX0, LY0, LX1, LY1, RX0, RY0, RX1, RY1: Integer;
  R, G, B, Alpha: Byte;
  WideTrack: Boolean;
begin
  if (FTrackMap = nil) or (FWidth <= 0) then
    Exit;

  Rad := AStamp.HeadingDeg * DEG_TO_RAD;
  RightX := Cos(Rad);
  RightY := -Sin(Rad);
  HalfTrack := ROVER_WHEELBASE_M * 0.72;

  case AStamp.Surface of
    tsBedrock:
      begin
        R := 54; G := 48; B := 44;
        Alpha := Byte(EnsureRange(Round(52 + AStamp.SlipPct * 0.45), 40, 110));
      end;
    tsLooseSand:
      begin
        R := 82; G := 56; B := 36;
        Alpha := Byte(EnsureRange(Round(135 + AStamp.SlipPct * 0.85), 125, 220));
      end;
  else
    begin
      R := 68; G := 48; B := 36;
      Alpha := Byte(EnsureRange(Round(96 + AStamp.SlipPct * 0.65), 85, 175));
    end;
  end;

  WideTrack := (AStamp.Surface = tsLooseSand) or (AStamp.SlipPct >= SLIP_WEAR_START_PCT);

  LX0 := Round(AStamp.PrevPos.X - RightX * HalfTrack);
  LY0 := (FHeight - 1) - Round(AStamp.PrevPos.Y - RightY * HalfTrack);
  LX1 := Round(AStamp.Pos.X - RightX * HalfTrack);
  LY1 := (FHeight - 1) - Round(AStamp.Pos.Y - RightY * HalfTrack);

  RX0 := Round(AStamp.PrevPos.X + RightX * HalfTrack);
  RY0 := (FHeight - 1) - Round(AStamp.PrevPos.Y + RightY * HalfTrack);
  RX1 := Round(AStamp.Pos.X + RightX * HalfTrack);
  RY1 := (FHeight - 1) - Round(AStamp.Pos.Y + RightY * HalfTrack);

  StampTrackSegment(LX0, LY0, LX1, LY1, R, G, B, Alpha, WideTrack);
  StampTrackSegment(RX0, RY0, RX1, RY1, R, G, B, Alpha, WideTrack);
end;

procedure TTerrainCache.StampWheelTracks(const AStamps: array of TWheelTrackStamp;
  ACount: Integer);
var
  I, Limit: Integer;
begin
  if (FTrackMap = nil) or (ACount <= 0) then
    Exit;

  Limit := ACount;
  if Limit > Length(AStamps) then
    Limit := Length(AStamps);

  for I := 0 to Limit - 1 do
    StampWheelTrack(AStamps[I]);

  FTrackMap.InvalidateBitmap;
end;

procedure TTerrainCache.CompositeToViewport(ADest: TBGRABitmap;
  ACamera: TViewportCamera; ALayers: TMapLayerFlags);
var
  DstW, DstH, DstL, DstT, DstR, DstB, DX, DY: Integer;
  HalfW, HalfH, InvZoom, CenterX, CenterY: Single;
  StepFP, StartMapXFP, MapXFP, MapYFP: LongInt;
  MapX, MapY, MaxMapX, MaxMapY, MaskN, MaskMax: Integer;
  BaseRow, TrackRow, DstRow: PBGRAPixel;
  BgPx, Px, TrkPx: TBGRAPixel;
  ShowTracks, ShowShadows, ShowLOS: Boolean;
  MX, MY, MX1, MY1, FX, FY, MaskRow0, MaskRow1: Integer;
  S00, S10, S01, S11, TopS, BotS, ShadeAlpha, LitScale: Integer;
  OutR, OutG, OutB, TrkA, InvTrkA: Integer;
  ShadowPtr, LosPtr: PByte;
begin
  if (ADest = nil) or (ACamera = nil) then
    Exit;

  DstW := ADest.Width;
  DstH := ADest.Height;
  if (DstW <= 0) or (DstH <= 0) then
    Exit;

  // Deep tactical slate background matching CLR_BG_MAIN ($00221A14 -> R=20, G=26, B=34)
  BgPx := BGRA(20, 26, 34, 255);

  if (not FIsReady) or (FBaseMap = nil) then
  begin
    ADest.Fill(BgPx);
    Exit;
  end;

  HalfW := DstW * 0.5;
  HalfH := DstH * 0.5;
  InvZoom := ACamera.InvZoom;
  CenterX := ACamera.Center.X;
  CenterY := ACamera.Center.Y;
  MaxMapX := FWidth - 1;
  MaxMapY := FHeight - 1;

  // Compute exact screen bounds overlapping planetary map [0..W-1, 0..H-1]
  DstL := Max(0, Ceil(HalfW - CenterX * ACamera.Zoom));
  DstR := Min(DstW, Floor(HalfW + (Single(FWidth) - CenterX) * ACamera.Zoom));
  DstT := Max(0, Ceil(HalfH - (Single(FHeight) - CenterY) * ACamera.Zoom));
  DstB := Min(DstH, Floor(HalfH + CenterY * ACamera.Zoom));

  // Fill margins only when viewport extends outside planetary map limits
  if (DstL > 0) or (DstR < DstW) or (DstT > 0) or (DstB < DstH) then
    ADest.Fill(BgPx);

  if (DstL >= DstR) or (DstT >= DstB) then
    Exit;

  ShowTracks := (mlWheelTracks in ALayers) and (FTrackMap <> nil);
  ShowShadows := (mlSunShadows in ALayers) and FHasShadowData and (Length(FShadowGrid) > 0);
  ShowLOS := (mlLOSBlock in ALayers) and FHasLosData and (Length(FLosGrid) > 0);

  MaskN := FMaskSize;
  MaskMax := MaskN - 1;
  if ShowShadows then ShadowPtr := @FShadowGrid[0] else ShadowPtr := nil;
  if ShowLOS then LosPtr := @FLosGrid[0] else LosPtr := nil;

  // Fixed-point 16.16 stepping guarantees zero jitter and exact alignment with WorldToScreen
  StepFP := Round(InvZoom * 65536.0);
  StartMapXFP := Round((CenterX + (Single(DstL) - HalfW) * InvZoom + 0.5) * 65536.0);
  MapYFP := Round((Single(MaxMapY) - (CenterY - (Single(DstT) - HalfH) * InvZoom) + 0.5) * 65536.0);

  for DY := DstT to DstB - 1 do
  begin
    MapY := MapYFP shr 16;
    Inc(MapYFP, StepFP);

    if MapY < 0 then
      MapY := 0
    else if MapY > MaxMapY then
      MapY := MaxMapY;

    BaseRow := FBaseMap.ScanLine[MapY];
    if ShowTracks then
      TrackRow := FTrackMap.ScanLine[MapY]
    else
      TrackRow := nil;

    DstRow := ADest.ScanLine[DY] + DstL;
    MapXFP := StartMapXFP;

    // Precompute vertical mask row indices once per scanline
    MY := MapY shr MASK_SHIFT;
    if MY > MaskMax then MY := MaskMax;
    MY1 := MY + 1;
    if MY1 > MaskMax then MY1 := MaskMax;
    FY := MapY and MASK_SUB_MASK;
    MaskRow0 := MY * MaskN;
    MaskRow1 := MY1 * MaskN;

    for DX := DstL to DstR - 1 do
    begin
      MapX := MapXFP shr 16;
      Inc(MapXFP, StepFP);

      if MapX < 0 then
        MapX := 0
      else if MapX > MaxMapX then
        MapX := MaxMapX;

      Px := BaseRow[MapX];
      OutR := Px.red;
      OutG := Px.green;
      OutB := Px.blue;

      // Layer 2: Persistent rover wheel tracks
      if ShowTracks then
      begin
        TrkPx := TrackRow[MapX];
        TrkA := TrkPx.alpha;
        if TrkA > 0 then
        begin
          InvTrkA := 256 - TrkA;
          OutR := (OutR * InvTrkA + TrkPx.red * TrkA) shr 8;
          OutG := (OutG * InvTrkA + TrkPx.green * TrkA) shr 8;
          OutB := (OutB * InvTrkA + TrkPx.blue * TrkA) shr 8;
        end;
      end;

      // Dynamic sun shadow overlay (4-tap integer bilinear filter for soft shadow penumbra)
      if ShowShadows then
      begin
        MX := MapX shr MASK_SHIFT;
        if MX > MaskMax then MX := MaskMax;
        MX1 := MX + 1;
        if MX1 > MaskMax then MX1 := MaskMax;
        FX := MapX and MASK_SUB_MASK;

        S00 := ShadowPtr[MaskRow0 + MX];
        S10 := ShadowPtr[MaskRow0 + MX1];
        S01 := ShadowPtr[MaskRow1 + MX];
        S11 := ShadowPtr[MaskRow1 + MX1];

        TopS := S00 * (MASK_STEP - FX) + S10 * FX;
        BotS := S01 * (MASK_STEP - FX) + S11 * FX;
        ShadeAlpha := (TopS * (MASK_STEP - FY) + BotS * FY) shr 4;

        if ShadeAlpha > 0 then
        begin
          LitScale := 256 - ShadeAlpha;
          OutR := (OutR * LitScale) shr 8;
          OutG := (OutG * (LitScale + (ShadeAlpha shr 4))) shr 8;
          OutB := (OutB * (LitScale + (ShadeAlpha shr 3))) shr 8;
          if OutB > 255 then
            OutB := 255;
        end;
      end;

      // Orbiter LOS comm-block overlay with subtle diagonal tactical hatching
      if ShowLOS then
      begin
        MX := MapX shr MASK_SHIFT;
        if MX > MaskMax then MX := MaskMax;
        if LosPtr[MaskRow0 + MX] <> 0 then
        begin
          if ((DX + DY) and 7) < 2 then
          begin
            // Brighter diagonal hatch line
            OutR := (OutR * 150 + 235 * 106) shr 8;
            OutG := (OutG * 150 + 52 * 106) shr 8;
            OutB := (OutB * 150 + 62 * 106) shr 8;
          end
          else
          begin
            // Soft red occlusion wash
            OutR := (OutR * 204 + 210 * 52) shr 8;
            OutG := (OutG * 204 + 40 * 52) shr 8;
            OutB := (OutB * 204 + 48 * 52) shr 8;
          end;
        end;
      end;

      DstRow^.red := Byte(OutR);
      DstRow^.green := Byte(OutG);
      DstRow^.blue := Byte(OutB);
      DstRow^.alpha := 255;
      Inc(DstRow);
    end;
  end;

  ADest.InvalidateBitmap;
end;

end.
