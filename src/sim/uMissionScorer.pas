unit uMissionScorer;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Math,
  uAppConsts,
  uAppTypes;

type
  { Deterministic mission evaluator tracking operational discipline and computing
    the 0..1000 score breakdown, medal rank, and Research Point payout.
    Zero heap allocation during simulation ticks for Win32 efficiency. }
  TMissionScorer = class
  private
    FMaxSols: Double;
    FInitBatteryMaxWh: Double;

    FTrackedTimeSec: Double;
    FBatAbove20Sec: Double;

    FHighSlipIncidents: Integer;
    FTempBreachIncidents: Integer;
    FEmergencyHaltCount: Integer;

    function ComputeRank(ATotalScore: Integer; AOutcome: TMissionOutcome): TMissionRank; inline;
  public
    constructor Create;

    { Resets all mission scoring accumulators for a new scenario run. }
    procedure Reset(const ASpecs: TRoverSpecs; const AScenario: TScenarioConfig);

    { Restores persisted scoring accumulators when loading a save slot. }
    procedure RestoreMetrics(ATrackedTimeSec, ABatAbove20Sec: Double;
      AHighSlipCount, ATempBreachCount, AEmergencyHaltCount: Integer);

    { Samples battery discipline (> 20% SoC) on every fixed simulation timestep. }
    procedure StepTrack(const ARover: TRoverTelemetry; ADtSec: Single); inline;

    { Incident recorders called on edge-triggered events from simulation models. }
    procedure RecordHighSlipIncident; inline;
    procedure RecordTempBreachIncident; inline;
    procedure RecordEmergencyHalt; inline;

    { Computes complete live or final 0..1000 mission score breakdown and rank. }
    procedure Evaluate(const ARover: TRoverTelemetry; const AEnv: TEnvTelemetry;
      const ASites: array of TScienceSite; ASiteCount: Integer;
      AOutcome: TMissionOutcome; out AScore: TMissionScoreBreakdown);

    { Calculates persistent Research Points earned for subsystem upgrades.
      Victory awards full uploaded science + rank bonus; failure retains partial uploaded yield. }
    function ComputeResearchPoints(const AScore: TMissionScoreBreakdown;
      const ASites: array of TScienceSite; ASiteCount: Integer;
      AOutcome: TMissionOutcome): Integer;

    property TrackedTimeSec: Double read FTrackedTimeSec;
    property BatAbove20Sec: Double read FBatAbove20Sec;
    property HighSlipIncidents: Integer read FHighSlipIncidents;
    property TempBreachIncidents: Integer read FTempBreachIncidents;
    property EmergencyHaltCount: Integer read FEmergencyHaltCount;
  end;

implementation

const
  BATTERY_HEALTH_LOSS_SPAN = 0.25; // 25% permanent max-capacity loss drops battery health score to 0
  FAST_SOL_TARGET_FRAC     = 0.35; // Finishing <= 35% of max sols earns full time efficiency points

{ TMissionScorer }

constructor TMissionScorer.Create;
begin
  inherited Create;
  FMaxSols := 5.0;
  FInitBatteryMaxWh := BATTERY_DEFAULT_CAP_WH;
  FTrackedTimeSec := 0.0;
  FBatAbove20Sec := 0.0;
  FHighSlipIncidents := 0;
  FTempBreachIncidents := 0;
  FEmergencyHaltCount := 0;
end;

procedure TMissionScorer.Reset(const ASpecs: TRoverSpecs;
  const AScenario: TScenarioConfig);
begin
  FMaxSols := Max(1.0, Double(AScenario.MaxSols));
  FInitBatteryMaxWh := Max(100.0, Double(ASpecs.BatteryCapacityWh));
  FTrackedTimeSec := 0.0;
  FBatAbove20Sec := 0.0;
  FHighSlipIncidents := 0;
  FTempBreachIncidents := 0;
  FEmergencyHaltCount := 0;
end;

procedure TMissionScorer.RestoreMetrics(ATrackedTimeSec, ABatAbove20Sec: Double;
  AHighSlipCount, ATempBreachCount, AEmergencyHaltCount: Integer);
begin
  FTrackedTimeSec := Max(0.0, ATrackedTimeSec);
  FBatAbove20Sec := EnsureRange(ABatAbove20Sec, 0.0, FTrackedTimeSec);
  FHighSlipIncidents := Max(0, AHighSlipCount);
  FTempBreachIncidents := Max(0, ATempBreachCount);
  FEmergencyHaltCount := Max(0, AEmergencyHaltCount);
end;

procedure TMissionScorer.StepTrack(const ARover: TRoverTelemetry; ADtSec: Single); inline;
var
  BatPct: Double;
begin
  if ADtSec <= 0.0 then
    Exit;

  FTrackedTimeSec := FTrackedTimeSec + Double(ADtSec);
  if ARover.BatteryMaxCapWh > 1.0 then
    BatPct := (ARover.BatteryWh / ARover.BatteryMaxCapWh) * 100.0
  else
    BatPct := 0.0;

  if BatPct >= SCORE_BAT_DISCIPLINE_PCT then
    FBatAbove20Sec := FBatAbove20Sec + Double(ADtSec);
end;

procedure TMissionScorer.RecordHighSlipIncident; inline;
begin
  Inc(FHighSlipIncidents);
end;

procedure TMissionScorer.RecordTempBreachIncident; inline;
begin
  Inc(FTempBreachIncidents);
end;

procedure TMissionScorer.RecordEmergencyHalt; inline;
begin
  Inc(FEmergencyHaltCount);
end;

function TMissionScorer.ComputeRank(ATotalScore: Integer;
  AOutcome: TMissionOutcome): TMissionRank; inline;
begin
  if AOutcome in [moFailThermal, moFailRollover, moFailStructural,
                  moFailImmobilized, moFailTimeout] then
  begin
    Result := mrUnranked;
    Exit;
  end;

  if ATotalScore >= RANK_PERFECT_MIN then
    Result := mrPerfectDirective
  else if ATotalScore >= RANK_GOLD_MIN then
    Result := mrGold
  else if ATotalScore >= RANK_SILVER_MIN then
    Result := mrSilver
  else if ATotalScore >= RANK_BRONZE_MIN then
    Result := mrBronze
  else
    Result := mrUnranked;
end;

procedure TMissionScorer.Evaluate(const ARover: TRoverTelemetry;
  const AEnv: TEnvTelemetry; const ASites: array of TScienceSite;
  ASiteCount: Integer; AOutcome: TMissionOutcome;
  out AScore: TMissionScoreBreakdown);
var
  I, Limit: Integer;
  MaxSitePts, EarnedSitePts: Double;
  ElapsedSols, SolFrac, TimeEff: Double;
  DisciplineRatio, CurrentBatRatio, EnergyBlend: Double;
  ChassisRatio, CapLossFrac, BatHealthRatio: Double;
  TotalPenalty: Integer;
begin
  FillChar(AScore, SizeOf(TMissionScoreBreakdown), 0);

  // 1. Science Completion & Uplink Score (0..400, 40% weight)
  Limit := ASiteCount;
  if Limit > Length(ASites) then
    Limit := Length(ASites);

  MaxSitePts := 0.0;
  EarnedSitePts := 0.0;
  for I := 0 to Limit - 1 do
  begin
    MaxSitePts := MaxSitePts + Max(0, ASites[I].SciencePoints);
    if ASites[I].IsUploaded then
      EarnedSitePts := EarnedSitePts + Max(0, ASites[I].SciencePoints)
    else if ASites[I].IsCollected then
      EarnedSitePts := EarnedSitePts + (Max(0, ASites[I].SciencePoints) * SCORE_UNUPLOADED_MULT);
  end;

  if MaxSitePts > 0.0 then
    AScore.ScienceScore := EnsureRange(
      Round((EarnedSitePts / MaxSitePts) * SCORE_MAX_SCIENCE),
      0, SCORE_MAX_SCIENCE
    )
  else
    AScore.ScienceScore := 0;

  // 2. Time & Energy Efficiency (0..250 = 150 Time + 100 Energy, 25% weight)
  if AOutcome in [moFailThermal, moFailRollover, moFailStructural,
                  moFailImmobilized, moFailTimeout] then
    AScore.TimeScore := 0
  else
  begin
    ElapsedSols := Max(0.0, AEnv.TotalSimSec / SOL_DURATION_SECONDS);
    SolFrac := EnsureRange(ElapsedSols / FMaxSols, 0.0, 1.0);
    if SolFrac <= FAST_SOL_TARGET_FRAC then
      TimeEff := 1.0
    else
      TimeEff := EnsureRange(
        1.0 - ((SolFrac - FAST_SOL_TARGET_FRAC) / (1.0 - FAST_SOL_TARGET_FRAC)) * 0.75,
        0.25, 1.0
      );
    AScore.TimeScore := EnsureRange(Round(TimeEff * SCORE_MAX_TIME_SUB), 0, SCORE_MAX_TIME_SUB);
  end;

  if ARover.BatteryMaxCapWh > 1.0 then
    CurrentBatRatio := EnsureRange(ARover.BatteryWh / ARover.BatteryMaxCapWh, 0.0, 1.0)
  else
    CurrentBatRatio := 0.0;

  if FTrackedTimeSec > 0.001 then
    DisciplineRatio := EnsureRange(FBatAbove20Sec / FTrackedTimeSec, 0.0, 1.0)
  else if (CurrentBatRatio * 100.0) >= SCORE_BAT_DISCIPLINE_PCT then
    DisciplineRatio := 1.0
  else
    DisciplineRatio := 0.0;

  AScore.AvgBatteryAbove20Ratio := Single(DisciplineRatio);
  EnergyBlend := (0.75 * DisciplineRatio) + (0.25 * CurrentBatRatio);
  AScore.EnergyScore := EnsureRange(Round(EnergyBlend * SCORE_MAX_ENERGY_SUB), 0, SCORE_MAX_ENERGY_SUB);

  // 3. Hardware Preservation (0..200 = 120 Chassis + 80 Battery Chemical Health, 20% weight)
  ChassisRatio := EnsureRange(Double(ARover.ChassisIntegrityPct) * 0.01, 0.0, 1.0);
  AScore.ChassisScore := EnsureRange(Round(ChassisRatio * SCORE_MAX_CHASSIS_SUB), 0, SCORE_MAX_CHASSIS_SUB);

  CapLossFrac := Max(0.0, 1.0 - (ARover.BatteryMaxCapWh / Max(100.0, FInitBatteryMaxWh)));
  BatHealthRatio := EnsureRange(1.0 - (CapLossFrac / BATTERY_HEALTH_LOSS_SPAN), 0.0, 1.0);
  AScore.BatteryHealthScore := EnsureRange(Round(BatHealthRatio * SCORE_MAX_BAT_SUB), 0, SCORE_MAX_BAT_SUB);

  // 4. Navigation & Operational Risk Discipline (0..150, 15% weight)
  AScore.HighSlipIncidents := FHighSlipIncidents;
  AScore.TempBreachIncidents := FTempBreachIncidents;
  AScore.EmergencyHaltCount := FEmergencyHaltCount;

  TotalPenalty := (FHighSlipIncidents * PENALTY_HIGH_SLIP) +
                  (FTempBreachIncidents * PENALTY_TEMP_BREACH) +
                  (FEmergencyHaltCount * PENALTY_EMERGENCY_HALT);
  AScore.NavRiskScore := EnsureRange(SCORE_MAX_NAV_RISK - TotalPenalty, 0, SCORE_MAX_NAV_RISK);

  // 5. Aggregate Total & Medal Rank
  AScore.TotalScore := EnsureRange(
    AScore.ScienceScore + AScore.TimeScore + AScore.EnergyScore +
    AScore.ChassisScore + AScore.BatteryHealthScore + AScore.NavRiskScore,
    0, SCORE_MAX_TOTAL
  );
  AScore.Rank := ComputeRank(AScore.TotalScore, AOutcome);
end;

function TMissionScorer.ComputeResearchPoints(const AScore: TMissionScoreBreakdown;
  const ASites: array of TScienceSite; ASiteCount: Integer;
  AOutcome: TMissionOutcome): Integer;
var
  I, Limit, UploadedSciPts, RankBonus: Integer;
begin
  Limit := ASiteCount;
  if Limit > Length(ASites) then
    Limit := Length(ASites);

  UploadedSciPts := 0;
  for I := 0 to Limit - 1 do
    if ASites[I].IsUploaded then
      Inc(UploadedSciPts, Max(0, ASites[I].SciencePoints));

  if AOutcome = moVictory then
  begin
    case AScore.Rank of
      mrPerfectDirective: RankBonus := 100;
      mrGold:             RankBonus := 65;
      mrSilver:           RankBonus := 35;
      mrBronze:           RankBonus := 15;
    else
      RankBonus := 0;
    end;
    Result := Round(UploadedSciPts * 0.45) + RankBonus;
  end
  else
  begin
    // Salvaged research credit for data already uploaded before mission loss
    Result := Round(UploadedSciPts * 0.20);
  end;

  if Result < 0 then
    Result := 0;
end;

end.
