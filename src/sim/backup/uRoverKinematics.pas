unit uRoverKinematics;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes,
  uTerrainMap;

type
  { Deterministic output metrics produced by a single fixed-timestep kinematics step. }
  TKinematicsStepResult = record
    Arrived: Boolean;           // True once rover enters WAYPOINT_ARRIVAL_M radius
    RolledOver: Boolean;        // True if local slope reached RolloverSlopeDeg (32 deg)
    Immobilized: Boolean;       // True if 100% loose-sand slip with depleted escape energy
    MotorPowerW: Single;        // Active electrical load drawn by drive motors (W)
    MotorWasteHeatW: Single;    // Thermal load injected into chassis/avionics (W)
    MovedDistM: Single;         // Actual displacement achieved during this step (m)
    ShouldEmitTrack: Boolean;   // True when accumulated travel warrants a Layer 2 stamp
    SlipIncident: Boolean;      // Edge-triggered flag when slip crosses > 50% penalty threshold
  end;

  { 2D point-center rover mobility model with 4-corner terrain footprint probing.
    Handles Ackermann/skid steering, rolling resistance, quadratic loose-sand slip,
    wheel wear, degraded-chassis drift, steering actuator jams, and route estimation.
    Strictly zero-allocation inside simulation ticks for Win32 stability. }
  TRoverKinematics = class
  private
    FSpecs: TRoverSpecs;
    FTrackDistAccum: Single;
    FDriftPhase: Single;
    FJammedSteerSign: Single;
    FHazardSlipBonus: Single;
    FInHighSlipIncident: Boolean;

    function NormalizeAngle360(AAngleDeg: Single): Single; inline;
    function ShortestAngleDiffDeg(AFromDeg, AToDeg: Single): Single; inline;
  public
    constructor Create;

    { Resets transient kinematic accumulators and binds rover hardware specifications. }
    procedure Reset(const ASpecs: TRoverSpecs);
    { Updates hardware specs (e.g., after applying unlocked upgrades). }
    procedure ApplySpecs(const ASpecs: TRoverSpecs);

    { Injects a transient slip surge caused by hitting an undetected soft sand pocket. }
    procedure InjectSlipSpike(ASlipPct: Single);
    { Locks or releases steering deflection due to cold/worn actuator jam anomaly. }
    procedure SetActuatorJam(AJammed: Boolean; ADirectionSign: Single = 1.0);

    { Evaluates terrain elevation, 4-corner slope/pitch/roll, and surface type while stationary. }
    procedure SampleStaticFootprint(ATerrain: TTerrainMap; var ARover: TRoverTelemetry);

    { Computes deterministic wheel slip percentage [0..100] from terrain, slope, pitch, and wear. }
    function ComputeSlipPct(ASurface: TTerrainSurface; ASlopeDeg, APitchDeg,
      AIntegrityPct: Single): Single;

    { Computes active drive motor power demand (W) from speed, rolling resistance, grade, and wear. }
    function ComputeMotorPowerW(ATargetSpeedMps: Single; ASurface: TTerrainSurface;
      APitchDeg, AIntegrityPct: Single): Single;

    { Advances rover kinematics by one fixed timestep toward ATargetPos.
      Returns True while rover remains operational, False on rollover or fatal failure. }
    function StepNavigation(ATerrain: TTerrainMap; var ARover: TRoverTelemetry;
      const ATargetPos: TVec2f; ATargetSpeedMps: Single; ADtSec: Single;
      out ARes: TKinematicsStepResult): Boolean;

    { Samples terrain along a straight segment to estimate distance, travel time,
      energy cost (Wh), and peak slope for HUD Inspector and Command Queue planning. }
    procedure EstimateSegmentCost(ATerrain: TTerrainMap; const AFromPos, AToPos: TVec2f;
      ATargetSpeedMps, AIntegrityPct: Single;
      out ADistM, AEstTimeSec, AEstEnergyWh, AMaxSlopeDeg: Single);
  end;

implementation

const
  DEG_TO_RAD          = Pi / 180.0;
  RAD_TO_DEG          = 180.0 / Pi;
  MAX_TURN_RATE_DPS   = 26.0;   // Realistic slow planetary rover turn rate (deg/sec)
  MAX_STEER_WHEEL_DEG = 28.0;   // Visual wheel steering deflection limit
  TRACK_STAMP_STEP_M  = 1.6;    // Distance between persistent wheel track stamps
  SLIP_DECAY_PER_SEC  = 1.2;    // Decay rate of transient hazard slip spike
  ESCAPE_RESERVE_WH   = 20.0;   // Minimum battery needed to attempt reverse recovery

{ TRoverKinematics }

constructor TRoverKinematics.Create;
begin
  inherited Create;
  FillChar(FSpecs, SizeOf(TRoverSpecs), 0);
  FTrackDistAccum := 0.0;
  FDriftPhase := 0.0;
  FJammedSteerSign := 1.0;
  FHazardSlipBonus := 0.0;
  FInHighSlipIncident := False;
end;

procedure TRoverKinematics.Reset(const ASpecs: TRoverSpecs);
begin
  FSpecs := ASpecs;
  FTrackDistAccum := 0.0;
  FDriftPhase := 0.0;
  FJammedSteerSign := 1.0;
  FHazardSlipBonus := 0.0;
  FInHighSlipIncident := False;
end;

procedure TRoverKinematics.ApplySpecs(const ASpecs: TRoverSpecs);
begin
  FSpecs := ASpecs;
end;

procedure TRoverKinematics.InjectSlipSpike(ASlipPct: Single);
begin
  if ASlipPct > FHazardSlipBonus then
    FHazardSlipBonus := EnsureRange(ASlipPct, 0.0, 100.0);
end;

procedure TRoverKinematics.SetActuatorJam(AJammed: Boolean; ADirectionSign: Single);
begin
  if AJammed then
  begin
    if ADirectionSign < 0.0 then
      FJammedSteerSign := -1.0
    else
      FJammedSteerSign := 1.0;
  end;
end;

function TRoverKinematics.NormalizeAngle360(AAngleDeg: Single): Single; inline;
begin
  Result := AAngleDeg;
  while Result < 0.0 do
    Result := Result + 360.0;
  while Result >= 360.0 do
    Result := Result - 360.0;
end;

function TRoverKinematics.ShortestAngleDiffDeg(AFromDeg, AToDeg: Single): Single; inline;
begin
  Result := NormalizeAngle360(AToDeg) - NormalizeAngle360(AFromDeg);
  if Result > 180.0 then
    Result := Result - 360.0
  else if Result < -180.0 then
    Result := Result + 360.0;
end;

procedure TRoverKinematics.SampleStaticFootprint(ATerrain: TTerrainMap;
  var ARover: TRoverTelemetry);
var
  Elev, Slope, Pitch, Roll: Single;
begin
  ARover.PrevPos := ARover.Pos;
  ARover.PrevHeadingDeg := ARover.HeadingDeg;
  ARover.ActualSpeedMps := 0.0;
  ARover.SlipPct := 0.0;
  ARover.SteerAngleDeg := 0.0;
  FInHighSlipIncident := False;

  if (ATerrain = nil) or (not ATerrain.IsGenerated) then
    Exit;

  ATerrain.SampleChassisFootprint(ARover.Pos, ARover.HeadingDeg, Elev, Slope, Pitch, Roll);
  ARover.ElevationM := Elev;
  ARover.SlopeDeg := Slope;
  ARover.PitchDeg := Pitch;
  ARover.RollDeg := Roll;
  ARover.Surface := ATerrain.GetSurface(ARover.Pos.X, ARover.Pos.Y);
end;

function TRoverKinematics.ComputeSlipPct(ASurface: TTerrainSurface;
  ASlopeDeg, APitchDeg, AIntegrityPct: Single): Single;
var
  BaseSlip, ExcessDeg, UphillBonus, WearPenalty: Single;
begin
  if ASlopeDeg < 0.0 then
    ASlopeDeg := 0.0;

  // Base surface traction model
  case ASurface of
    tsBedrock:
      begin
        BaseSlip := ASlopeDeg * 0.45;
      end;
    tsCompactRegolith:
      begin
        BaseSlip := ASlopeDeg * 0.85;
      end;
    tsLooseSand:
      begin
        BaseSlip := 6.0 + ASlopeDeg * 1.65;
        // Quadratic slip surge above 15 deg on loose sand per blueprint physics
        if ASlopeDeg > FSpecs.LooseSandQuadSlipDeg then
        begin
          ExcessDeg := ASlopeDeg - FSpecs.LooseSandQuadSlipDeg;
          BaseSlip := BaseSlip + (0.48 * ExcessDeg * ExcessDeg);
        end;
        // Deep-grouser wheel upgrade mitigates loose-sand traction loss
        BaseSlip := Max(0.0, BaseSlip - FSpecs.SandSlipReductionPct);
      end;
  else
    BaseSlip := ASlopeDeg * 0.85;
  end;

  // High-slope danger band (23..31 deg) steepens wheel slip on all soil types
  if ASlopeDeg >= FSpecs.HighSlipSlopeMinDeg then
  begin
    ExcessDeg := ASlopeDeg - FSpecs.HighSlipSlopeMinDeg;
    BaseSlip := BaseSlip + ExcessDeg * 3.8;
  end;

  // Climbing uphill increases wheel shear; descending slightly reduces drive slip
  if APitchDeg > 0.0 then
    UphillBonus := APitchDeg * 0.45
  else
    UphillBonus := Max(-6.0, APitchDeg * 0.20);

  // Degraded chassis/wheels (< 40%) lose mechanical grip
  if AIntegrityPct < FSpecs.DegradedThresholdPct then
    WearPenalty := (FSpecs.DegradedThresholdPct - AIntegrityPct) * 0.35
  else
    WearPenalty := 0.0;

  Result := EnsureRange(BaseSlip + UphillBonus + WearPenalty + FHazardSlipBonus, 0.0, 100.0);
end;

function TRoverKinematics.ComputeMotorPowerW(ATargetSpeedMps: Single;
  ASurface: TTerrainSurface; APitchDeg, AIntegrityPct: Single): Single;
var
  SpeedRatio, RollRes, GradeMult, PowerW: Single;
begin
  if ATargetSpeedMps <= 0.0001 then
  begin
    Result := 0.0;
    Exit;
  end;

  SpeedRatio := EnsureRange(ATargetSpeedMps / Max(0.05, FSpecs.MaxTargetSpeedMps), 0.15, 1.0);

  case ASurface of
    tsBedrock:         RollRes := FSpecs.RollResBedrock;
    tsCompactRegolith: RollRes := FSpecs.RollResRegolith;
    tsLooseSand:       RollRes := FSpecs.RollResLooseSand;
  else
    RollRes := FSpecs.RollResRegolith;
  end;

  // Gravitational component proportional to sin(pitch) on uphill climbs
  if APitchDeg >= 0.0 then
    GradeMult := 1.0 + Sin(EnsureRange(APitchDeg, 0.0, 45.0) * DEG_TO_RAD) * 3.2
  else
    GradeMult := Max(0.65, 1.0 + Sin(EnsureRange(APitchDeg, -45.0, 0.0) * DEG_TO_RAD) * 1.0);

  // Nominal drive load scales linearly with speed, surface resistance, and incline
  PowerW := FSpecs.NominalDrivePowerW * (0.28 + 0.72 * SpeedRatio) * RollRes * GradeMult;

  // Degraded chassis (< 40% integrity) draws +35% higher motor current
  if AIntegrityPct < FSpecs.DegradedThresholdPct then
    PowerW := PowerW * FSpecs.DegradedMotorPowerMult;

  Result := EnsureRange(PowerW, 5.0, FSpecs.MaxSystemLoadW - FSpecs.AvionicsBaseLoadW);
end;

function TRoverKinematics.StepNavigation(ATerrain: TTerrainMap;
  var ARover: TRoverTelemetry; const ATargetPos: TVec2f; ATargetSpeedMps: Single;
  ADtSec: Single; out ARes: TKinematicsStepResult): Boolean;
var
  DX, DY, DistToTarget: Single;
  DesiredHeading, AngleErr, MaxTurn, TurnStep, DriftRate: Single;
  ClampedSpeed, TractionRatio, ActualSpeed, StepDist: Single;
  HeadingRad, NewX, NewY: Single;
  Elev, Slope, Pitch, Roll, WearPerSec: Single;
begin
  Result := True;
  FillChar(ARes, SizeOf(TKinematicsStepResult), 0);

  // Preserve previous pose for sub-frame visual interpolation in Main Thread
  ARover.PrevPos := ARover.Pos;
  ARover.PrevHeadingDeg := ARover.HeadingDeg;

  if (ATerrain = nil) or (not ATerrain.IsGenerated) or (ADtSec <= 0.0) then
    Exit;

  DX := ATargetPos.X - ARover.Pos.X;
  DY := ATargetPos.Y - ARover.Pos.Y;
  DistToTarget := Sqrt(DX * DX + DY * DY);

  if DistToTarget <= WAYPOINT_ARRIVAL_M then
  begin
    ARover.ActualSpeedMps := 0.0;
    ARover.SteerAngleDeg := 0.0;
    ARover.SlipPct := 0.0;
    FInHighSlipIncident := False;
    ARes.Arrived := True;
    Exit;
  end;

  // 1. Steering control (compass convention: 0 deg = +Y North, 90 deg = +X East)
  DesiredHeading := NormalizeAngle360(ArcTan2(DX, DY) * RAD_TO_DEG);
  AngleErr := ShortestAngleDiffDeg(ARover.HeadingDeg, DesiredHeading);
  MaxTurn := MAX_TURN_RATE_DPS * ADtSec;

  if ARover.ActuatorJammed then
  begin
    // Jammed steering actuator locks wheels to one side until recalibrated
    TurnStep := FJammedSteerSign * MaxTurn * 0.55;
    ARover.SteerAngleDeg := FJammedSteerSign * MAX_STEER_WHEEL_DEG;
  end
  else
  begin
    if Abs(AngleErr) <= MaxTurn then
      TurnStep := AngleErr
    else if AngleErr > 0.0 then
      TurnStep := MaxTurn
    else
      TurnStep := -MaxTurn;

    ARover.SteerAngleDeg := EnsureRange(AngleErr, -MAX_STEER_WHEEL_DEG, MAX_STEER_WHEEL_DEG);

    // Degraded wheels (< 40% integrity) induce persistent heading drift
    if ARover.ChassisIntegrityPct < FSpecs.DegradedThresholdPct then
    begin
      FDriftPhase := FDriftPhase + ADtSec * 0.35;
      DriftRate := (FSpecs.DegradedThresholdPct - ARover.ChassisIntegrityPct) * 0.14;
      TurnStep := TurnStep + Sin(FDriftPhase) * DriftRate * ADtSec;
    end;
  end;

  ARover.HeadingDeg := NormalizeAngle360(ARover.HeadingDeg + TurnStep);

  // 2. Sample 4-corner terrain footprint and soil classification at current pose
  ATerrain.SampleChassisFootprint(ARover.Pos, ARover.HeadingDeg, Elev, Slope, Pitch, Roll);
  ARover.ElevationM := Elev;
  ARover.SlopeDeg := Slope;
  ARover.PitchDeg := Pitch;
  ARover.RollDeg := Roll;
  ARover.Surface := ATerrain.GetSurface(ARover.Pos.X, ARover.Pos.Y);

  // 3. Check fatal rollover threshold (>= 32 deg)
  if ARover.SlopeDeg >= FSpecs.RolloverSlopeDeg then
  begin
    ARover.ActualSpeedMps := 0.0;
    ARes.RolledOver := True;
    Result := False;
    Exit;
  end;

  // 4. Compute speed, wheel slip, traction loss, and motor electrical/thermal loads
  ClampedSpeed := EnsureRange(ATargetSpeedMps, FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps);
  // Slow forward travel while pivoting sharply toward a new waypoint
  if (not ARover.ActuatorJammed) and (Abs(AngleErr) > 55.0) then
    ClampedSpeed := ClampedSpeed * 0.35;

  ARover.SlipPct := ComputeSlipPct(ARover.Surface, ARover.SlopeDeg, ARover.PitchDeg, ARover.ChassisIntegrityPct);
  TractionRatio := Max(0.0, 1.0 - (ARover.SlipPct * 0.01));
  ActualSpeed := ClampedSpeed * TractionRatio;

  // Motor draws full demanded power even when wheels spin with heavy slip
  ARes.MotorPowerW := ComputeMotorPowerW(ClampedSpeed, ARover.Surface, ARover.PitchDeg, ARover.ChassisIntegrityPct);
  // Higher slip converts proportionally more motor power into waste heat
  ARes.MotorWasteHeatW := ARes.MotorPowerW * (0.35 + 0.65 * (ARover.SlipPct * 0.01));

  // 5. Edge-triggered high-slip penalty tracking (> 50% slip)
  if ARover.SlipPct >= SLIP_PENALTY_PCT then
  begin
    if not FInHighSlipIncident then
    begin
      FInHighSlipIncident := True;
      ARes.SlipIncident := True;
    end;
  end
  else if ARover.SlipPct < (SLIP_PENALTY_PCT - 8.0) then
    FInHighSlipIncident := False;

  // 6. Wheel & chassis abrasive wear during high slip (> 40% slip = -1% per 5 sim mins)
  if ARover.SlipPct > FSpecs.HighSlipWearThresholdPct then
  begin
    WearPerSec := FSpecs.WheelWearPer5MinPct / 300.0;
    ARover.ChassisIntegrityPct := Max(0.0, ARover.ChassisIntegrityPct - WearPerSec * ADtSec);
  end;

  // 7. Check permanent sand immobilization condition
  if (ARover.SlipPct >= (SLIP_IMMOBILIZED_PCT - 0.5)) and
     (ARover.Surface = tsLooseSand) and
     (ARover.BatteryWh <= ESCAPE_RESERVE_WH) then
  begin
    ARover.ActualSpeedMps := 0.0;
    ARes.Immobilized := True;
    Result := False;
    Exit;
  end;

  // 8. Integrate world position within map boundaries
  StepDist := ActualSpeed * ADtSec;
  if StepDist > DistToTarget then
    StepDist := DistToTarget;

  HeadingRad := ARover.HeadingDeg * DEG_TO_RAD;
  NewX := EnsureRange(ARover.Pos.X + Sin(HeadingRad) * StepDist, 4.0, MAP_MAX_COORD - 4.0);
  NewY := EnsureRange(ARover.Pos.Y + Cos(HeadingRad) * StepDist, 4.0, MAP_MAX_COORD - 4.0);

  ARes.MovedDistM := Sqrt(Sqr(NewX - ARover.Pos.X) + Sqr(NewY - ARover.Pos.Y));
  ARover.Pos.X := NewX;
  ARover.Pos.Y := NewY;
  ARover.ActualSpeedMps := ActualSpeed;

  // Re-sample footprint after displacement so rollover on newly entered rim is caught immediately
  ATerrain.SampleChassisFootprint(ARover.Pos, ARover.HeadingDeg, Elev, Slope, Pitch, Roll);
  ARover.ElevationM := Elev;
  ARover.SlopeDeg := Slope;
  ARover.PitchDeg := Pitch;
  ARover.RollDeg := Roll;
  ARover.Surface := ATerrain.GetSurface(ARover.Pos.X, ARover.Pos.Y);

  if ARover.SlopeDeg >= FSpecs.RolloverSlopeDeg then
  begin
    ARover.ActualSpeedMps := 0.0;
    ARes.RolledOver := True;
    Result := False;
    Exit;
  end;

  // 9. Decay transient hazard slip spike gradually as wheels churn forward
  if FHazardSlipBonus > 0.0 then
  begin
    FHazardSlipBonus := FHazardSlipBonus - SLIP_DECAY_PER_SEC * ADtSec;
    if FHazardSlipBonus < 0.0 then
      FHazardSlipBonus := 0.0;
  end;

  // 10. Accumulate travel distance for persistent Layer 2 wheel track stamping
  FTrackDistAccum := FTrackDistAccum + ARes.MovedDistM;
  if FTrackDistAccum >= TRACK_STAMP_STEP_M then
  begin
    FTrackDistAccum := FTrackDistAccum - TRACK_STAMP_STEP_M;
    ARes.ShouldEmitTrack := True;
  end;

  // Check waypoint arrival after displacement
  if Vec2fDist(ARover.Pos, ATargetPos) <= WAYPOINT_ARRIVAL_M then
  begin
    ARover.ActualSpeedMps := 0.0;
    ARes.Arrived := True;
  end;
end;

procedure TRoverKinematics.EstimateSegmentCost(ATerrain: TTerrainMap;
  const AFromPos, AToPos: TVec2f; ATargetSpeedMps, AIntegrityPct: Single;
  out ADistM, AEstTimeSec, AEstEnergyWh, AMaxSlopeDeg: Single);
var
  Steps, I: Integer;
  StepLen, T, HeadingDeg, ClampedSpeed: Single;
  CurPos, NextPos: TVec2f;
  H0, H1, SlopeDeg, PitchDeg, SlipPct, EffSpeed, SegTime, MotorW: Single;
  Surface: TTerrainSurface;
begin
  ADistM := Vec2fDist(AFromPos, AToPos);
  AEstTimeSec := 0.0;
  AEstEnergyWh := 0.0;
  AMaxSlopeDeg := 0.0;

  if (ADistM < 0.5) or (ATerrain = nil) or (not ATerrain.IsGenerated) then
    Exit;

  ClampedSpeed := EnsureRange(ATargetSpeedMps, FSpecs.MinTargetSpeedMps, FSpecs.MaxTargetSpeedMps);
  HeadingDeg := NormalizeAngle360(ArcTan2(AToPos.X - AFromPos.X, AToPos.Y - AFromPos.Y) * RAD_TO_DEG);

  // Sample every ~8 meters (capped at 48 samples for fast UI hover responsiveness)
  Steps := EnsureRange(Ceil(ADistM / 8.0), 1, 48);
  StepLen := ADistM / Steps;
  CurPos := AFromPos;
  H0 := ATerrain.GetElevation(CurPos.X, CurPos.Y);

  for I := 1 to Steps do
  begin
    T := Single(I) / Single(Steps);
    NextPos.X := AFromPos.X + (AToPos.X - AFromPos.X) * T;
    NextPos.Y := AFromPos.Y + (AToPos.Y - AFromPos.Y) * T;
    H1 := ATerrain.GetElevation(NextPos.X, NextPos.Y);

    SlopeDeg := ATerrain.GetSlopeDeg(NextPos.X, NextPos.Y);
    if SlopeDeg > AMaxSlopeDeg then
      AMaxSlopeDeg := SlopeDeg;

    PitchDeg := ArcTan((H1 - H0) / Max(0.5, StepLen)) * RAD_TO_DEG;
    Surface := ATerrain.GetSurface(NextPos.X, NextPos.Y);

    // Estimate slip without transient hazard bonus
    SlipPct := EnsureRange(ComputeSlipPct(Surface, SlopeDeg, PitchDeg, AIntegrityPct) - FHazardSlipBonus, 0.0, 95.0);
    EffSpeed := Max(0.01, ClampedSpeed * (1.0 - SlipPct * 0.01));
    SegTime := StepLen / EffSpeed;

    MotorW := ComputeMotorPowerW(ClampedSpeed, Surface, PitchDeg, AIntegrityPct) + FSpecs.AvionicsBaseLoadW;
    AEstTimeSec := AEstTimeSec + SegTime;
    AEstEnergyWh := AEstEnergyWh + (MotorW * SegTime) / 3600.0;

    CurPos := NextPos;
    H0 := H1;
  end;

  // Silence unused hint on HeadingDeg if extended for solar-facing estimation later
  if HeadingDeg < -999.0 then
    AEstEnergyWh := AEstEnergyWh;
end;

end.

