unit uTerrainMap;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes;

type
  { Deterministic 2D planetary heightfield, slope, and surface classifier.
    Memory layout uses contiguous 1D arrays (24 MB total for 2048x2048 on Win32):
      - FElev            : 16 MB (Single, meters above planetary datum)
      - FSurface         :  4 MB (Byte -> TTerrainSurface)
      - FSlopeQuarterDeg :  4 MB (Byte, slope angle in 0.25 deg increments)
    Generated once per mission load, then strictly read-only for lock-free
    concurrent access by both the Simulation Worker Thread and Render Thread. }
  TTerrainMap = class
  private
    FWidth: Integer;
    FHeight: Integer;
    FSeed: Cardinal;
    FRngState: Cardinal;
    FIsGenerated: Boolean;

    FBaseElevation: Single;
    FMinElevation: Single;
    FMaxElevation: Single;

    FElev: array of Single;
    FSurface: array of Byte;
    FSlopeQuarterDeg: array of Byte;
    FPerm: array[0..511] of Byte;

    // Fast deterministic Xorshift32 PRNG (independent of global System.RandSeed)
    function NextRand: Cardinal; inline;
    function RandFloat: Single; inline;
    function RandRange(AMin, AMax: Single): Single; inline;

    procedure BuildPermTable(ASeed: Cardinal);
    function Smoothstep(T: Single): Single; inline;
    function ValueNoise2D(AX, AY: Single): Single;
    function FbmNoise2D(AX, AY: Single; AOctaves: Integer): Single;

    procedure GenerateBaseRelief(ARoughness: Single);
    procedure StampCrater(ACenterX, ACenterY, ARadius, ADepth, ARimHeight: Single);
    procedure FlattenSiteArea(ACenterX, ACenterY, AInnerRadius, AOuterRadius: Single);
    procedure ComputeSlopesAndBounds;
    procedure ClassifySurfaces(ALooseSandCoverage: Single);

    function RaymarchOccluded(AX, AY, AAzimuthDeg, AElevationDeg, AMaxDistM: Single): Boolean;
  public
    constructor Create;
    destructor Destroy; override;

    { Procedurally builds terrain heightfield, impact craters, slopes, and soil zones
      deterministically from AScenario.TerrainSeed and environment multipliers. }
    procedure Generate(const AScenario: TScenarioConfig);

    { Returns True if world coordinates (meters) lie inside valid map bounds. }
    function IsValidCoord(AX, AY: Single): Boolean; inline;

    { Fast integer grid lookup without interpolation (for renderers and raymarching). }
    function GetElevationFast(AX, AY: Integer): Single; inline;
    { Smooth bilinearly interpolated elevation in meters for continuous rover motion. }
    function GetElevation(AX, AY: Single): Single;

    { Fast integer grid surface lookup. }
    function GetSurfaceFast(AX, AY: Integer): TTerrainSurface; inline;
    { Surface type at continuous world coordinates (nearest meter cell). }
    function GetSurface(AX, AY: Single): TTerrainSurface; inline;

    { Fast precomputed slope lookup in degrees (0.25 deg precision). }
    function GetSlopeDegFast(AX, AY: Integer): Single; inline;
    { Bilinearly smoothed slope magnitude in degrees at continuous world coordinates. }
    function GetSlopeDeg(AX, AY: Single): Single;

    { Computes exact local slope (degrees) and surface gradient vector (dH/dX, dH/dY).
      World coordinate frame: +X = East, +Y = North. }
    procedure GetSlopeAndGradient(AX, AY: Single; out ASlopeDeg, AGradX, AGradY: Single);

    { 4-corner chassis footprint probe for 2D rover kinematics:
      evaluates center elevation, max effective slope, longitudinal pitch (+ = uphill),
      and lateral roll (+ = tilted right) along AHeadingDeg (0=North, 90=East). }
    procedure SampleChassisFootprint(const APos: TVec2f; AHeadingDeg: Single;
      out AElev, ASlopeDeg, APitchDeg, ARollDeg: Single);

    { Casts a 2D heightfield shadow ray toward the Sun (0 deg = North/+Y, 90 deg = East/+X).
      Returns True if terrain blocks sunlight or the Sun is below the horizon. }
    function IsPointInShadow(AX, AY, ASunAzimuthDeg, ASunElevationDeg: Single): Boolean;

    { Casts a 2D heightfield line-of-sight ray toward the active orbiter azimuth.
      Returns True if communication path is unobstructed by crater walls or ridges. }
    function HasLineOfSight(AX, AY, AOrbiterAzimuthDeg: Single;
      AOrbiterElevationDeg: Single = 24.0): Boolean;

    { Maps surface classification to rover rolling resistance coefficient. }
    function GetRollingResistance(ASurface: TTerrainSurface;
      const ASpecs: TRoverSpecs): Single; inline;

    // Direct read-only raw buffer pointers for zero-overhead BGRABitmap caching
    function GetElevPtr: PSingle; inline;
    function GetSurfacePtr: PByte; inline;
    function GetSlopePtr: PByte; inline;

    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Seed: Cardinal read FSeed;
    property BaseElevation: Single read FBaseElevation;
    property MinElevation: Single read FMinElevation;
    property MaxElevation: Single read FMaxElevation;
    property IsGenerated: Boolean read FIsGenerated;
  end;

implementation

const
  COARSE_SHIFT      = 2;                  // 2048 -> 512 coarse grid (4m spacing)
  COARSE_STEP       = 1 shl COARSE_SHIFT; // 4 pixels per coarse cell
  BASE_DATUM_M      = 1420.0;             // Matches tactical contour range (~1400..1455m)
  DEG_TO_RAD        = Pi / 180.0;
  RAD_TO_DEG        = 180.0 / Pi;
  INV_QUARTER_DEG   = 0.25;

{ TTerrainMap }

constructor TTerrainMap.Create;
begin
  inherited Create;
  FWidth := MAP_SIZE_PX;
  FHeight := MAP_SIZE_PX;
  FSeed := 0;
  FRngState := 1;
  FIsGenerated := False;
  FBaseElevation := BASE_DATUM_M;
  FMinElevation := BASE_DATUM_M;
  FMaxElevation := BASE_DATUM_M;

  // Allocate flat contiguous buffers once to prevent Win32 heap fragmentation
  SetLength(FElev, FWidth * FHeight);
  SetLength(FSurface, FWidth * FHeight);
  SetLength(FSlopeQuarterDeg, FWidth * FHeight);
end;

destructor TTerrainMap.Destroy;
begin
  SetLength(FElev, 0);
  SetLength(FSurface, 0);
  SetLength(FSlopeQuarterDeg, 0);
  inherited Destroy;
end;

function TTerrainMap.NextRand: Cardinal; inline;
var
  X: Cardinal;
begin
  X := FRngState;
  X := X xor (X shl 13);
  X := X xor (X shr 17);
  X := X xor (X shl 5);
  FRngState := X;
  Result := X;
end;

function TTerrainMap.RandFloat: Single; inline;
begin
  Result := Single(NextRand and $00FFFFFF) * (1.0 / 16777216.0);
end;

function TTerrainMap.RandRange(AMin, AMax: Single): Single; inline;
begin
  Result := AMin + (AMax - AMin) * RandFloat;
end;

procedure TTerrainMap.BuildPermTable(ASeed: Cardinal);
var
  I, J: Integer;
  Tmp: Byte;
begin
  if ASeed = 0 then
    FRngState := $9E3779B9
  else
    FRngState := ASeed;

  for I := 0 to 255 do
    FPerm[I] := Byte(I);

  // Fisher-Yates shuffle for deterministic value-noise hashing
  for I := 255 downto 1 do
  begin
    J := Integer(NextRand mod Cardinal(I + 1));
    Tmp := FPerm[I];
    FPerm[I] := FPerm[J];
    FPerm[J] := Tmp;
  end;

  // Duplicate table to eliminate bitwise wrapping inside hot loops
  Move(FPerm[0], FPerm[256], 256);
end;

function TTerrainMap.Smoothstep(T: Single): Single; inline;
begin
  Result := T * T * (3.0 - 2.0 * T);
end;

function TTerrainMap.ValueNoise2D(AX, AY: Single): Single;
var
  Xi, Yi, X0, Y0: Integer;
  Fx, Fy, U, V: Single;
  V00, V10, V01, V11: Single;
  NX0, NX1: Single;
begin
  Xi := Floor(AX);
  Yi := Floor(AY);
  Fx := AX - Xi;
  Fy := AY - Yi;

  U := Smoothstep(Fx);
  V := Smoothstep(Fy);

  X0 := Xi and 255;
  Y0 := Yi and 255;

  V00 := FPerm[FPerm[X0] + Y0] * (1.0 / 255.0);
  V10 := FPerm[FPerm[X0 + 1] + Y0] * (1.0 / 255.0);
  V01 := FPerm[FPerm[X0] + Y0 + 1] * (1.0 / 255.0);
  V11 := FPerm[FPerm[X0 + 1] + Y0 + 1] * (1.0 / 255.0);

  NX0 := V00 + (V10 - V00) * U;
  NX1 := V01 + (V11 - V01) * U;
  Result := NX0 + (NX1 - NX0) * V;
end;

function TTerrainMap.FbmNoise2D(AX, AY: Single; AOctaves: Integer): Single;
var
  I: Integer;
  Amp, Freq, Sum, Norm: Single;
begin
  Amp := 1.0;
  Freq := 1.0;
  Sum := 0.0;
  Norm := 0.0;

  for I := 1 to AOctaves do
  begin
    Sum := Sum + ValueNoise2D(AX * Freq, AY * Freq) * Amp;
    Norm := Norm + Amp;
    Amp := Amp * 0.5;
    Freq := Freq * 2.03;
  end;

  if Norm > 0.0 then
    Result := Sum / Norm
  else
    Result := 0.5;
end;

procedure TTerrainMap.GenerateBaseRelief(ARoughness: Single);
var
  CoarseW, CoarseH, CX, CY, X, Y: Integer;
  CoarseGrid: array of Single;
  NMacro, NRidge, Val: Single;
  X0, Y0, X1, Y1, Row0, Row1, OutRow: Integer;
  Fx, Fy, TopVal, BotVal, Detail: Single;
  InvStep: Single;
begin
  CoarseW := (FWidth shr COARSE_SHIFT) + 1;
  CoarseH := (FHeight shr COARSE_SHIFT) + 1;
  SetLength(CoarseGrid, CoarseW * CoarseH);

  // Evaluate multi-octave fBM & ridged canyons on 513x513 grid for rapid Win32 generation
  for CY := 0 to CoarseH - 1 do
  begin
    Row0 := CY * CoarseW;
    for CX := 0 to CoarseW - 1 do
    begin
      NMacro := FbmNoise2D(CX * 0.014, CY * 0.014, 4);
      NRidge := 1.0 - Abs(FbmNoise2D(CX * 0.028 + 37.2, CY * 0.028 + 19.4, 3) * 2.0 - 1.0);
      NRidge := NRidge * NRidge;

      // Combine gentle basin undulations with sharper ridge escarpments
      Val := BASE_DATUM_M
           + ((NMacro - 0.5) * 46.0 * ARoughness)
           + ((NRidge - 0.35) * 24.0 * ARoughness);
      CoarseGrid[Row0 + CX] := Val;
    end;
  end;

  // Bilinearly upsample to full 2048x2048 resolution and inject subtle micro-grain
  InvStep := 1.0 / COARSE_STEP;
  for Y := 0 to FHeight - 1 do
  begin
    Y0 := Y shr COARSE_SHIFT;
    Y1 := Y0 + 1;
    Fy := (Y and (COARSE_STEP - 1)) * InvStep;
    Row0 := Y0 * CoarseW;
    Row1 := Y1 * CoarseW;
    OutRow := Y * FWidth;

    for X := 0 to FWidth - 1 do
    begin
      X0 := X shr COARSE_SHIFT;
      X1 := X0 + 1;
      Fx := (X and (COARSE_STEP - 1)) * InvStep;

      TopVal := CoarseGrid[Row0 + X0] + (CoarseGrid[Row0 + X1] - CoarseGrid[Row0 + X0]) * Fx;
      BotVal := CoarseGrid[Row1 + X0] + (CoarseGrid[Row1 + X1] - CoarseGrid[Row1 + X0]) * Fx;

      // Cheap deterministic high-frequency regolith micro-relief (+/- 0.25m)
      Detail := (FPerm[(FPerm[X and 255] + (Y and 255)) and 255] * (1.0 / 255.0) - 0.5) * 0.5;
      FElev[OutRow + X] := TopVal + (BotVal - TopVal) * Fy + Detail;
    end;
  end;

  SetLength(CoarseGrid, 0);
end;

procedure TTerrainMap.StampCrater(ACenterX, ACenterY, ARadius, ADepth, ARimHeight: Single);
var
  OuterR, OuterR2, R, NormR, DeltaH, T: Single;
  MinX, MaxX, MinY, MaxY, X, Y, RowOffset: Integer;
  DX, DY, Dist2: Single;
begin
  if ARadius < 4.0 then
    Exit;

  OuterR := ARadius * 1.65;
  OuterR2 := OuterR * OuterR;

  MinX := Max(0, Floor(ACenterX - OuterR));
  MaxX := Min(FWidth - 1, Ceil(ACenterX + OuterR));
  MinY := Max(0, Floor(ACenterY - OuterR));
  MaxY := Min(FHeight - 1, Ceil(ACenterY + OuterR));

  // Bounding-box clipped crater stamping keeps total generation fast
  for Y := MinY to MaxY do
  begin
    DY := Y - ACenterY;
    RowOffset := Y * FWidth;
    for X := MinX to MaxX do
    begin
      DX := X - ACenterX;
      Dist2 := DX * DX + DY * DY;
      if Dist2 >= OuterR2 then
        Continue;

      R := Sqrt(Dist2);
      NormR := R / ARadius;

      if NormR < 0.85 then
      begin
        // Smooth parabolic crater bowl meeting inner wall continuously at 0.35 * ARimHeight
        T := NormR / 0.85;
        DeltaH := -ADepth * (1.0 - T * T) + (ARimHeight * 0.35) * (T * T * T);
      end
      else if NormR < 1.0 then
      begin
        // Steep inner wall climbing smoothly to crater rim peak (1.0 * ARimHeight)
        T := (NormR - 0.85) / 0.15;
        DeltaH := ARimHeight * (0.35 + 0.65 * Smoothstep(T));
      end
      else
      begin
        // Outer ejecta apron decaying smoothly back to ambient terrain
        T := (NormR - 1.0) / 0.65;
        DeltaH := ARimHeight * (1.0 - Smoothstep(T));
      end;

      FElev[RowOffset + X] := FElev[RowOffset + X] + DeltaH;
    end;
  end;
end;

procedure TTerrainMap.FlattenSiteArea(ACenterX, ACenterY, AInnerRadius, AOuterRadius: Single);
var
  TargetElev, OuterR2, Dist2, R, Blend, T: Single;
  MinX, MaxX, MinY, MaxY, X, Y, RowOffset: Integer;
  DX, DY: Single;
begin
  if AOuterRadius <= AInnerRadius then
    Exit;

  TargetElev := GetElevation(ACenterX, ACenterY);
  OuterR2 := AOuterRadius * AOuterRadius;

  MinX := Max(0, Floor(ACenterX - AOuterRadius));
  MaxX := Min(FWidth - 1, Ceil(ACenterX + AOuterRadius));
  MinY := Max(0, Floor(ACenterY - AOuterRadius));
  MaxY := Min(FHeight - 1, Ceil(ACenterY + AOuterRadius));

  for Y := MinY to MaxY do
  begin
    DY := Y - ACenterY;
    RowOffset := Y * FWidth;
    for X := MinX to MaxX do
    begin
      DX := X - ACenterX;
      Dist2 := DX * DX + DY * DY;
      if Dist2 >= OuterR2 then
        Continue;

      R := Sqrt(Dist2);
      if R <= AInnerRadius then
        Blend := 0.96
      else
      begin
        T := (R - AInnerRadius) / (AOuterRadius - AInnerRadius);
        Blend := 0.96 * (1.0 - Smoothstep(T));
      end;

      FElev[RowOffset + X] := FElev[RowOffset + X] + (TargetElev - FElev[RowOffset + X]) * Blend;
    end;
  end;
end;

procedure TTerrainMap.ComputeSlopesAndBounds;
var
  X, Y, RowOffset, PrevRow, NextRow, XPrev, XNext, Idx: Integer;
  H, Gx, Gy, GradMag, SlopeDeg: Single;
  SlopeEncoded: Integer;
begin
  FMinElevation := 1E9;
  FMaxElevation := -1E9;

  for Y := 0 to FHeight - 1 do
  begin
    RowOffset := Y * FWidth;
    if Y > 0 then
      PrevRow := (Y - 1) * FWidth
    else
      PrevRow := RowOffset;
    if Y < FHeight - 1 then
      NextRow := (Y + 1) * FWidth
    else
      NextRow := RowOffset;

    for X := 0 to FWidth - 1 do
    begin
      Idx := RowOffset + X;
      H := FElev[Idx];
      if H < FMinElevation then
        FMinElevation := H;
      if H > FMaxElevation then
        FMaxElevation := H;

      if X > 0 then
        XPrev := X - 1
      else
        XPrev := X;
      if X < FWidth - 1 then
        XNext := X + 1
      else
        XNext := X;

      // Central difference gradient (1 px = 1 m -> gradient is directly tan(slope))
      Gx := (FElev[RowOffset + XNext] - FElev[RowOffset + XPrev]) * 0.5;
      Gy := (FElev[NextRow + X] - FElev[PrevRow + X]) * 0.5;
      GradMag := Sqrt(Gx * Gx + Gy * Gy);

      SlopeDeg := ArcTan(GradMag) * RAD_TO_DEG;
      SlopeEncoded := Round(SlopeDeg * 4.0);
      if SlopeEncoded > 255 then
        SlopeEncoded := 255
      else if SlopeEncoded < 0 then
        SlopeEncoded := 0;

      FSlopeQuarterDeg[Idx] := Byte(SlopeEncoded);
    end;
  end;

  FBaseElevation := (FMinElevation + FMaxElevation) * 0.5;
end;

procedure TTerrainMap.ClassifySurfaces(ALooseSandCoverage: Single);
var
  CoarseW, CoarseH, CX, CY, X, Y, Idx, RowOffset: Integer;
  SandNoise: array of Single;
  SandThresh, ElevNorm, ElevRange, SlopeDeg, NSand: Single;
begin
  ElevRange := FMaxElevation - FMinElevation;
  if ElevRange < 0.01 then
    ElevRange := 1.0;

  // Threshold tuned so higher LooseSandCoverage expands basin dune fields
  SandThresh := 1.0 - EnsureRange(ALooseSandCoverage, 0.05, 0.85);

  CoarseW := (FWidth shr COARSE_SHIFT) + 1;
  CoarseH := (FHeight shr COARSE_SHIFT) + 1;
  SetLength(SandNoise, CoarseW * CoarseH);

  for CY := 0 to CoarseH - 1 do
  begin
    RowOffset := CY * CoarseW;
    for CX := 0 to CoarseW - 1 do
      SandNoise[RowOffset + CX] := FbmNoise2D(CX * 0.022 + 91.5, CY * 0.022 + 43.1, 3);
  end;

  for Y := 0 to FHeight - 1 do
  begin
    RowOffset := Y * FWidth;
    CY := Y shr COARSE_SHIFT;
    for X := 0 to FWidth - 1 do
    begin
      Idx := RowOffset + X;
      SlopeDeg := FSlopeQuarterDeg[Idx] * INV_QUARTER_DEG;
      ElevNorm := (FElev[Idx] - FMinElevation) / ElevRange;
      NSand := SandNoise[CY * CoarseW + (X shr COARSE_SHIFT)];

      // Steep crater walls and elevated ridges expose hard bedrock
      if (SlopeDeg >= 19.0) or ((ElevNorm > 0.72) and (NSand < 0.55)) then
        FSurface[Idx] := Byte(tsBedrock)
      // Loose aeolian sand accumulates in basins and sheltered flats
      else if (NSand + (1.0 - ElevNorm) * 0.18 > SandThresh) then
        FSurface[Idx] := Byte(tsLooseSand)
      else
        FSurface[Idx] := Byte(tsCompactRegolith);
    end;
  end;

  SetLength(SandNoise, 0);
end;

procedure TTerrainMap.Generate(const AScenario: TScenarioConfig);
var
  I, MajorCount, MinorCount: Integer;
  Rough, CX, CY, R, Depth, Rim: Single;
begin
  FSeed := AScenario.TerrainSeed;
  Rough := EnsureRange(AScenario.SlopeRoughnessMult, 0.4, 2.0);
  BuildPermTable(FSeed);

  // 1. Continuous macro elevation relief & canyons
  GenerateBaseRelief(Rough);

  // 2. Major impact craters (create strategic high-slope rims, shadows & LOS barriers)
  MajorCount := 14 + Integer(NextRand mod 8);
  for I := 1 to MajorCount do
  begin
    CX := RandRange(140.0, FWidth - 140.0);
    CY := RandRange(140.0, FHeight - 140.0);
    R := RandRange(55.0, 145.0);
    Depth := R * RandRange(0.16, 0.24) * Rough;
    Rim := Depth * RandRange(0.32, 0.48);
    StampCrater(CX, CY, R, Depth, Rim);
  end;

  // 3. Secondary medium & small craters for local tactical routing choices
  MinorCount := 36 + Integer(NextRand mod 18);
  for I := 1 to MinorCount do
  begin
    CX := RandRange(48.0, FWidth - 48.0);
    CY := RandRange(48.0, FHeight - 48.0);
    R := RandRange(16.0, 46.0);
    Depth := R * RandRange(0.14, 0.22) * Rough;
    Rim := Depth * RandRange(0.25, 0.40);
    StampCrater(CX, CY, R, Depth, Rim);
  end;

  // 4. Guarantee safe landing zone and drillable approach pad at all science targets
  FlattenSiteArea(AScenario.InitPos.X, AScenario.InitPos.Y, 16.0, 42.0);
  for I := 0 to AScenario.SiteCount - 1 do
    FlattenSiteArea(AScenario.Sites[I].Pos.X, AScenario.Sites[I].Pos.Y, 12.0, 32.0);

  // 5. Bake slope angles, elevation bounds, and soil surface classifications
  ComputeSlopesAndBounds;
  ClassifySurfaces(AScenario.LooseSandCoverage);

  FIsGenerated := True;
end;

function TTerrainMap.IsValidCoord(AX, AY: Single): Boolean; inline;
begin
  Result := (AX >= 0.0) and (AX <= MAP_MAX_COORD) and
            (AY >= 0.0) and (AY <= MAP_MAX_COORD);
end;

function TTerrainMap.GetElevationFast(AX, AY: Integer): Single; inline;
begin
  if AX < 0 then
    AX := 0
  else if AX >= FWidth then
    AX := FWidth - 1;

  if AY < 0 then
    AY := 0
  else if AY >= FHeight then
    AY := FHeight - 1;

  Result := FElev[AY * FWidth + AX];
end;

function TTerrainMap.GetElevation(AX, AY: Single): Single;
var
  X0, Y0, X1, Y1, Row0, Row1: Integer;
  Fx, Fy, H00, H10, H01, H11, TopH, BotH: Single;
begin
  if AX < 0.0 then
    AX := 0.0
  else if AX > MAP_MAX_COORD then
    AX := MAP_MAX_COORD;

  if AY < 0.0 then
    AY := 0.0
  else if AY > MAP_MAX_COORD then
    AY := MAP_MAX_COORD;

  X0 := Trunc(AX);
  Y0 := Trunc(AY);
  X1 := X0 + 1;
  Y1 := Y0 + 1;
  if X1 >= FWidth then
    X1 := FWidth - 1;
  if Y1 >= FHeight then
    Y1 := FHeight - 1;

  Fx := AX - X0;
  Fy := AY - Y0;

  Row0 := Y0 * FWidth;
  Row1 := Y1 * FWidth;

  H00 := FElev[Row0 + X0];
  H10 := FElev[Row0 + X1];
  H01 := FElev[Row1 + X0];
  H11 := FElev[Row1 + X1];

  TopH := H00 + (H10 - H00) * Fx;
  BotH := H01 + (H11 - H01) * Fx;
  Result := TopH + (BotH - TopH) * Fy;
end;

function TTerrainMap.GetSurfaceFast(AX, AY: Integer): TTerrainSurface; inline;
begin
  if AX < 0 then
    AX := 0
  else if AX >= FWidth then
    AX := FWidth - 1;

  if AY < 0 then
    AY := 0
  else if AY >= FHeight then
    AY := FHeight - 1;

  Result := TTerrainSurface(FSurface[AY * FWidth + AX]);
end;

function TTerrainMap.GetSurface(AX, AY: Single): TTerrainSurface; inline;
begin
  Result := GetSurfaceFast(Round(AX), Round(AY));
end;

function TTerrainMap.GetSlopeDegFast(AX, AY: Integer): Single; inline;
begin
  if AX < 0 then
    AX := 0
  else if AX >= FWidth then
    AX := FWidth - 1;

  if AY < 0 then
    AY := 0
  else if AY >= FHeight then
    AY := FHeight - 1;

  Result := FSlopeQuarterDeg[AY * FWidth + AX] * INV_QUARTER_DEG;
end;

function TTerrainMap.GetSlopeDeg(AX, AY: Single): Single;
var
  X0, Y0, X1, Y1, Row0, Row1: Integer;
  Fx, Fy, S00, S10, S01, S11, TopS, BotS: Single;
begin
  if AX < 0.0 then
    AX := 0.0
  else if AX > MAP_MAX_COORD then
    AX := MAP_MAX_COORD;

  if AY < 0.0 then
    AY := 0.0
  else if AY > MAP_MAX_COORD then
    AY := MAP_MAX_COORD;

  X0 := Trunc(AX);
  Y0 := Trunc(AY);
  X1 := X0 + 1;
  Y1 := Y0 + 1;
  if X1 >= FWidth then
    X1 := FWidth - 1;
  if Y1 >= FHeight then
    Y1 := FHeight - 1;

  Fx := AX - X0;
  Fy := AY - Y0;

  Row0 := Y0 * FWidth;
  Row1 := Y1 * FWidth;

  S00 := FSlopeQuarterDeg[Row0 + X0] * INV_QUARTER_DEG;
  S10 := FSlopeQuarterDeg[Row0 + X1] * INV_QUARTER_DEG;
  S01 := FSlopeQuarterDeg[Row1 + X0] * INV_QUARTER_DEG;
  S11 := FSlopeQuarterDeg[Row1 + X1] * INV_QUARTER_DEG;

  TopS := S00 + (S10 - S00) * Fx;
  BotS := S01 + (S11 - S01) * Fx;
  Result := TopS + (BotS - TopS) * Fy;
end;

procedure TTerrainMap.GetSlopeAndGradient(AX, AY: Single;
  out ASlopeDeg, AGradX, AGradY: Single);
var
  HL, HR, HD, HU: Single;
begin
  HL := GetElevation(AX - 1.0, AY);
  HR := GetElevation(AX + 1.0, AY);
  HD := GetElevation(AX, AY - 1.0);
  HU := GetElevation(AX, AY + 1.0);

  AGradX := (HR - HL) * 0.5;
  AGradY := (HU - HD) * 0.5;
  ASlopeDeg := ArcTan(Sqrt(AGradX * AGradX + AGradY * AGradY)) * RAD_TO_DEG;
end;

procedure TTerrainMap.SampleChassisFootprint(const APos: TVec2f; AHeadingDeg: Single;
  out AElev, ASlopeDeg, APitchDeg, ARollDeg: Single);
var
  Rad, FwdX, FwdY, RightX, RightY: Single;
  HalfL, HalfW: Single;
  HFL, HFR, HRL, HRR: Single;
  FrontAvg, RearAvg, LeftAvg, RightAvg: Single;
  PitchGrad, RollGrad: Single;
begin
  // Compass heading: 0 deg = North (+Y), 90 deg = East (+X)
  Rad := AHeadingDeg * DEG_TO_RAD;
  FwdX := Sin(Rad);
  FwdY := Cos(Rad);
  RightX := FwdY;
  RightY := -FwdX;

  HalfL := ROVER_WHEELBASE_M;        // Front-rear half-span (3.0 m)
  HalfW := ROVER_WHEELBASE_M * 0.75; // Left-right track half-span (2.25 m)

  // Sample elevation at the 4 corners of the 6-wheel chassis footprint
  HFL := GetElevation(APos.X + FwdX * HalfL - RightX * HalfW, APos.Y + FwdY * HalfL - RightY * HalfW);
  HFR := GetElevation(APos.X + FwdX * HalfL + RightX * HalfW, APos.Y + FwdY * HalfL + RightY * HalfW);
  HRL := GetElevation(APos.X - FwdX * HalfL - RightX * HalfW, APos.Y - FwdY * HalfL - RightY * HalfW);
  HRR := GetElevation(APos.X - FwdX * HalfL + RightX * HalfW, APos.Y - FwdY * HalfL + RightY * HalfW);

  AElev := (HFL + HFR + HRL + HRR) * 0.25;

  FrontAvg := (HFL + HFR) * 0.5;
  RearAvg  := (HRL + HRR) * 0.5;
  LeftAvg  := (HFL + HRL) * 0.5;
  RightAvg := (HFR + HRR) * 0.5;

  PitchGrad := (FrontAvg - RearAvg) / (2.0 * HalfL);
  RollGrad  := (LeftAvg - RightAvg) / (2.0 * HalfW);

  APitchDeg := ArcTan(PitchGrad) * RAD_TO_DEG;
  ARollDeg  := ArcTan(RollGrad) * RAD_TO_DEG;
  ASlopeDeg := ArcTan(Sqrt(PitchGrad * PitchGrad + RollGrad * RollGrad)) * RAD_TO_DEG;
end;

function TTerrainMap.RaymarchOccluded(AX, AY, AAzimuthDeg, AElevationDeg,
  AMaxDistM: Single): Boolean;
var
  AzRad, DX, DY, TanEl: Single;
  BaseH, RayH, Dist, StepM, SampleX, SampleY, TerrainH: Single;
  IX, IY: Integer;
begin
  Result := False;
  if AElevationDeg <= 0.5 then
  begin
    Result := True;
    Exit;
  end;
  if AElevationDeg >= 85.0 then
    Exit;

  AzRad := AAzimuthDeg * DEG_TO_RAD;
  DX := Sin(AzRad);
  DY := Cos(AzRad);
  TanEl := Tan(AElevationDeg * DEG_TO_RAD);

  BaseH := GetElevation(AX, AY) + 0.8; // +0.8m accounts for rover deck/antenna height
  Dist := 3.0;
  StepM := 3.0;

  // Adaptive step-size heightfield raymarch with early ceiling exit
  while Dist <= AMaxDistM do
  begin
    SampleX := AX + DX * Dist;
    SampleY := AY + DY * Dist;
    IX := Trunc(SampleX);
    IY := Trunc(SampleY);

    if (IX < 0) or (IX >= FWidth) or (IY < 0) or (IY >= FHeight) then
      Exit;

    RayH := BaseH + Dist * TanEl;
    // Early exit once ray climbs above the highest peak on the entire map
    if RayH > FMaxElevation then
      Exit;

    TerrainH := FElev[IY * FWidth + IX];
    if TerrainH > RayH then
    begin
      Result := True;
      Exit;
    end;

    // Gradually widen march stride with distance to maintain O(log N) speed
    if Dist > 120.0 then
      StepM := 8.0
    else if Dist > 40.0 then
      StepM := 5.0;

    Dist := Dist + StepM;
  end;
end;

function TTerrainMap.IsPointInShadow(AX, AY, ASunAzimuthDeg,
  ASunElevationDeg: Single): Boolean;
begin
  Result := RaymarchOccluded(AX, AY, ASunAzimuthDeg, ASunElevationDeg, 380.0);
end;

function TTerrainMap.HasLineOfSight(AX, AY, AOrbiterAzimuthDeg: Single;
  AOrbiterElevationDeg: Single): Boolean;
begin
  Result := not RaymarchOccluded(AX, AY, AOrbiterAzimuthDeg, AOrbiterElevationDeg, 520.0);
end;

function TTerrainMap.GetRollingResistance(ASurface: TTerrainSurface;
  const ASpecs: TRoverSpecs): Single; inline;
begin
  case ASurface of
    tsBedrock:         Result := ASpecs.RollResBedrock;
    tsCompactRegolith: Result := ASpecs.RollResRegolith;
    tsLooseSand:       Result := ASpecs.RollResLooseSand;
  else
    Result := ASpecs.RollResRegolith;
  end;
end;

function TTerrainMap.GetElevPtr: PSingle; inline;
begin
  if Length(FElev) > 0 then
    Result := @FElev[0]
  else
    Result := nil;
end;

function TTerrainMap.GetSurfacePtr: PByte; inline;
begin
  if Length(FSurface) > 0 then
    Result := @FSurface[0]
  else
    Result := nil;
end;

function TTerrainMap.GetSlopePtr: PByte; inline;
begin
  if Length(FSlopeQuarterDeg) > 0 then
    Result := @FSlopeQuarterDeg[0]
  else
    Result := nil;
end;

end.
