unit uDatabaseManager;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  DB,
  SQLDB,
  SQLite3Conn,
  sqlite3dyn,
  uAppConsts,
  uAppTypes,
  uConfigManager;

type
  TMissionRecordArray  = array of TMissionRecord;
  TSaveSlotHeaderArray = array of TSaveSlotHeader;
  TLogEntryArray       = array of TLogEntry;

  { Thread-safe (Main-Thread owned) SQLite 3 persistence layer optimized for Win32.
    Uses explicit bin\sqlite3.dll loading, WAL journaling, unidirectional forward-only
    queries to minimize heap footprint, and transactional batch writes. }
  TDatabaseManager = class
  private
    FConn: TSQLite3Connection;
    FTrans: TSQLTransaction;
    FQuery: TSQLQuery;
    FDbPath: string;
    FLibLoaded: Boolean;
    FIsOpen: Boolean;
    FLastError: string;

    procedure SetError(const AMsg: string); inline;
    procedure SafeRollback;
    procedure CopyFileRaw(const ASrcFile, ADstFile: string);
    procedure ApplyConnectionPragmas;
    function ExecuteSqlScript(const ASqlScript: string): Boolean;
    function EnsureSchema(const ASchemaSqlPath: string): Boolean;
    function GetFallbackSchemaSql: string;
    function StrToLogSeverity(const S: string): TLogSeverity;
  public
    constructor Create;
    destructor Destroy; override;

    { Loads bin\sqlite3.dll (Win32), prepares the UAC-safe writable database in
      %LOCALAPPDATA%, opens the SQLite connection, applies PRAGMAs, and verifies schema. }
    function Initialize(AConfig: TConfigManager): Boolean;
    { Cleanly closes queries, commits pending state, and closes the database connection. }
    procedure Close;

    // --- Director Profile & Campaign Progression ---
    function LoadDirectorProfile(out AProfile: TDirectorProfile): Boolean;
    function SaveDirectorProfile(const AProfile: TDirectorProfile): Boolean;
    function AddResearchPoints(APoints: Integer; ASolsOperated: Double;
      ASamplesUploaded: Integer): Boolean;

    // --- Rover Subsystem Upgrades ---
    function LoadUpgrades(var AUpgrades: array of TUpgradeItem; out ACount: Integer): Boolean;
    function UnlockUpgrade(const AUpgradeId: string; out ARemainingPts: Integer): Boolean;

    // --- Sector Mission Records ---
    function LoadMissionRecords(out ARecords: TMissionRecordArray): Boolean;
    function IncrementMissionAttempt(const AScenarioId: string): Boolean;
    function RecordMissionResult(const AScenarioId: string; ASectorIndex: Integer;
      AVictory: Boolean; const AScore: TMissionScoreBreakdown; ASolsTaken: Double): Boolean;

    // --- Mission Save Slots ---
    function ListSaveSlots(out ASlots: TSaveSlotHeaderArray;
      const AScenarioId: string = ''): Boolean;
    function SaveGameSlot(const AHeader: TSaveSlotHeader; const ASimStateJson: string;
      out ASlotId: Integer): Boolean;
    function LoadGameSlot(ASlotId: Integer; out AHeader: TSaveSlotHeader;
      out ASimStateJson: string): Boolean;
    function DeleteSaveSlot(ASlotId: Integer): Boolean;

    // --- Tactical Event Logs ---
    function SaveMissionLogs(ASlotId: Integer; const ALogs: array of TLogEntry;
      ACount: Integer): Boolean;
    function LoadMissionLogs(ASlotId: Integer; AMaxRows: Integer;
      out ALogs: TLogEntryArray): Boolean;

    property IsOpen: Boolean read FIsOpen;
    property DatabasePath: string read FDbPath;
    property LastError: string read FLastError;
  end;

implementation

uses
  StrUtils;

{ TDatabaseManager }

constructor TDatabaseManager.Create;
begin
  inherited Create;
  FConn := TSQLite3Connection.Create(nil);
  FTrans := TSQLTransaction.Create(nil);
  FQuery := TSQLQuery.Create(nil);

  FConn.Transaction := FTrans;
  FTrans.DataBase := FConn;
  FQuery.DataBase := FConn;
  FQuery.Transaction := FTrans;
  // Unidirectional mode avoids buffering entire result sets in Win32 memory
  FQuery.UniDirectional := True;

  FLibLoaded := False;
  FIsOpen := False;
  FLastError := '';
end;

destructor TDatabaseManager.Destroy;
begin
  Close;
  FQuery.Free;
  FTrans.Free;
  FConn.Free;
  if FLibLoaded then
  begin
    ReleaseSQLite;
    FLibLoaded := False;
  end;
  inherited Destroy;
end;

procedure TDatabaseManager.SetError(const AMsg: string); inline;
begin
  FLastError := AMsg;
end;

procedure TDatabaseManager.SafeRollback;
begin
  try
    if FQuery.Active then
      FQuery.Close;
    if FTrans.Active then
      FTrans.Rollback;
  except
    // Ignore secondary rollback errors
  end;
end;

procedure TDatabaseManager.CopyFileRaw(const ASrcFile, ADstFile: string);
var
  Src, Dst: TFileStream;
  Buf: array[0..32767] of Byte;
  BytesRead: LongInt;
begin
  if not FileExists(ASrcFile) then
    Exit;

  Src := TFileStream.Create(ASrcFile, fmOpenRead or fmShareDenyWrite);
  try
    Dst := TFileStream.Create(ADstFile, fmCreate);
    try
      repeat
        BytesRead := Src.Read(Buf[0], SizeOf(Buf));
        if BytesRead > 0 then
          Dst.WriteBuffer(Buf[0], BytesRead);
      until BytesRead <= 0;
    finally
      Dst.Free;
    end;
  finally
    Src.Free;
  end;
end;

procedure TDatabaseManager.ApplyConnectionPragmas;
begin
  // stoUseImplicit lets PRAGMAs execute outside an explicit SQLite BEGIN transaction
  FTrans.Options := [stoUseImplicit];
  try
    FConn.ExecuteDirect('PRAGMA foreign_keys = ON');
    FConn.ExecuteDirect('PRAGMA journal_mode = WAL');
    FConn.ExecuteDirect('PRAGMA synchronous = NORMAL');
    FConn.ExecuteDirect('PRAGMA temp_store = MEMORY');
    FConn.ExecuteDirect('PRAGMA busy_timeout = 3000');
    if FTrans.Active then
      FTrans.Commit;
  finally
    FTrans.Options := [];
  end;
end;

function TDatabaseManager.ExecuteSqlScript(const ASqlScript: string): Boolean;
var
  I, Len, TriggerDepth: Integer;
  InSingleQuote, InLineComment: Boolean;
  CurStmt, UpperStmt: string;
  Ch, NextCh: Char;

  procedure FlushStatement;
  var
    Trimmed, UpperHead: string;
  begin
    Trimmed := Trim(CurStmt);
    CurStmt := '';
    if Trimmed = '' then
      Exit;

    UpperHead := UpperCase(Trimmed);
    // Skip transaction/pragma directives handled explicitly by the connection lifecycle
    if AnsiStartsStr('PRAGMA ', UpperHead) or
       (UpperHead = 'BEGIN TRANSACTION') or
       (UpperHead = 'BEGIN') or
       (UpperHead = 'COMMIT') then
      Exit;

    FConn.ExecuteDirect(Trimmed);
  end;

begin
  Result := False;
  Len := Length(ASqlScript);
  if Len = 0 then
  begin
    Result := True;
    Exit;
  end;

  CurStmt := '';
  InSingleQuote := False;
  InLineComment := False;
  TriggerDepth := 0;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    I := 1;
    while I <= Len do
    begin
      Ch := ASqlScript[I];
      if I < Len then
        NextCh := ASqlScript[I + 1]
      else
        NextCh := #0;

      // Skip SQL single-line comments (-- ...)
      if InLineComment then
      begin
        if (Ch = #10) or (Ch = #13) then
        begin
          InLineComment := False;
          CurStmt := CurStmt + ' ';
        end;
        Inc(I);
        Continue;
      end;

      if (not InSingleQuote) and (Ch = '-') and (NextCh = '-') then
      begin
        InLineComment := True;
        Inc(I, 2);
        Continue;
      end;

      // Track SQL string literals ('...') including escaped quotes ('')
      if Ch = '''' then
      begin
        CurStmt := CurStmt + Ch;
        if InSingleQuote and (NextCh = '''') then
        begin
          CurStmt := CurStmt + NextCh;
          Inc(I, 2);
          Continue;
        end;
        InSingleQuote := not InSingleQuote;
        Inc(I);
        Continue;
      end;

      // Handle statement terminator ';' outside strings and trigger bodies
      if (not InSingleQuote) and (Ch = ';') then
      begin
        UpperStmt := UpperCase(CurStmt);
        if (TriggerDepth = 0) and (Pos('CREATE TRIGGER', UpperStmt) > 0) and
           (Pos('BEGIN', UpperStmt) > 0) and (not AnsiEndsStr('END', TrimRight(UpperStmt))) then
        begin
          TriggerDepth := 1;
          CurStmt := CurStmt + Ch;
          Inc(I);
          Continue;
        end;

        if TriggerDepth > 0 then
        begin
          if AnsiEndsStr('END', TrimRight(UpperStmt)) then
          begin
            TriggerDepth := 0;
            FlushStatement;
          end
          else
            CurStmt := CurStmt + Ch;
        end
        else
          FlushStatement;

        Inc(I);
        Continue;
      end;

      CurStmt := CurStmt + Ch;
      Inc(I);
    end;

    FlushStatement;
    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('SQL schema execution failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.EnsureSchema(const ASchemaSqlPath: string): Boolean;
var
  SL: TStringList;
  SqlText: string;
begin
  if FileExists(ASchemaSqlPath) then
  begin
    SL := TStringList.Create;
    try
      SL.LoadFromFile(ASchemaSqlPath);
      SqlText := SL.Text;
    finally
      SL.Free;
    end;
  end
  else
    SqlText := GetFallbackSchemaSql;

  Result := ExecuteSqlScript(SqlText);
end;

function TDatabaseManager.GetFallbackSchemaSql: string;
begin
  Result :=
    'CREATE TABLE IF NOT EXISTS director_profile (' +
    '  profile_id INTEGER PRIMARY KEY CHECK (profile_id = 1),' +
    '  director_callsign TEXT NOT NULL DEFAULT ''DIRECTOR-01'',' +
    '  available_research_pts INTEGER NOT NULL DEFAULT 0,' +
    '  lifetime_research_pts INTEGER NOT NULL DEFAULT 0,' +
    '  lifetime_sols_operated REAL NOT NULL DEFAULT 0.0,' +
    '  lifetime_samples_uploaded INTEGER NOT NULL DEFAULT 0,' +
    '  last_scenario_id TEXT NOT NULL DEFAULT ''SCEN_01_CRATER_BASIN'',' +
    '  updated_at TEXT NOT NULL DEFAULT (datetime(''now''))' +
    ');' + LineEnding +
    'CREATE TABLE IF NOT EXISTS rover_upgrades (' +
    '  upgrade_id TEXT PRIMARY KEY,' +
    '  display_name TEXT NOT NULL,' +
    '  research_cost INTEGER NOT NULL,' +
    '  effect_key TEXT NOT NULL,' +
    '  effect_value REAL NOT NULL,' +
    '  is_unlocked INTEGER NOT NULL DEFAULT 0,' +
    '  unlocked_at TEXT' +
    ');' + LineEnding +
    'CREATE TABLE IF NOT EXISTS mission_records (' +
    '  scenario_id TEXT PRIMARY KEY,' +
    '  sector_index INTEGER NOT NULL,' +
    '  is_unlocked INTEGER NOT NULL DEFAULT 0,' +
    '  attempts_count INTEGER NOT NULL DEFAULT 0,' +
    '  completions_count INTEGER NOT NULL DEFAULT 0,' +
    '  best_total_score INTEGER NOT NULL DEFAULT 0,' +
    '  best_science_score INTEGER NOT NULL DEFAULT 0,' +
    '  best_energy_score INTEGER NOT NULL DEFAULT 0,' +
    '  best_hardware_score INTEGER NOT NULL DEFAULT 0,' +
    '  best_nav_score INTEGER NOT NULL DEFAULT 0,' +
    '  best_rank TEXT NOT NULL DEFAULT ''UNRANKED'',' +
    '  fastest_sols REAL,' +
    '  last_played_at TEXT' +
    ');' + LineEnding +
    'CREATE TABLE IF NOT EXISTS save_slots (' +
    '  slot_id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  slot_name TEXT NOT NULL,' +
    '  scenario_id TEXT NOT NULL,' +
    '  is_autosave INTEGER NOT NULL DEFAULT 0,' +
    '  current_sol INTEGER NOT NULL DEFAULT 1,' +
    '  current_hour REAL NOT NULL DEFAULT 6.0,' +
    '  battery_wh REAL NOT NULL DEFAULT 1200.0,' +
    '  core_temp_c REAL NOT NULL DEFAULT 18.0,' +
    '  chassis_integrity_pct REAL NOT NULL DEFAULT 100.0,' +
    '  primary_progress_pct REAL NOT NULL DEFAULT 0.0,' +
    '  sim_state_json TEXT NOT NULL,' +
    '  created_at TEXT NOT NULL DEFAULT (datetime(''now'')),' +
    '  updated_at TEXT NOT NULL DEFAULT (datetime(''now''))' +
    ');' + LineEnding +
    'CREATE TABLE IF NOT EXISTS mission_logs (' +
    '  log_id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  slot_id INTEGER NOT NULL,' +
    '  sol INTEGER NOT NULL,' +
    '  mission_hour REAL NOT NULL,' +
    '  severity TEXT NOT NULL DEFAULT ''INFO'',' +
    '  message TEXT NOT NULL,' +
    '  FOREIGN KEY (slot_id) REFERENCES save_slots(slot_id) ON DELETE CASCADE' +
    ');' + LineEnding +
    'INSERT OR IGNORE INTO director_profile (profile_id) VALUES (1);' + LineEnding +
    'INSERT OR IGNORE INTO rover_upgrades (upgrade_id, display_name, research_cost, effect_key, effect_value, is_unlocked) VALUES' +
    '  (''UPG_BATTERY_1500'', ''High-Density Lithium-Sulfur Pack'', 120, ''battery_capacity_wh'', 1500.0, 0),' +
    '  (''UPG_DEEP_GRIP_TIRES'', ''Deep-Grouser Titanium Mesh Wheels'', 100, ''sand_slip_reduction_pct'', 15.0, 0),' +
    '  (''UPG_RHU_HEATER'', ''Radioisotope Heater Units (RHU)'', 150, ''passive_thermal_w'', 10.0, 0),' +
    '  (''UPG_DATA_COMPRESSOR'', ''Lossless Telemetry Compressor'', 110, ''max_uplink_mb_per_min'', 3.5, 0),' +
    '  (''UPG_LONGRANGE_LIDAR'', ''Extended-Range Hazard LiDAR'', 130, ''lidar_detection_range_m'', 45.0, 0);' + LineEnding +
    'INSERT OR IGNORE INTO mission_records (scenario_id, sector_index, is_unlocked) VALUES' +
    '  (''SCEN_01_CRATER_BASIN'', 1, 1),' +
    '  (''SCEN_02_LOOSE_SAND'', 2, 0),' +
    '  (''SCEN_03_LONG_SHADOW'', 3, 0),' +
    '  (''SCEN_04_DUST_RIDGE'', 4, 0),' +
    '  (''SCEN_05_POLAR_RIM'', 5, 0);';
end;

function TDatabaseManager.StrToLogSeverity(const S: string): TLogSeverity;
var
  U: string;
begin
  U := UpperCase(Trim(S));
  if U = 'WARN' then
    Result := lsWarn
  else if U = 'CRIT' then
    Result := lsCrit
  else if U = 'SCI' then
    Result := lsSci
  else
    Result := lsInfo;
end;

function TDatabaseManager.Initialize(AConfig: TConfigManager): Boolean;
var
  DllPath, BundledDbPath, LocalAssetDb, TargetDir: string;
begin
  Result := False;
  Close;
  FLastError := '';

  if AConfig = nil then
  begin
    SetError('ConfigManager reference is nil.');
    Exit;
  end;

  try
    // Load the local 32-bit sqlite3.dll explicitly to avoid Win32/Win64 DLL mismatch
    DllPath := AConfig.ResolveAppPath(DLL_SQLITE);
    if not FLibLoaded then
    begin
      if FileExists(DllPath) then
        InitialiseSQLite(UnicodeString(DllPath))
      else
        InitialiseSQLite;
      FLibLoaded := True;
    end;

    // 1. Cek langsung database di folder proyek (assets/data atau asset/data)
    BundledDbPath := AConfig.GetBundledDatabasePath;
    LocalAssetDb := AConfig.ResolveAppPath('asset' + PathDelim + 'data' + PathDelim + 'regolith_ops.db');

    if FileExists(BundledDbPath) then
      FDbPath := BundledDbPath
    else if FileExists(LocalAssetDb) then
      FDbPath := LocalAssetDb
    else
    begin
      // 2. Fallback ke %LOCALAPPDATA% jika database lokal tidak ditemukan
      FDbPath := AConfig.GetWritableDatabasePath;
      TargetDir := ExtractFilePath(FDbPath);
      if (TargetDir <> '') and (not DirectoryExists(TargetDir)) then
        ForceDirectories(TargetDir);
    end;

    FConn.DatabaseName := FDbPath;
    FConn.CharSet := 'UTF8';
    FConn.Open;

    ApplyConnectionPragmas;

    if not EnsureSchema(AConfig.GetSchemaSqlPath) then
    begin
      Close;
      Exit;
    end;

    FIsOpen := True;
    Result := True;
  except
    on E: Exception do
    begin
      SetError('Database initialization failed: ' + E.Message);
      Close;
    end;
  end;
end;
{
function TDatabaseManager.Initialize(AConfig: TConfigManager): Boolean;
var
  DllPath, BundledDbPath, TargetDir: string;
begin
  Result := False;
  Close;
  FLastError := '';

  if AConfig = nil then
  begin
    SetError('ConfigManager reference is nil.');
    Exit;
  end;

  try
    // Load the local 32-bit sqlite3.dll explicitly to avoid Win32/Win64 DLL mismatch
    DllPath := AConfig.ResolveAppPath(DLL_SQLITE);
    if not FLibLoaded then
    begin
      if FileExists(DllPath) then
        InitialiseSQLite(UnicodeString(DllPath))
      else
        InitialiseSQLite;
      FLibLoaded := True;
    end;

    // Use UAC-safe %LOCALAPPDATA% path; seed from bundled template if not yet created
    FDbPath := AConfig.GetWritableDatabasePath;
    TargetDir := ExtractFilePath(FDbPath);
    if (TargetDir <> '') and (not DirectoryExists(TargetDir)) then
      ForceDirectories(TargetDir);

    if not FileExists(FDbPath) then
    begin
      BundledDbPath := AConfig.GetBundledDatabasePath;
      if FileExists(BundledDbPath) then
        CopyFileRaw(BundledDbPath, FDbPath);
    end;

    FConn.DatabaseName := FDbPath;
    FConn.CharSet := 'UTF8';
    FConn.Open;

    ApplyConnectionPragmas;

    if not EnsureSchema(AConfig.GetSchemaSqlPath) then
    begin
      Close;
      Exit;
    end;

    FIsOpen := True;
    Result := True;
  except
    on E: Exception do
    begin
      SetError('Database initialization failed: ' + E.Message);
      Close;
    end;
  end;
end;

}
procedure TDatabaseManager.Close;
begin
  try
    if FQuery.Active then
      FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;
    if FConn.Connected then
      FConn.Close;
  except
    // Suppress teardown errors on shutdown
  end;
  FIsOpen := False;
end;

function TDatabaseManager.LoadDirectorProfile(out AProfile: TDirectorProfile): Boolean;
begin
  Result := False;
  FillChar(AProfile, SizeOf(TDirectorProfile), 0);
  AProfile.DirectorCallsign := 'DIRECTOR-01';
  AProfile.LastScenarioId := 'SCEN_01_CRATER_BASIN';

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT director_callsign, available_research_pts, lifetime_research_pts, ' +
      '       lifetime_sols_operated, lifetime_samples_uploaded, last_scenario_id ' +
      'FROM director_profile WHERE profile_id = 1';
    FQuery.Open;
    if not FQuery.EOF then
    begin
      AProfile.DirectorCallsign := FQuery.FieldByName('director_callsign').AsString;
      AProfile.AvailableResearchPts := FQuery.FieldByName('available_research_pts').AsInteger;
      AProfile.LifetimeResearchPts := FQuery.FieldByName('lifetime_research_pts').AsInteger;
      AProfile.LifetimeSolsOperated := FQuery.FieldByName('lifetime_sols_operated').AsFloat;
      AProfile.LifetimeSamplesUploaded := FQuery.FieldByName('lifetime_samples_uploaded').AsInteger;
      AProfile.LastScenarioId := FQuery.FieldByName('last_scenario_id').AsString;
      Result := True;
    end;
    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('LoadDirectorProfile failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.SaveDirectorProfile(const AProfile: TDirectorProfile): Boolean;
begin
  Result := False;
  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    FQuery.Close;
    FQuery.SQL.Text :=
      'UPDATE director_profile SET ' +
      '  director_callsign = :callsign, ' +
      '  available_research_pts = :avail, ' +
      '  lifetime_research_pts = :life_pts, ' +
      '  lifetime_sols_operated = :life_sols, ' +
      '  lifetime_samples_uploaded = :life_samples, ' +
      '  last_scenario_id = :last_scen, ' +
      '  updated_at = datetime(''now'') ' +
      'WHERE profile_id = 1';

    FQuery.ParamByName('callsign').AsString := AProfile.DirectorCallsign;
    FQuery.ParamByName('avail').AsInteger := AProfile.AvailableResearchPts;
    FQuery.ParamByName('life_pts').AsInteger := AProfile.LifetimeResearchPts;
    FQuery.ParamByName('life_sols').AsFloat := AProfile.LifetimeSolsOperated;
    FQuery.ParamByName('life_samples').AsInteger := AProfile.LifetimeSamplesUploaded;
    FQuery.ParamByName('last_scen').AsString := AProfile.LastScenarioId;
    FQuery.ExecSQL;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('SaveDirectorProfile failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.AddResearchPoints(APoints: Integer; ASolsOperated: Double;
  ASamplesUploaded: Integer): Boolean;
begin
  Result := False;
  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  if APoints < 0 then
    APoints := 0;
  if ASolsOperated < 0.0 then
    ASolsOperated := 0.0;
  if ASamplesUploaded < 0 then
    ASamplesUploaded := 0;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    FQuery.Close;
    FQuery.SQL.Text :=
      'UPDATE director_profile SET ' +
      '  available_research_pts = available_research_pts + :pts, ' +
      '  lifetime_research_pts = lifetime_research_pts + :pts, ' +
      '  lifetime_sols_operated = lifetime_sols_operated + :sols, ' +
      '  lifetime_samples_uploaded = lifetime_samples_uploaded + :samples, ' +
      '  updated_at = datetime(''now'') ' +
      'WHERE profile_id = 1';

    FQuery.ParamByName('pts').AsInteger := APoints;
    FQuery.ParamByName('sols').AsFloat := ASolsOperated;
    FQuery.ParamByName('samples').AsInteger := ASamplesUploaded;
    FQuery.ExecSQL;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('AddResearchPoints failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.LoadUpgrades(var AUpgrades: array of TUpgradeItem;
  out ACount: Integer): Boolean;
var
  Idx, Cap: Integer;
begin
  Result := False;
  ACount := 0;
  Cap := Length(AUpgrades);
  if (not FIsOpen) or (Cap <= 0) then
  begin
    SetError('Database is not open or output buffer empty.');
    Exit;
  end;

  try
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT upgrade_id, display_name, research_cost, effect_key, effect_value, is_unlocked ' +
      'FROM rover_upgrades ORDER BY research_cost ASC, upgrade_id ASC';
    FQuery.Open;

    Idx := 0;
    while (not FQuery.EOF) and (Idx < Cap) do
    begin
      FillChar(AUpgrades[Idx], SizeOf(TUpgradeItem), 0);
      AUpgrades[Idx].Id := FQuery.FieldByName('upgrade_id').AsString;
      AUpgrades[Idx].DisplayName := FQuery.FieldByName('display_name').AsString;
      AUpgrades[Idx].ResearchCost := FQuery.FieldByName('research_cost').AsInteger;
      AUpgrades[Idx].EffectKey := FQuery.FieldByName('effect_key').AsString;
      AUpgrades[Idx].EffectValue := Single(FQuery.FieldByName('effect_value').AsFloat);
      AUpgrades[Idx].IsUnlocked := FQuery.FieldByName('is_unlocked').AsInteger <> 0;
      Inc(Idx);
      FQuery.Next;
    end;

    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;

    ACount := Idx;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('LoadUpgrades failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.UnlockUpgrade(const AUpgradeId: string;
  out ARemainingPts: Integer): Boolean;
var
  Cost, AvailPts: Integer;
  AlreadyUnlocked: Boolean;
begin
  Result := False;
  ARemainingPts := 0;

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    // 1. Fetch upgrade cost & current lock state
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT research_cost, is_unlocked FROM rover_upgrades WHERE upgrade_id = :id';
    FQuery.ParamByName('id').AsString := AUpgradeId;
    FQuery.Open;
    if FQuery.EOF then
    begin
      FQuery.Close;
      FTrans.Rollback;
      SetError('Upgrade ID not found: ' + AUpgradeId);
      Exit;
    end;
    Cost := FQuery.FieldByName('research_cost').AsInteger;
    AlreadyUnlocked := FQuery.FieldByName('is_unlocked').AsInteger <> 0;
    FQuery.Close;

    // 2. Fetch available research points
    FQuery.SQL.Text := 'SELECT available_research_pts FROM director_profile WHERE profile_id = 1';
    FQuery.Open;
    if FQuery.EOF then
      AvailPts := 0
    else
      AvailPts := FQuery.FieldByName('available_research_pts').AsInteger;
    FQuery.Close;

    ARemainingPts := AvailPts;
    if AlreadyUnlocked then
    begin
      FTrans.Commit;
      Result := True;
      Exit;
    end;

    if AvailPts < Cost then
    begin
      FTrans.Rollback;
      SetError('Insufficient research points.');
      Exit;
    end;

    // 3. Deduct points and unlock atomically
    ARemainingPts := AvailPts - Cost;
    FQuery.SQL.Text :=
      'UPDATE director_profile SET available_research_pts = :rem, updated_at = datetime(''now'') ' +
      'WHERE profile_id = 1';
    FQuery.ParamByName('rem').AsInteger := ARemainingPts;
    FQuery.ExecSQL;

    FQuery.SQL.Text :=
      'UPDATE rover_upgrades SET is_unlocked = 1, unlocked_at = datetime(''now'') ' +
      'WHERE upgrade_id = :id';
    FQuery.ParamByName('id').AsString := AUpgradeId;
    FQuery.ExecSQL;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('UnlockUpgrade failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.LoadMissionRecords(out ARecords: TMissionRecordArray): Boolean;
var
  Count: Integer;
  Rec: TMissionRecord;
begin
  Result := False;
  SetLength(ARecords, 0);

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT scenario_id, sector_index, is_unlocked, attempts_count, completions_count, ' +
      '       best_total_score, best_science_score, best_energy_score, ' +
      '       best_hardware_score, best_nav_score, best_rank, fastest_sols ' +
      'FROM mission_records ORDER BY sector_index ASC';
    FQuery.Open;

    Count := 0;
    while not FQuery.EOF do
    begin
      FillChar(Rec, SizeOf(TMissionRecord), 0);
      Rec.ScenarioId := FQuery.FieldByName('scenario_id').AsString;
      Rec.SectorIndex := FQuery.FieldByName('sector_index').AsInteger;
      Rec.IsUnlocked := FQuery.FieldByName('is_unlocked').AsInteger <> 0;
      Rec.AttemptsCount := FQuery.FieldByName('attempts_count').AsInteger;
      Rec.CompletionsCount := FQuery.FieldByName('completions_count').AsInteger;
      Rec.BestTotalScore := FQuery.FieldByName('best_total_score').AsInteger;
      Rec.BestScienceScore := FQuery.FieldByName('best_science_score').AsInteger;
      Rec.BestEnergyScore := FQuery.FieldByName('best_energy_score').AsInteger;
      Rec.BestHardwareScore := FQuery.FieldByName('best_hardware_score').AsInteger;
      Rec.BestNavScore := FQuery.FieldByName('best_nav_score').AsInteger;
      Rec.BestRank := StrToMissionRank(FQuery.FieldByName('best_rank').AsString);
      if not FQuery.FieldByName('fastest_sols').IsNull then
        Rec.FastestSols := FQuery.FieldByName('fastest_sols').AsFloat
      else
        Rec.FastestSols := 0.0;

      SetLength(ARecords, Count + 1);
      ARecords[Count] := Rec;
      Inc(Count);
      FQuery.Next;
    end;

    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;

    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('LoadMissionRecords failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.IncrementMissionAttempt(const AScenarioId: string): Boolean;
begin
  Result := False;
  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    FQuery.Close;
    FQuery.SQL.Text :=
      'UPDATE mission_records SET ' +
      '  attempts_count = attempts_count + 1, ' +
      '  last_played_at = datetime(''now'') ' +
      'WHERE scenario_id = :id';
    FQuery.ParamByName('id').AsString := AScenarioId;
    FQuery.ExecSQL;

    FQuery.SQL.Text :=
      'UPDATE director_profile SET last_scenario_id = :id, updated_at = datetime(''now'') ' +
      'WHERE profile_id = 1';
    FQuery.ParamByName('id').AsString := AScenarioId;
    FQuery.ExecSQL;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('IncrementMissionAttempt failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.RecordMissionResult(const AScenarioId: string;
  ASectorIndex: Integer; AVictory: Boolean; const AScore: TMissionScoreBreakdown;
  ASolsTaken: Double): Boolean;
var
  EnergyTotal, HardwareTotal, PrevBest: Integer;
  PrevFastest: Double;
  HasFastest: Boolean;
begin
  Result := False;
  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  EnergyTotal := AScore.TimeScore + AScore.EnergyScore;
  HardwareTotal := AScore.ChassisScore + AScore.BatteryHealthScore;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    // Fetch existing best score to decide whether to replace the breakdown/rank
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT best_total_score, fastest_sols FROM mission_records WHERE scenario_id = :id';
    FQuery.ParamByName('id').AsString := AScenarioId;
    FQuery.Open;

    PrevBest := -1;
    PrevFastest := 0.0;
    HasFastest := False;
    if not FQuery.EOF then
    begin
      PrevBest := FQuery.FieldByName('best_total_score').AsInteger;
      if not FQuery.FieldByName('fastest_sols').IsNull then
      begin
        PrevFastest := FQuery.FieldByName('fastest_sols').AsFloat;
        HasFastest := True;
      end;
    end;
    FQuery.Close;

    if AVictory then
    begin
      if (not HasFastest) or (ASolsTaken < PrevFastest) then
        PrevFastest := ASolsTaken;

      if AScore.TotalScore > PrevBest then
      begin
        FQuery.SQL.Text :=
          'UPDATE mission_records SET ' +
          '  completions_count = completions_count + 1, ' +
          '  best_total_score = :tot, ' +
          '  best_science_score = :sci, ' +
          '  best_energy_score = :eng, ' +
          '  best_hardware_score = :hw, ' +
          '  best_nav_score = :nav, ' +
          '  best_rank = :rank, ' +
          '  fastest_sols = :fast, ' +
          '  last_played_at = datetime(''now'') ' +
          'WHERE scenario_id = :id';
        FQuery.ParamByName('tot').AsInteger := AScore.TotalScore;
        FQuery.ParamByName('sci').AsInteger := AScore.ScienceScore;
        FQuery.ParamByName('eng').AsInteger := EnergyTotal;
        FQuery.ParamByName('hw').AsInteger := HardwareTotal;
        FQuery.ParamByName('nav').AsInteger := AScore.NavRiskScore;
        FQuery.ParamByName('rank').AsString := MissionRankToStr(AScore.Rank);
        FQuery.ParamByName('fast').AsFloat := PrevFastest;
        FQuery.ParamByName('id').AsString := AScenarioId;
        FQuery.ExecSQL;
      end
      else
      begin
        FQuery.SQL.Text :=
          'UPDATE mission_records SET ' +
          '  completions_count = completions_count + 1, ' +
          '  fastest_sols = :fast, ' +
          '  last_played_at = datetime(''now'') ' +
          'WHERE scenario_id = :id';
        FQuery.ParamByName('fast').AsFloat := PrevFastest;
        FQuery.ParamByName('id').AsString := AScenarioId;
        FQuery.ExecSQL;
      end;

      // Unlock the next sequential campaign sector upon mission victory
      FQuery.SQL.Text :=
        'UPDATE mission_records SET is_unlocked = 1 WHERE sector_index = :next_sec';
      FQuery.ParamByName('next_sec').AsInteger := ASectorIndex + 1;
      FQuery.ExecSQL;
    end
    else
    begin
      FQuery.SQL.Text :=
        'UPDATE mission_records SET last_played_at = datetime(''now'') WHERE scenario_id = :id';
      FQuery.ParamByName('id').AsString := AScenarioId;
      FQuery.ExecSQL;
    end;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('RecordMissionResult failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.ListSaveSlots(out ASlots: TSaveSlotHeaderArray;
  const AScenarioId: string): Boolean;
var
  Count: Integer;
  Item: TSaveSlotHeader;
begin
  Result := False;
  SetLength(ASlots, 0);

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    FQuery.Close;
    if AScenarioId <> '' then
    begin
      FQuery.SQL.Text :=
        'SELECT slot_id, slot_name, scenario_id, is_autosave, current_sol, current_hour, ' +
        '       battery_wh, core_temp_c, chassis_integrity_pct, primary_progress_pct, updated_at ' +
        'FROM save_slots WHERE scenario_id = :scen ORDER BY updated_at DESC, slot_id DESC';
      FQuery.ParamByName('scen').AsString := AScenarioId;
    end
    else
    begin
      FQuery.SQL.Text :=
        'SELECT slot_id, slot_name, scenario_id, is_autosave, current_sol, current_hour, ' +
        '       battery_wh, core_temp_c, chassis_integrity_pct, primary_progress_pct, updated_at ' +
        'FROM save_slots ORDER BY updated_at DESC, slot_id DESC';
    end;

    FQuery.Open;
    Count := 0;
    while not FQuery.EOF do
    begin
      FillChar(Item, SizeOf(TSaveSlotHeader), 0);
      Item.SlotId := FQuery.FieldByName('slot_id').AsInteger;
      Item.SlotName := FQuery.FieldByName('slot_name').AsString;
      Item.ScenarioId := FQuery.FieldByName('scenario_id').AsString;
      Item.IsAutosave := FQuery.FieldByName('is_autosave').AsInteger <> 0;
      Item.CurrentSol := FQuery.FieldByName('current_sol').AsInteger;
      Item.CurrentHour := FQuery.FieldByName('current_hour').AsFloat;
      Item.BatteryWh := FQuery.FieldByName('battery_wh').AsFloat;
      Item.CoreTempC := Single(FQuery.FieldByName('core_temp_c').AsFloat);
      Item.ChassisIntegrityPct := Single(FQuery.FieldByName('chassis_integrity_pct').AsFloat);
      Item.PrimaryProgressPct := Single(FQuery.FieldByName('primary_progress_pct').AsFloat);
      Item.UpdatedAt := FQuery.FieldByName('updated_at').AsString;

      SetLength(ASlots, Count + 1);
      ASlots[Count] := Item;
      Inc(Count);
      FQuery.Next;
    end;

    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;

    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('ListSaveSlots failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.SaveGameSlot(const AHeader: TSaveSlotHeader;
  const ASimStateJson: string; out ASlotId: Integer): Boolean;
var
  TargetSlotId: Integer;
begin
  Result := False;
  ASlotId := 0;

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    TargetSlotId := AHeader.SlotId;

    // Overwrite existing autosave for this scenario instead of duplicating autosave rows
    if (TargetSlotId <= 0) and AHeader.IsAutosave then
    begin
      FQuery.Close;
      FQuery.SQL.Text :=
        'SELECT slot_id FROM save_slots WHERE scenario_id = :scen AND is_autosave = 1 ' +
        'ORDER BY updated_at DESC LIMIT 1';
      FQuery.ParamByName('scen').AsString := AHeader.ScenarioId;
      FQuery.Open;
      if not FQuery.EOF then
        TargetSlotId := FQuery.FieldByName('slot_id').AsInteger;
      FQuery.Close;
    end;

    if TargetSlotId > 0 then
    begin
      FQuery.Close;
      FQuery.SQL.Text :=
        'UPDATE save_slots SET ' +
        '  slot_name = :name, ' +
        '  scenario_id = :scen, ' +
        '  is_autosave = :auto, ' +
        '  current_sol = :sol, ' +
        '  current_hour = :hr, ' +
        '  battery_wh = :bat, ' +
        '  core_temp_c = :temp, ' +
        '  chassis_integrity_pct = :integ, ' +
        '  primary_progress_pct = :prog, ' +
        '  sim_state_json = :json, ' +
        '  updated_at = datetime(''now'') ' +
        'WHERE slot_id = :id';
      FQuery.ParamByName('id').AsInteger := TargetSlotId;
    end
    else
    begin
      FQuery.Close;
      FQuery.SQL.Text :=
        'INSERT INTO save_slots (' +
        '  slot_name, scenario_id, is_autosave, current_sol, current_hour, ' +
        '  battery_wh, core_temp_c, chassis_integrity_pct, primary_progress_pct, sim_state_json' +
        ') VALUES (' +
        '  :name, :scen, :auto, :sol, :hr, :bat, :temp, :integ, :prog, :json' +
        ')';
    end;

    FQuery.ParamByName('name').AsString := AHeader.SlotName;
    FQuery.ParamByName('scen').AsString := AHeader.ScenarioId;
    if AHeader.IsAutosave then
      FQuery.ParamByName('auto').AsInteger := 1
    else
      FQuery.ParamByName('auto').AsInteger := 0;
    FQuery.ParamByName('sol').AsInteger := AHeader.CurrentSol;
    FQuery.ParamByName('hr').AsFloat := AHeader.CurrentHour;
    FQuery.ParamByName('bat').AsFloat := AHeader.BatteryWh;
    FQuery.ParamByName('temp').AsFloat := AHeader.CoreTempC;
    FQuery.ParamByName('integ').AsFloat := AHeader.ChassisIntegrityPct;
    FQuery.ParamByName('prog').AsFloat := AHeader.PrimaryProgressPct;
    FQuery.ParamByName('json').AsString := ASimStateJson;
    FQuery.ExecSQL;

    if TargetSlotId <= 0 then
      TargetSlotId := Integer(FConn.GetInsertID);

    FTrans.Commit;
    ASlotId := TargetSlotId;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('SaveGameSlot failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.LoadGameSlot(ASlotId: Integer; out AHeader: TSaveSlotHeader;
  out ASimStateJson: string): Boolean;
begin
  Result := False;
  FillChar(AHeader, SizeOf(TSaveSlotHeader), 0);
  ASimStateJson := '';

  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    FQuery.Close;
    FQuery.SQL.Text :=
      'SELECT slot_id, slot_name, scenario_id, is_autosave, current_sol, current_hour, ' +
      '       battery_wh, core_temp_c, chassis_integrity_pct, primary_progress_pct, ' +
      '       sim_state_json, updated_at ' +
      'FROM save_slots WHERE slot_id = :id';
    FQuery.ParamByName('id').AsInteger := ASlotId;
    FQuery.Open;

    if not FQuery.EOF then
    begin
      AHeader.SlotId := FQuery.FieldByName('slot_id').AsInteger;
      AHeader.SlotName := FQuery.FieldByName('slot_name').AsString;
      AHeader.ScenarioId := FQuery.FieldByName('scenario_id').AsString;
      AHeader.IsAutosave := FQuery.FieldByName('is_autosave').AsInteger <> 0;
      AHeader.CurrentSol := FQuery.FieldByName('current_sol').AsInteger;
      AHeader.CurrentHour := FQuery.FieldByName('current_hour').AsFloat;
      AHeader.BatteryWh := FQuery.FieldByName('battery_wh').AsFloat;
      AHeader.CoreTempC := Single(FQuery.FieldByName('core_temp_c').AsFloat);
      AHeader.ChassisIntegrityPct := Single(FQuery.FieldByName('chassis_integrity_pct').AsFloat);
      AHeader.PrimaryProgressPct := Single(FQuery.FieldByName('primary_progress_pct').AsFloat);
      AHeader.UpdatedAt := FQuery.FieldByName('updated_at').AsString;
      ASimStateJson := FQuery.FieldByName('sim_state_json').AsString;
      Result := True;
    end;

    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('LoadGameSlot failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.DeleteSaveSlot(ASlotId: Integer): Boolean;
begin
  Result := False;
  if not FIsOpen then
  begin
    SetError('Database is not open.');
    Exit;
  end;

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    FQuery.Close;
    FQuery.SQL.Text := 'DELETE FROM save_slots WHERE slot_id = :id';
    FQuery.ParamByName('id').AsInteger := ASlotId;
    FQuery.ExecSQL;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('DeleteSaveSlot failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.SaveMissionLogs(ASlotId: Integer;
  const ALogs: array of TLogEntry; ACount: Integer): Boolean;
var
  I, Limit: Integer;
begin
  Result := False;
  if (not FIsOpen) or (ASlotId <= 0) then
  begin
    SetError('Database not open or invalid slot ID.');
    Exit;
  end;

  Limit := ACount;
  if Limit > Length(ALogs) then
    Limit := Length(ALogs);

  try
    if not FTrans.Active then
      FTrans.StartTransaction;

    // Replace previous logs belonging to this slot inside one atomic batch
    FQuery.Close;
    FQuery.SQL.Text := 'DELETE FROM mission_logs WHERE slot_id = :sid';
    FQuery.ParamByName('sid').AsInteger := ASlotId;
    FQuery.ExecSQL;

    if Limit > 0 then
    begin
      FQuery.SQL.Text :=
        'INSERT INTO mission_logs (slot_id, sol, mission_hour, severity, message) ' +
        'VALUES (:sid, :sol, :hr, :sev, :msg)';
      FQuery.Prepare;
      try
        for I := 0 to Limit - 1 do
        begin
          FQuery.ParamByName('sid').AsInteger := ASlotId;
          FQuery.ParamByName('sol').AsInteger := ALogs[I].Sol;
          FQuery.ParamByName('hr').AsFloat := ALogs[I].MissionHour;
          FQuery.ParamByName('sev').AsString := LogSeverityToStr(ALogs[I].Severity);
          FQuery.ParamByName('msg').AsString := ALogs[I].Message;
          FQuery.ExecSQL;
        end;
      finally
        FQuery.UnPrepare;
      end;
    end;

    FTrans.Commit;
    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('SaveMissionLogs failed: ' + E.Message);
    end;
  end;
end;

function TDatabaseManager.LoadMissionLogs(ASlotId: Integer; AMaxRows: Integer;
  out ALogs: TLogEntryArray): Boolean;
var
  Count, I: Integer;
  Temp: TLogEntry;
begin
  Result := False;
  SetLength(ALogs, 0);

  if (not FIsOpen) or (ASlotId <= 0) then
  begin
    SetError('Database not open or invalid slot ID.');
    Exit;
  end;

  if AMaxRows <= 0 then
    AMaxRows := MAX_LOG_LINES;

  try
    FQuery.Close;
    // Fetch newest N logs descending, then reverse in memory to chronological order
    FQuery.SQL.Text :=
      'SELECT sol, mission_hour, severity, message FROM mission_logs ' +
      'WHERE slot_id = :sid ORDER BY log_id DESC LIMIT :lim';
    FQuery.ParamByName('sid').AsInteger := ASlotId;
    FQuery.ParamByName('lim').AsInteger := AMaxRows;
    FQuery.Open;

    Count := 0;
    while not FQuery.EOF do
    begin
      SetLength(ALogs, Count + 1);
      FillChar(ALogs[Count], SizeOf(TLogEntry), 0);
      ALogs[Count].Sol := FQuery.FieldByName('sol').AsInteger;
      ALogs[Count].MissionHour := FQuery.FieldByName('mission_hour').AsFloat;
      ALogs[Count].Severity := StrToLogSeverity(FQuery.FieldByName('severity').AsString);
      ALogs[Count].Message := FQuery.FieldByName('message').AsString;
      Inc(Count);
      FQuery.Next;
    end;

    FQuery.Close;
    if FTrans.Active then
      FTrans.Commit;

    // Reverse in-place so index 0 is oldest and Count-1 is newest
    for I := 0 to (Count div 2) - 1 do
    begin
      Temp := ALogs[I];
      ALogs[I] := ALogs[Count - 1 - I];
      ALogs[Count - 1 - I] := Temp;
    end;

    Result := True;
  except
    on E: Exception do
    begin
      SafeRollback;
      SetError('LoadMissionLogs failed: ' + E.Message);
    end;
  end;
end;

end.

