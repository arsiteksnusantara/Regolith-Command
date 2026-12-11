program RegolithCommand;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, // Inisialisasi widgetset LCL (Win32) sebelum unit Forms
  Forms,
  SysUtils,
  uAppConsts,
  uAppTypes,
  uHighResTimer,
  uRingBuffer,
  uSimSnapshot,
  uCommandQueue,
  uConfigManager,
  uDatabaseManager,
  bass,
  uAudioManager,
  uTerrainMap,
  uRoverKinematics,
  uPowerThermal,
  uCommOrbiter,
  uAnomalyManager,
  uMissionScorer,
  uSimEngine,
  uSimThread,
  uViewportCamera,
  uTerrainCache,
  uOverlayCache,
  uMapRenderer,
  uTelemetryGraph,
  uUIStateMachine,
  uCanvasInput,
  uHUDUpdater,
  uMainForm, UnitAbout;

{$R *.res}

begin
  {$IF DECLARED(UseHeapTrace)}
  // Mengarahkan log deteksi kebocoran memori (Heaptrc) ke file saat mode Debug aktif
  if UseHeapTrace then
    SetHeapTraceOutput(ExtractFilePath(ParamStr(0)) + 'heaptrc.log');
  {$ENDIF}

  // Inisialisasi aplikasi LCL dengan dukungan penuh Hi-DPI scaling (PM_V2)
  RequireDerivedFormResource := True;
  Application.Title:='Regolith Command: Sol Operations';
  Application.Scaled:=True;
  Application.Initialize;

  // Alokasi form utama dan eksekusi message loop utama Windows
  Application.CreateForm(TMainForm, MainForm);
  Application.CreateForm( TFormAbout, FormAbout) ;
  Application.Run;
end.

