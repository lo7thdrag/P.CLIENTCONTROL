unit uMain;

interface

uses
  Winapi.Windows, Winapi.Messages, Winapi.WinSvc, Winapi.ShlObj, Winapi.ShellAPI,
  System.SysUtils, System.Classes,
  Vcl.Graphics, Vcl.Controls, Vcl.Forms, Vcl.Dialogs,
  Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.ComCtrls;

const
  // Nama Scheduled Task yang dipakai untuk menjalankan ulang aplikasi ini
  // dengan hak Administrator tanpa memunculkan dialog UAC setiap kali.
  ELEVATE_TASK_NAME = 'SqlServiceManager_Elevate';

type
  TMainForm = class(TForm)
    pnlStatus: TPanel;
    pbBusy: TProgressBar;
    tmrRefresh: TTimer;
    img1: TImage;
    pnlMain: TPanel;
    pnlSetting: TPanel;
    pnlTop: TPanel;
    lblService: TLabel;
    cbService: TComboBox;
    btnCek: TButton;
    pnlButtons: TPanel;
    btnForce: TButton;
    chkWatch: TCheckBox;
    chkSetAuto: TCheckBox;
    mmoLog: TMemo;
    img4: TImage;
    lblStartup: TLabel;
    lblAdmin: TLabel;
    btnAdmin: TButton;
    imgStart: TImage;
    btnStop1: TButton;
    imgClose: TImage;
    img2: TImage;
    lbl1: TLabel;
    lbl2: TLabel;
    pnl1: TPanel;
    procedure FormCreate(Sender: TObject);
    procedure btnCekClick(Sender: TObject);
    procedure btnForceClick(Sender: TObject);
    procedure btnStart1Click(Sender: TObject);
    procedure btnStop1Click(Sender: TObject);
    procedure btnAdminClick(Sender: TObject);
    function  RunShellHidden(const Cmd: string): Integer;
    function  ElevateTaskExists: Boolean;
    function  CreateElevateTask: Boolean;
    procedure chkWatchClick(Sender: TObject);
    procedure cbServiceChange(Sender: TObject);
    procedure tmrRefreshTimer(Sender: TObject);
    procedure imgStartClick(Sender: TObject);
    procedure imgStopClick(Sender: TObject);
    procedure img1MouseDown(Sender: TObject; Button: TMouseButton;
      Shift: TShiftState; X, Y: Integer);
    procedure imgCloseClick(Sender: TObject);

  private
    FLastText: string;
    FState: DWORD;
    FFound: Boolean;
    FBusy: Boolean;
    FFail: Integer;
    FIsAdmin: Boolean;
    FMinimize : Boolean;

    procedure Log(const Msg: string);
    procedure SetStatus(const Text: string; AColor: TColor);
    procedure SetBusy(B: Boolean);
    function  QueryInfo(out State, StartType: DWORD; out Err: string): Boolean;
    procedure RefreshStatus(Manual: Boolean);
    function  WaitForState(hSvc: SC_HANDLE; Target: DWORD; TimeoutMs: Cardinal): Boolean;
    procedure EnsureAutoStart(hSvc: SC_HANDLE);
    function  ForceRun: Boolean;
    procedure StopService_;
  end;

var
  MainForm: TMainForm;

implementation

{$R *.dfm}

const
  BULLET = #$25CF;

function StateToText(State: DWORD): string;
begin
  case State of
    SERVICE_STOPPED:          Result := 'STOPPED';
    SERVICE_START_PENDING:    Result := 'STARTING...';
    SERVICE_STOP_PENDING:     Result := 'STOPPING...';
    SERVICE_RUNNING:          Result := 'RUNNING';
    SERVICE_CONTINUE_PENDING: Result := 'CONTINUING...';
    SERVICE_PAUSE_PENDING:    Result := 'PAUSING...';
    SERVICE_PAUSED:           Result := 'PAUSED';
  else
    Result := 'UNKNOWN';
  end;
end;

function StartTypeToText(T: DWORD): string;
begin
  case T of
    SERVICE_BOOT_START,
    SERVICE_SYSTEM_START: Result := 'System/Boot';
    SERVICE_AUTO_START:   Result := 'Automatic';
    SERVICE_DEMAND_START: Result := 'Manual';
    SERVICE_DISABLED:     Result := 'Disabled';
  else
    Result := '-';
  end;
end;

function GetStartTypeOf(hSvc: SC_HANDLE): DWORD;
var
  Needed: DWORD;
  Buf: PQueryServiceConfig;
begin
  Result := $FFFFFFFF;
  Needed := 0;
  QueryServiceConfig(hSvc, nil, 0, Needed);
  if Needed = 0 then Exit;
  GetMem(Buf, Needed);
  try
    if QueryServiceConfig(hSvc, Buf, Needed, Needed) then
      Result := Buf^.dwStartType;
  finally
    FreeMem(Buf);
  end;
end;

{ ---------------- UI helpers ---------------- }

procedure TMainForm.FormCreate(Sender: TObject);
begin
  cbService.Items.Add('MSSQLSERVER');          // default instance
  cbService.Items.Add('MSSQL$SQLEXPRESS');     // SQL Express
  cbService.Items.Add('SQLSERVERAGENT');
  cbService.Items.Add('SQLAgent$SQLEXPRESS');
  cbService.Items.Add('SQLBrowser');
  cbService.ItemIndex := 0;

  FIsAdmin := IsUserAnAdmin;
  if FIsAdmin then
  begin
    lblAdmin.Caption := 'Administrator';
    lblAdmin.Font.Color := clWhite;
    btnAdmin.Visible := False;
  end
  else
  begin
    lblAdmin.Caption := 'User';
    lblAdmin.Font.Color := clRed;
    btnAdmin.Visible := True;
  end;

  FMinimize := True;
  Width := 261;
  Height := 288;

  RefreshStatus(True);
end;

procedure TMainForm.img1MouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  if ( Button = mbright ) then
  begin
    if FMinimize then
    begin
      FMinimize := False;
      Width := 718;
      Height := 426;
    end
    else
    begin
      FMinimize := True;
      Width := 261;
      Height := 288;
    end;
  end;
end;

procedure TMainForm.imgCloseClick(Sender: TObject);
begin
  Close;
end;

procedure TMainForm.imgStartClick(Sender: TObject);
begin
  FFail := 0;
  ForceRun;
end;

procedure TMainForm.imgStopClick(Sender: TObject);
begin
  if chkWatch.Checked then
  begin
    ShowMessage('Watchdog masih aktif dan akan menyalakan service kembali.' + sLineBreak +
                'Matikan centang Watchdog terlebih dahulu.');
    Exit;
  end;
  if MessageDlg('Hentikan service ' + Trim(cbService.Text) + '?',
    mtConfirmation, [mbYes, mbNo], 0) = mrYes then
    StopService_;
end;

procedure TMainForm.Log(const Msg: string);
begin
  mmoLog.Lines.Add(FormatDateTime('hh:nn:ss', Now) + '  ' + Msg);
end;

procedure TMainForm.SetStatus(const Text: string; AColor: TColor);
begin
  pnlStatus.Caption := Text;
  pnlStatus.Color := AColor;
end;

procedure TMainForm.SetBusy(B: Boolean);
begin
  pbBusy.Visible := B;
  cbService.Enabled := not B;
  btnCek.Enabled := not B;
  if B then
  begin
    btnForce.Enabled := False;
    imgStart.Visible := False;
//    imgStop.Enabled := False;
    Screen.Cursor := crAppStart;
  end
  else
    Screen.Cursor := crDefault;
end;

{ ---------------- Query ---------------- }

function TMainForm.QueryInfo(out State, StartType: DWORD; out Err: string): Boolean;
var
  hSCM, hSvc: SC_HANDLE;
  Status: TServiceStatus;
begin
  Result := False;
  State := 0;
  StartType := $FFFFFFFF;
  Err := '';
  hSCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
  if hSCM = 0 then
  begin
    Err := SysErrorMessage(GetLastError);
    Exit;
  end;
  try
    hSvc := OpenService(hSCM, PChar(Trim(cbService.Text)),
      SERVICE_QUERY_STATUS or SERVICE_QUERY_CONFIG);
    if hSvc = 0 then
    begin
      Err := SysErrorMessage(GetLastError);
      Exit;
    end;
    try
      if QueryServiceStatus(hSvc, Status) then
      begin
        State := Status.dwCurrentState;
        StartType := GetStartTypeOf(hSvc);
        Result := True;
      end
      else
        Err := SysErrorMessage(GetLastError);
    finally
      CloseServiceHandle(hSvc);
    end;
  finally
    CloseServiceHandle(hSCM);
  end;
end;

procedure TMainForm.RefreshStatus(Manual: Boolean);
var
  State, StartType: DWORD;
  Err, Txt: string;
begin
  if Trim(cbService.Text) = '' then
  begin
    SetStatus('Isi nama service', clSilver);
    Exit;
  end;

  FFound := QueryInfo(State, StartType, Err);
  if FFound then
  begin
    FState := State;
    Txt := StateToText(State);
    case State of
      SERVICE_RUNNING: SetStatus(Txt, clLime);   // hijau
      SERVICE_STOPPED: SetStatus(Txt, clRed);   // merah
    else
      SetStatus(Txt, $0040B0F0);                    // oranye
    end;
    lblStartup.Caption := StartTypeToText(StartType);
    if not FBusy then
    begin
      btnForce.Enabled := State <> SERVICE_RUNNING;
      imgStart.Visible := State = SERVICE_STOPPED;
//      imgStop.Enabled  := State = SERVICE_RUNNING;
    end;
  end
  else
  begin
    FState := 0;
    Txt := 'TIDAK DITEMUKAN';
    SetStatus(BULLET + ' ' + Txt, clSilver);
    lblStartup.Caption := ' --- ';
    if not FBusy then
    begin
      btnForce.Enabled := False;
      imgStart.Visible := False;
//      imgStop.Enabled  := False;
    end;
    Txt := Txt + ' (' + Err + ')';
  end;

  if Manual or (Txt <> FLastText) then
    Log(Trim(cbService.Text) + ' : ' + Txt);
  FLastText := Txt;
end;

function TMainForm.WaitForState(hSvc: SC_HANDLE; Target: DWORD;
  TimeoutMs: Cardinal): Boolean;
var
  Status: TServiceStatus;
  Tick: Cardinal;
begin
  Result := False;
  Tick := GetTickCount;
  while GetTickCount - Tick < TimeoutMs do
  begin
    if not QueryServiceStatus(hSvc, Status) then Exit;
    if Status.dwCurrentState = Target then
    begin
      Result := True;
      Exit;
    end;
    RefreshStatus(False);
    Application.ProcessMessages;
    Sleep(300);
  end;
end;

procedure TMainForm.EnsureAutoStart(hSvc: SC_HANDLE);
var
  T: DWORD;
begin
  T := GetStartTypeOf(hSvc);
  if (T = SERVICE_DEMAND_START) or (T = SERVICE_DISABLED) then
  begin
    if ChangeServiceConfig(hSvc, SERVICE_NO_CHANGE, SERVICE_AUTO_START,
         SERVICE_NO_CHANGE, nil, nil, nil, nil, nil, nil, nil) then
      Log('Startup type diubah dari ' + StartTypeToText(T) + ' ke Automatic')
    else
      Log('Gagal mengubah startup type: ' + SysErrorMessage(GetLastError));
  end;
end;

{ ---------------- Force RUNNING ---------------- }

function TMainForm.ForceRun: Boolean;
var
  hSCM, hSvc: SC_HANDLE;
  Status: TServiceStatus;
  Args: PChar;
  Attempt: Integer;
  Name: string;
  Ok: Boolean;
  Err: DWORD;
begin
  Result := False;
  if FBusy then Exit;
  FBusy := True;
  SetBusy(True);
  try
    Name := Trim(cbService.Text);
    Log('=== PAKSA NYALAKAN ' + Name + ' ===');

    hSCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
    if hSCM = 0 then
    begin
      Log('Gagal konek SCM: ' + SysErrorMessage(GetLastError));
      Exit;
    end;
    try
      hSvc := OpenService(hSCM, PChar(Name),
        SERVICE_START or SERVICE_QUERY_STATUS or
        SERVICE_QUERY_CONFIG or SERVICE_CHANGE_CONFIG);
      if hSvc = 0 then
      begin
        Err := GetLastError;
        if Err = ERROR_ACCESS_DENIED then
          Log('Akses ditolak. Jalankan aplikasi sebagai Administrator.')
        else
          Log('Gagal membuka service: ' + SysErrorMessage(Err));
        Exit;
      end;
      try
        if chkSetAuto.Checked then
          EnsureAutoStart(hSvc);

        for Attempt := 1 to 3 do
        begin
          if not QueryServiceStatus(hSvc, Status) then Break;

          if Status.dwCurrentState = SERVICE_RUNNING then
          begin
            Result := True;
            Break;
          end;

          if Status.dwCurrentState = SERVICE_STOP_PENDING then
          begin
            Log('Service sedang berhenti, menunggu...');
            WaitForState(hSvc, SERVICE_STOPPED, 30000);
          end;

          Log(Format('Percobaan %d/3: menjalankan service...', [Attempt]));
          Args := nil;
          Ok := StartService(hSvc, 0, Args);
          Err := GetLastError;
          if (not Ok) and (Err <> ERROR_SERVICE_ALREADY_RUNNING) then
          begin
            Log('StartService gagal: ' + SysErrorMessage(Err));
            if Err = ERROR_SERVICE_DISABLED then
              Log('Service Disabled. Centang opsi "Ubah Startup Type" lalu coba lagi.');
            Sleep(1500);
            Continue;
          end;

          if WaitForState(hSvc, SERVICE_RUNNING, 30000) then
          begin
            Result := True;
            Break;
          end;
          Log('Timeout menunggu status RUNNING.');
        end;
      finally
        CloseServiceHandle(hSvc);
      end;
    finally
      CloseServiceHandle(hSCM);
    end;
  finally
    FBusy := False;
    SetBusy(False);
    RefreshStatus(True);
    if Result then
      Log('BERHASIL: service sekarang RUNNING')
    else
      Log('GAGAL: service belum RUNNING. Cek Event Viewer / SQL ERRORLOG.');
  end;
end;

procedure TMainForm.StopService_;
var
  hSCM, hSvc: SC_HANDLE;
  Status: TServiceStatus;
  Name: string;
begin
  if FBusy then Exit;
  Name := Trim(cbService.Text);
  FBusy := True;
  SetBusy(True);
  try
    hSCM := OpenSCManager(nil, nil, SC_MANAGER_CONNECT);
    if hSCM = 0 then
    begin
      Log('Gagal konek SCM: ' + SysErrorMessage(GetLastError));
      Exit;
    end;
    try
      hSvc := OpenService(hSCM, PChar(Name), SERVICE_STOP or SERVICE_QUERY_STATUS);
      if hSvc = 0 then
      begin
        Log('Gagal membuka service: ' + SysErrorMessage(GetLastError) +
            ' (jalankan sebagai Administrator)');
        Exit;
      end;
      try
        Log('Mengirim perintah STOP...');
        if ControlService(hSvc, SERVICE_CONTROL_STOP, Status) then
          WaitForState(hSvc, SERVICE_STOPPED, 30000)
        else
          Log('Gagal: ' + SysErrorMessage(GetLastError));
      finally
        CloseServiceHandle(hSvc);
      end;
    finally
      CloseServiceHandle(hSCM);
    end;
  finally
    FBusy := False;
    SetBusy(False);
    RefreshStatus(True);
  end;
end;

{ ---------------- Events ---------------- }

procedure TMainForm.btnCekClick(Sender: TObject);
begin
  RefreshStatus(True);
end;

procedure TMainForm.btnForceClick(Sender: TObject);
begin
  FFail := 0;
  ForceRun;
end;

procedure TMainForm.btnStart1Click(Sender: TObject);
begin
  FFail := 0;
  ForceRun;
end;

procedure TMainForm.btnStop1Click(Sender: TObject);
begin
  if chkWatch.Checked then
  begin
    ShowMessage('Watchdog masih aktif dan akan menyalakan service kembali.' + sLineBreak +
                'Matikan centang Watchdog terlebih dahulu.');
    Exit;
  end;
  if MessageDlg('Hentikan service ' + Trim(cbService.Text) + '?',
    mtConfirmation, [mbYes, mbNo], 0) = mrYes then
    StopService_;
end;

{ Menjalankan perintah lewat cmd /c secara tersembunyi, mengembalikan exit code.
  Dipakai untuk memanggil schtasks tanpa membuka jendela CMD. }
function TMainForm.RunShellHidden(const Cmd: string): Integer;
var
  SI: TStartupInfo;
  PI: TProcessInformation;
  FullCmd: string;
begin
  Result := -1;
  FillChar(SI, SizeOf(SI), 0);
  SI.cb := SizeOf(SI);
  SI.dwFlags := STARTF_USESHOWWINDOW;
  SI.wShowWindow := SW_HIDE;
  FillChar(PI, SizeOf(PI), 0);

  FullCmd := '"' + GetEnvironmentVariable('COMSPEC') + '" /c ' + Cmd;
  UniqueString(FullCmd);

  if CreateProcess(nil, PChar(FullCmd), nil, nil, False,
       CREATE_NO_WINDOW, nil, nil, SI, PI) then
  begin
    WaitForSingleObject(PI.hProcess, INFINITE);
    GetExitCodeProcess(PI.hProcess, DWORD(Result));
    CloseHandle(PI.hProcess);
    CloseHandle(PI.hThread);
  end;
end;

{ Mengecek apakah Scheduled Task elevasi sudah terdaftar }
function TMainForm.ElevateTaskExists: Boolean;
begin
  Result := RunShellHidden('schtasks /query /tn "' + ELEVATE_TASK_NAME + '" >nul 2>nul') = 0;
end;

{ Mendaftarkan Scheduled Task yang menjalankan aplikasi ini dengan
  "Run with highest privileges". Langkah ini sendiri butuh persetujuan
  UAC satu kali (karena mendaftarkan task admin), tapi setelah terdaftar,
  menjalankannya lewat "schtasks /run" tidak memunculkan dialog UAC lagi. }
function TMainForm.CreateElevateTask: Boolean;
var
  Params: string;
begin
  // /it = izinkan dipanggil dari sesi interaktif user yang sedang login
  Params := Format(
    '/create /tn "%s" /tr "\"%s\"" /sc ONCE /st 00:00 /rl HIGHEST /f /it',
    [ELEVATE_TASK_NAME, ParamStr(0)]);
  // Pembuatan task butuh hak admin, jadi tetap lewat "runas" (hanya sekali ini saja)
  Result := ShellExecute(Handle, 'runas', 'schtasks.exe',
    PChar(Params), nil, SW_HIDE) > 32;
end;

procedure TMainForm.btnAdminClick(Sender: TObject);
var
  Res: Integer;
begin
  if not ElevateTaskExists then
  begin
    Log('Task elevasi belum ada, mendaftarkan sekali (akan muncul UAC satu kali)...');
    if not CreateElevateTask then
    begin
      Log('Gagal membuat Scheduled Task.');
      Exit;
    end;
    // beri waktu sebentar agar task selesai terdaftar sebelum dipakai
    Sleep(1500);
    if not ElevateTaskExists then
    begin
      Log('Task elevasi tidak terdeteksi. Coba tekan tombol ini sekali lagi.');
      Exit;
    end;
  end;

  Res := RunShellHidden('schtasks /run /tn "' + ELEVATE_TASK_NAME + '"');
  if Res = 0 then
  begin
    Log('Menjalankan ulang sebagai Administrator (tanpa UAC)...');
    Application.Terminate;
  end
  else
    Log('Gagal menjalankan task elevasi (kode ' + IntToStr(Res) + ').');
end;

procedure TMainForm.chkWatchClick(Sender: TObject);
begin
  FFail := 0;
  if chkWatch.Checked then
    Log('Watchdog AKTIF: service akan dinyalakan otomatis jika STOPPED')
  else
    Log('Watchdog dimatikan');
end;

procedure TMainForm.cbServiceChange(Sender: TObject);
begin
  FLastText := '';
  FFail := 0;
  RefreshStatus(True);
end;

procedure TMainForm.tmrRefreshTimer(Sender: TObject);
begin
  if FBusy then Exit;
  RefreshStatus(False);

  if FFound and (FState = SERVICE_RUNNING) then
    FFail := 0;

  if chkWatch.Checked and FFound and (FState = SERVICE_STOPPED) then
  begin
    if FFail >= 3 then
    begin
      Log('Watchdog dihentikan: gagal 3x berturut-turut.');
      chkWatch.Checked := False;
      Exit;
    end;
    Log('Watchdog: service STOPPED, mencoba menyalakan...');
    if not ForceRun then
      Inc(FFail);
  end;
end;

end.
