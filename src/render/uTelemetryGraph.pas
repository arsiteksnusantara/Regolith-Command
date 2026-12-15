unit uTelemetryGraph;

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
  uRingBuffer,
  uSimSnapshot;

type
  TTelemetryGraphMode = (
    tgmCombined,
    tgmBattery,
    tgmThermal,
    tgmSlope
  );

  { Win32 CPU-optimized cached telemetry trend renderer for the 12-hour rolling
    ring buffer (Battery Wh, Core Temp C, Terrain Slope deg).
    Uses pre-allocated sample scratch buffers, ring-buffer version dirty-checking,
    and configurable update throttling (default 2 Hz) for zero per-frame allocations. }
  TTelemetryGraph = class
  private
    FBuffer: TBGRABitmap;
    FWidth: Integer;
    FHeight: Integer;

    FMode: TTelemetryGraphMode;
    FAntialias: Boolean;
    FMinUpdateIntervalSec: Single;
    FUpdateAccumSec: Single;

    FLastRingVersion: Cardinal;
    FLastBatteryMaxWh: Double;
    FDirty: Boolean;

    // Pre-allocated linear extraction buffer (zero heap allocation during redraws)
    FSamples: array[0..TELEMETRY_RING_CAP - 1] of TTelemetryPoint;
    FSampleCount: Integer;

    procedure EnsureBufferSize(AWidth, AHeight: Integer);
    procedure DrawLineOpt(X1, Y1, X2, Y2: Single; AColor: TBGRAPixel; AWidth: Single); inline;
    procedure DrawDashedHLine(X1, X2, Y: Integer; AColor: TBGRAPixel);
    procedure DrawBackgroundAndGrid(const APlotRect: TRect; AGridRows, AGridCols: Integer);
    procedure DrawTimeAxisLabels(const APlotRect: TRect);

    procedure DrawSeriesLine(const APlotRect: TRect; ASeriesIdx: Integer;
      AMinVal, AMaxVal: Single; AColor: TBGRAPixel; AWidth: Single;
      AFillAlpha: Byte = 0);

    procedure RenderCombined(const APlotRect: TRect; ABatteryMaxWh: Single);
    procedure RenderBattery(const APlotRect: TRect; ABatteryMaxWh: Single);
    procedure RenderThermal(const APlotRect: TRect);
    procedure RenderSlope(const APlotRect: TRect);
    procedure RenderGraph(const ASnap: TSimSnapshot);
  public
    constructor Create;
    destructor Destroy; override;

    { Configures graph refresh rate (Hz) and antialiased polyline mode from settings. }
    procedure Configure(AGraphHz: Integer; AAntialias: Boolean = True);

    { Switches active visualization mode (Combined, Battery, Thermal, or Slope). }
    procedure SetMode(AMode: TTelemetryGraphMode);
    { Forces a full graph redraw on the next UpdateFromSnapshot call. }
    procedure Invalidate; inline;

    { Resizes the internal offscreen bitmap if the target TPaintBox changed dimensions. }
    procedure SetSize(AWidth, AHeight: Integer);

    { Throttled & version-checked update from the latest simulation snapshot.
      Returns True if the offscreen graph bitmap was redrawn. }
    function UpdateFromSnapshot(const ASnap: TSimSnapshot; ARealDtSec: Single;
      AForce: Boolean = False): Boolean;

    { Fast opaque GDI BitBlt of the cached telemetry graph to a TPaintBox canvas. }
    procedure PresentToCanvas(ACanvas: TCanvas; AX: Integer = 0; AY: Integer = 0); inline;

    property Mode: TTelemetryGraphMode read FMode write SetMode;
    property Antialias: Boolean read FAntialias write FAntialias;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Buffer: TBGRABitmap read FBuffer;
  end;

implementation

const
  PAD_LEFT_PX   = 44;
  PAD_RIGHT_PX  = 10;
  PAD_TOP_PX    = 22;
  PAD_BOTTOM_PX = 18;

  SERIES_BATTERY = 0;
  SERIES_THERMAL = 1;
  SERIES_SLOPE   = 2;

  SLOPE_GRAPH_MAX_DEG = 36.0;

{ TTelemetryGraph }

constructor TTelemetryGraph.Create;
begin
  inherited Create;
  FBuffer := TBGRABitmap.Create(1, 1);
  FWidth := 1;
  FHeight := 1;

  FMode := tgmCombined;
  FAntialias := True;
  FMinUpdateIntervalSec := 0.50; // Default 2 Hz telemetry graph refresh
  FUpdateAccumSec := 0.50;

  FLastRingVersion := High(Cardinal);
  FLastBatteryMaxWh := BATTERY_DEFAULT_CAP_WH;
  FDirty := True;
  FSampleCount := 0;
end;

destructor TTelemetryGraph.Destroy;
begin
  FreeAndNil(FBuffer);
  inherited Destroy;
end;

procedure TTelemetryGraph.Configure(AGraphHz: Integer; AAntialias: Boolean);
var
  ClampedHz: Integer;
begin
  ClampedHz := EnsureRange(AGraphHz, 1, 10);
  FMinUpdateIntervalSec := 1.0 / Single(ClampedHz);
  if FAntialias <> AAntialias then
  begin
    FAntialias := AAntialias;
    FDirty := True;
  end;
end;

procedure TTelemetryGraph.SetMode(AMode: TTelemetryGraphMode);
begin
  if FMode = AMode then
    Exit;
  FMode := AMode;
  FDirty := True;
end;

procedure TTelemetryGraph.Invalidate; inline;
begin
  FDirty := True;
end;

procedure TTelemetryGraph.EnsureBufferSize(AWidth, AHeight: Integer);
begin
  if AWidth < 1 then AWidth := 1;
  if AHeight < 1 then AHeight := 1;

  if (FWidth = AWidth) and (FHeight = AHeight) then
    Exit;

  FWidth := AWidth;
  FHeight := AHeight;
  FBuffer.SetSize(FWidth, FHeight);
  FBuffer.FontName := 'Consolas';
  FBuffer.FontQuality := fqFineAntialiasing;
  FDirty := True;
end;

procedure TTelemetryGraph.SetSize(AWidth, AHeight: Integer);
begin
  EnsureBufferSize(AWidth, AHeight);
end;

procedure TTelemetryGraph.DrawLineOpt(X1, Y1, X2, Y2: Single;
  AColor: TBGRAPixel; AWidth: Single); inline;
begin
  if FAntialias then
    FBuffer.DrawLineAntialias(X1, Y1, X2, Y2, AColor, AWidth)
  else
    FBuffer.DrawLine(Round(X1), Round(Y1), Round(X2), Round(Y2), AColor, True);
end;

procedure TTelemetryGraph.DrawDashedHLine(X1, X2, Y: Integer; AColor: TBGRAPixel);
var
  X, SegEnd: Integer;
begin
  if (Y < 0) or (Y >= FHeight) or (X2 <= X1) then
    Exit;
  X := X1;
  while X < X2 do
  begin
    SegEnd := Min(X + 4, X2);
    FBuffer.DrawLine(X, Y, SegEnd, Y, AColor, True);
    Inc(X, 8);
  end;
end;

procedure TTelemetryGraph.DrawBackgroundAndGrid(const APlotRect: TRect;
  AGridRows, AGridCols: Integer);
var
  I, X, Y: Integer;
  BgPanel, PlotBg, BorderClr, GridClr: TBGRAPixel;
begin
  BgPanel   := BGRA(20, 26, 34, 255);
  PlotBg    := BGRA(14, 19, 26, 255);
  BorderClr := BGRA(52, 66, 84, 255);
  GridClr   := BGRA(40, 52, 68, 175);

  FBuffer.Fill(BgPanel);
  FBuffer.FillRect(APlotRect.Left, APlotRect.Top, APlotRect.Right, APlotRect.Bottom, PlotBg, dmSet);

  for I := 1 to AGridRows - 1 do
  begin
    Y := APlotRect.Top + Round(Single(I) * Single(APlotRect.Bottom - APlotRect.Top) / Single(AGridRows));
    FBuffer.DrawLine(APlotRect.Left + 1, Y, APlotRect.Right - 1, Y, GridClr, True);
  end;

  for I := 1 to AGridCols - 1 do
  begin
    X := APlotRect.Left + Round(Single(I) * Single(APlotRect.Right - APlotRect.Left) / Single(AGridCols));
    FBuffer.DrawLine(X, APlotRect.Top + 1, X, APlotRect.Bottom - 1, GridClr, True);
  end;

  FBuffer.Rectangle(APlotRect.Left, APlotRect.Top, APlotRect.Right, APlotRect.Bottom, BorderClr, dmSet);
end;

procedure TTelemetryGraph.DrawTimeAxisLabels(const APlotRect: TRect);
var
  SpanHrs, MidHrs: Double;
  LabelClr: TBGRAPixel;
  MidX, LabelY: Integer;
begin
  LabelClr := BGRA(138, 154, 172, 235);
  LabelY := APlotRect.Bottom + 3;
  MidX := (APlotRect.Left + APlotRect.Right) div 2;

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [];

  if FSampleCount >= 2 then
  begin
    SpanHrs := Max(0.05, FSamples[FSampleCount - 1].SimHours - FSamples[0].SimHours);
    MidHrs := SpanHrs * 0.5;
    FBuffer.TextOut(APlotRect.Left, LabelY, Format('-%.1fh', [SpanHrs]), LabelClr, taLeftJustify);
    FBuffer.TextOut(MidX, LabelY, Format('-%.1fh', [MidHrs]), LabelClr, taCenter);
    FBuffer.TextOut(APlotRect.Right, LabelY, 'NOW', LabelClr, taRightJustify);
  end
  else
  begin
    FBuffer.TextOut(APlotRect.Left, LabelY, '-12.0h', LabelClr, taLeftJustify);
    FBuffer.TextOut(MidX, LabelY, '-6.0h', LabelClr, taCenter);
    FBuffer.TextOut(APlotRect.Right, LabelY, 'NOW', LabelClr, taRightJustify);
  end;
end;

procedure TTelemetryGraph.DrawSeriesLine(const APlotRect: TRect; ASeriesIdx: Integer;
  AMinVal, AMaxVal: Single; AColor: TBGRAPixel; AWidth: Single; AFillAlpha: Byte);
var
  PlotW, PlotH, InvRange, InvSpan: Single;
  I, Stride, PrevIdx: Integer;
  Val, Norm, X0, Y0, X1, Y1, BaseY: Single;
  FillClr: TBGRAPixel;
  Quad: array[0..3] of TPointF;

  function SampleValue(AIdx: Integer): Single; inline;
  begin
    case ASeriesIdx of
      SERIES_BATTERY: Result := FSamples[AIdx].BatteryWh;
      SERIES_THERMAL: Result := FSamples[AIdx].CoreTempC;
    else
      Result := FSamples[AIdx].SlopeDeg;
    end;
  end;

  function MapY(AV: Single): Single; inline;
  begin
    Norm := EnsureRange((AV - AMinVal) * InvRange, 0.0, 1.0);
    Result := Single(APlotRect.Bottom - 2) - Norm * (PlotH - 4.0);
  end;

begin
  if FSampleCount <= 0 then
    Exit;

  PlotW := Single(APlotRect.Right - APlotRect.Left);
  PlotH := Single(APlotRect.Bottom - APlotRect.Top);
  if (PlotW < 4.0) or (PlotH < 4.0) then
    Exit;

  if (AMaxVal - AMinVal) > 0.0001 then
    InvRange := 1.0 / (AMaxVal - AMinVal)
  else
    InvRange := 1.0;

  if FSampleCount = 1 then
  begin
    Y0 := MapY(SampleValue(0));
    FBuffer.FillEllipseAntialias(Single(APlotRect.Right - 3), Y0, 2.5, 2.5, AColor);
    Exit;
  end;

  // Subsample stride automatically when plot is narrower than sample count
  Stride := Max(1, FSampleCount div Max(16, Round(PlotW)));
  InvSpan := 1.0 / Single(FSampleCount - 1);
  BaseY := Single(APlotRect.Bottom - 1);

  FillClr := AColor;
  FillClr.alpha := AFillAlpha;

  PrevIdx := 0;
  X0 := Single(APlotRect.Left + 1);
  Y0 := MapY(SampleValue(0));

  I := Stride;
  while PrevIdx < FSampleCount - 1 do
  begin
    if I >= FSampleCount then
      I := FSampleCount - 1;

    Val := SampleValue(I);
    X1 := Single(APlotRect.Left + 1) + (Single(I) * InvSpan) * (PlotW - 2.0);
    Y1 := MapY(Val);

    if AFillAlpha > 0 then
    begin
      Quad[0].x := X0; Quad[0].y := Y0;
      Quad[1].x := X1; Quad[1].y := Y1;
      Quad[2].x := X1; Quad[2].y := BaseY;
      Quad[3].x := X0; Quad[3].y := BaseY;
      FBuffer.FillPolyAntialias(Quad, FillClr);
    end;

    DrawLineOpt(X0, Y0, X1, Y1, AColor, AWidth);

    PrevIdx := I;
    X0 := X1;
    Y0 := Y1;
    Inc(I, Stride);
  end;

  // Highlight latest telemetry sample point on the right edge
  FBuffer.FillEllipseAntialias(X0, Y0, 2.6, 2.6, AColor);
end;

procedure TTelemetryGraph.RenderCombined(const APlotRect: TRect;
  ABatteryMaxWh: Single);
var
  BatClr, TempClr, SlopeClr, AxisClr: TBGRAPixel;
  Latest: TTelemetryPoint;
  BatPct: Single;
  HeaderX: Integer;
begin
  BatClr   := BGRA(64, 212, 240, 245); // Cyan: Battery SoC
  TempClr  := BGRA(236, 174, 54, 245); // Amber: Core Temperature
  SlopeClr := BGRA(232, 92, 76, 230);  // Coral-Red: Terrain Slope
  AxisClr  := BGRA(140, 158, 176, 225);

  DrawBackgroundAndGrid(APlotRect, 4, 4);

  // Normalized 0..100% left axis labels for multi-series comparison
  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [];
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Top - 3, '100%', AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, (APlotRect.Top + APlotRect.Bottom) div 2 - 5, '50%', AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Bottom - 10, '0%', AxisClr, taRightJustify);

  // Plot all 3 normalized telemetry curves
  DrawSeriesLine(APlotRect, SERIES_SLOPE,   0.0, SLOPE_GRAPH_MAX_DEG, SlopeClr, 1.4, 0);
  DrawSeriesLine(APlotRect, SERIES_THERMAL, TEMP_CORE_MIN_C, TEMP_CORE_MAX_C, TempClr, 1.6, 0);
  DrawSeriesLine(APlotRect, SERIES_BATTERY, 0.0, Max(100.0, ABatteryMaxWh), BatClr, 1.8, 28);

  // Compact color-coded legend + live readout header
  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [fsBold];
  HeaderX := APlotRect.Left;

  if FSampleCount > 0 then
  begin
    Latest := FSamples[FSampleCount - 1];
    BatPct := EnsureRange((Latest.BatteryWh / Max(100.0, ABatteryMaxWh)) * 100.0, 0.0, 100.0);

    FBuffer.TextOut(HeaderX, 5, Format('BAT %.0f%%', [BatPct]), BatClr, taLeftJustify);
    FBuffer.TextOut((APlotRect.Left + APlotRect.Right) div 2, 5,
      Format('CORE %.1fC', [Latest.CoreTempC]), TempClr, taCenter);
    FBuffer.TextOut(APlotRect.Right, 5,
      Format('SLP %.1f' + #$B0, [Latest.SlopeDeg]), SlopeClr, taRightJustify);
  end
  else
  begin
    FBuffer.TextOut(HeaderX, 5, 'BAT', BatClr, taLeftJustify);
    FBuffer.TextOut((APlotRect.Left + APlotRect.Right) div 2, 5, 'CORE TEMP', TempClr, taCenter);
    FBuffer.TextOut(APlotRect.Right, 5, 'SLOPE', SlopeClr, taRightJustify);
  end;

  DrawTimeAxisLabels(APlotRect);
end;

procedure TTelemetryGraph.RenderBattery(const APlotRect: TRect;
  ABatteryMaxWh: Single);
var
  MaxWh: Single;
  PlotH, YCrit, YWarn: Integer;
  BatClr, AxisClr: TBGRAPixel;
  LatestWh, Pct: Single;
begin
  MaxWh := Max(100.0, ABatteryMaxWh);
  BatClr := BGRA(64, 212, 240, 250);
  AxisClr := BGRA(140, 158, 176, 225);

  DrawBackgroundAndGrid(APlotRect, 4, 4);

  PlotH := APlotRect.Bottom - APlotRect.Top;
  // Critical 10% deep-discharge ceiling & 20% score discipline line
  YCrit := APlotRect.Bottom - Round(0.10 * PlotH);
  YWarn := APlotRect.Bottom - Round(0.20 * PlotH);

  FBuffer.FillRect(APlotRect.Left + 1, YCrit, APlotRect.Right - 1, APlotRect.Bottom - 1,
    BGRA(224, 56, 56, 36), dmDrawWithTransparency);
  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YCrit, BGRA(232, 72, 72, 195));
  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YWarn, BGRA(232, 168, 48, 150));

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [];
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Top - 3, Format('%.0f', [MaxWh]), AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, (APlotRect.Top + APlotRect.Bottom) div 2 - 5, Format('%.0f', [MaxWh * 0.5]), AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Bottom - 10, '0Wh', AxisClr, taRightJustify);

  DrawSeriesLine(APlotRect, SERIES_BATTERY, 0.0, MaxWh, BatClr, 2.0, 42);

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [fsBold];
  FBuffer.TextOut(APlotRect.Left, 5, 'BATTERY CHARGE (Wh)', BatClr, taLeftJustify);
  if FSampleCount > 0 then
  begin
    LatestWh := FSamples[FSampleCount - 1].BatteryWh;
    Pct := EnsureRange((LatestWh / MaxWh) * 100.0, 0.0, 100.0);
    FBuffer.TextOut(APlotRect.Right, 5, Format('%.0f / %.0f Wh (%.0f%%)', [LatestWh, MaxWh, Pct]),
      BGRA(224, 236, 246, 245), taRightJustify);
  end;

  DrawTimeAxisLabels(APlotRect);
end;

procedure TTelemetryGraph.RenderThermal(const APlotRect: TRect);
var
  PlotH: Single;
  YSafeHi, YSafeLo, YFatalLo: Integer;
  TempClr, AxisClr: TBGRAPixel;
  LatestC: Single;

  function TempToY(ATempC: Single): Integer; inline;
  var
    Norm: Single;
  begin
    Norm := EnsureRange((ATempC - TEMP_CORE_MIN_C) / (TEMP_CORE_MAX_C - TEMP_CORE_MIN_C), 0.0, 1.0);
    Result := APlotRect.Bottom - Round(Norm * PlotH);
  end;

begin
  TempClr := BGRA(236, 174, 54, 250);
  AxisClr := BGRA(140, 158, 176, 225);

  DrawBackgroundAndGrid(APlotRect, 4, 4);
  PlotH := Single(APlotRect.Bottom - APlotRect.Top);

  // Safe thermal band [-20..+45 C] and fatal freeze ceiling [-55 C]
  YSafeHi := TempToY(TEMP_SAFE_MAX_C);
  YSafeLo := TempToY(TEMP_SAFE_MIN_C);
  YFatalLo := TempToY(TEMP_FATAL_LOW_C);

  FBuffer.FillRect(APlotRect.Left + 1, YSafeHi, APlotRect.Right - 1, YSafeLo,
    BGRA(56, 200, 104, 26), dmDrawWithTransparency);
  FBuffer.FillRect(APlotRect.Left + 1, YFatalLo, APlotRect.Right - 1, APlotRect.Bottom - 1,
    BGRA(48, 132, 232, 42), dmDrawWithTransparency);

  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YSafeHi, BGRA(232, 168, 48, 145));
  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YSafeLo, BGRA(72, 164, 238, 145));
  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YFatalLo, BGRA(232, 68, 68, 195));

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [];
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Top - 3, '+65C', AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, TempToY(0.0) - 5, '0C', AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Bottom - 10, '-70C', AxisClr, taRightJustify);

  DrawSeriesLine(APlotRect, SERIES_THERMAL, TEMP_CORE_MIN_C, TEMP_CORE_MAX_C, TempClr, 2.0, 26);

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [fsBold];
  FBuffer.TextOut(APlotRect.Left, 5, 'AVIONICS CORE TEMP (C)', TempClr, taLeftJustify);
  if FSampleCount > 0 then
  begin
    LatestC := FSamples[FSampleCount - 1].CoreTempC;
    FBuffer.TextOut(APlotRect.Right, 5, Format('%.1f C', [LatestC]),
          BGRA(224, 236, 246, 245), taRightJustify);
  end;

  DrawTimeAxisLabels(APlotRect);
end;

procedure TTelemetryGraph.RenderSlope(const APlotRect: TRect);
var
  PlotH: Single;
  YSafe, YRollover: Integer;
  SlopeClr, AxisClr: TBGRAPixel;
  LatestDeg: Single;

  function SlopeToY(ADeg: Single): Integer; inline;
  var
    Norm: Single;
  begin
    Norm := EnsureRange(ADeg / SLOPE_GRAPH_MAX_DEG, 0.0, 1.0);
    Result := APlotRect.Bottom - Round(Norm * PlotH);
  end;

begin
  SlopeClr := BGRA(236, 114, 72, 250);
  AxisClr := BGRA(140, 158, 176, 225);

  DrawBackgroundAndGrid(APlotRect, 4, 4);
  PlotH := Single(APlotRect.Bottom - APlotRect.Top);

  YSafe := SlopeToY(SLOPE_SAFE_MAX_DEG);
  YRollover := SlopeToY(SLOPE_ROLLOVER_DEG);

  // Rollover fatal zone (>= 32 deg) and high-slip caution zone (22..32 deg)
  FBuffer.FillRect(APlotRect.Left + 1, APlotRect.Top + 1, APlotRect.Right - 1, YRollover,
    BGRA(224, 56, 56, 48), dmDrawWithTransparency);
  FBuffer.FillRect(APlotRect.Left + 1, YRollover, APlotRect.Right - 1, YSafe,
    BGRA(232, 168, 48, 26), dmDrawWithTransparency);

  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YRollover, BGRA(232, 68, 68, 210));
  DrawDashedHLine(APlotRect.Left + 1, APlotRect.Right - 1, YSafe, BGRA(232, 168, 48, 165));

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [];
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Top - 3, '36' + #$B0, AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, SlopeToY(18.0) - 5, '18' + #$B0, AxisClr, taRightJustify);
  FBuffer.TextOut(APlotRect.Left - 4, APlotRect.Bottom - 10, '0' + #$B0, AxisClr, taRightJustify);

  DrawSeriesLine(APlotRect, SERIES_SLOPE, 0.0, SLOPE_GRAPH_MAX_DEG, SlopeClr, 2.0, 36);

  FBuffer.FontHeight := 10;
  FBuffer.FontStyle := [fsBold];
  FBuffer.TextOut(APlotRect.Left, 5, 'TERRAIN SLOPE (DEG)', SlopeClr, taLeftJustify);
  if FSampleCount > 0 then
  begin
    LatestDeg := FSamples[FSampleCount - 1].SlopeDeg;
    FBuffer.TextOut(APlotRect.Right, 5, Format('%.1f' + #$B0, [LatestDeg]),
      BGRA(224, 236, 246, 245), taRightJustify);
  end;

  DrawTimeAxisLabels(APlotRect);
end;

procedure TTelemetryGraph.RenderGraph(const ASnap: TSimSnapshot);
var
  PlotRect: TRect;
  BatMaxWh: Single;
begin
  if (FWidth < 80) or (FHeight < 56) then
  begin
    FBuffer.Fill(BGRA(20, 26, 34, 255));
    FBuffer.InvalidateBitmap;
    Exit;
  end;

  FSampleCount := ASnap.TelemetryHistory.CopyToLinear(FSamples);
  BatMaxWh := Single(Max(100.0, ASnap.Rover.BatteryMaxCapWh));

  PlotRect.Left   := PAD_LEFT_PX;
  PlotRect.Top    := PAD_TOP_PX;
  PlotRect.Right  := FWidth - PAD_RIGHT_PX;
  PlotRect.Bottom := FHeight - PAD_BOTTOM_PX;

  case FMode of
    tgmBattery: RenderBattery(PlotRect, BatMaxWh);
    tgmThermal: RenderThermal(PlotRect);
    tgmSlope:   RenderSlope(PlotRect);
  else
    RenderCombined(PlotRect, BatMaxWh);
  end;

  FBuffer.InvalidateBitmap;
end;

function TTelemetryGraph.UpdateFromSnapshot(const ASnap: TSimSnapshot;
  ARealDtSec: Single; AForce: Boolean): Boolean;
var
  RingVer: Cardinal;
  CapChanged: Boolean;
begin
  Result := False;

  if ARealDtSec > 0.0 then
    FUpdateAccumSec := FUpdateAccumSec + ARealDtSec;

  RingVer := ASnap.TelemetryHistory.Version;
  CapChanged := Abs(ASnap.Rover.BatteryMaxCapWh - FLastBatteryMaxWh) > 0.5;

  if (not AForce) and (not FDirty) then
  begin
    if (RingVer = FLastRingVersion) and (not CapChanged) then
      Exit;
    if FUpdateAccumSec < FMinUpdateIntervalSec then
      Exit;
  end;

  RenderGraph(ASnap);

  FLastRingVersion := RingVer;
  FLastBatteryMaxWh := ASnap.Rover.BatteryMaxCapWh;
  FUpdateAccumSec := 0.0;
  FDirty := False;
  Result := True;
end;

procedure TTelemetryGraph.PresentToCanvas(ACanvas: TCanvas; AX: Integer;
  AY: Integer); inline;
begin
  if (ACanvas <> nil) and (FBuffer <> nil) and (FBuffer.Width > 0) then
    FBuffer.Draw(ACanvas, AX, AY, True);
end;

end.

