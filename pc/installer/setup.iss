; Makes Dropferry-Setup.exe from dist\Dropferry (see .github/workflows/installer.yml).
; Installs for one user. Only the firewall opening needs an administrator, so Windows asks once for that.
#define App "Dropferry for PC"
[Setup]
AppId={{6E0B6C0E-3C1B-4B52-9A0C-7D1F3E5B8918}
AppName={#App}
AppVersion={#Version}
AppPublisher=Dropferry
AppPublisherURL=https://dropferry.fillus.no
DefaultDirName={autopf}\Dropferry
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
WizardStyle=modern
SetupIconFile=..\dropferry.ico
UninstallDisplayIcon={app}\Dropferry.exe
OutputDir=..\..\out
OutputBaseFilename=Dropferry-Setup
CloseApplications=no

[Tasks]
Name: desktop; Description: "Put an icon on the desktop"
Name: login; Description: "Start with Windows, so that files can always arrive"

[InstallDelete]
Type: filesandordirs; Name: "{app}\_internal"

[Files]
Source: "..\..\dist\Dropferry\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
; A click on a notification opens the first one, so its name must stay the same as in app.py.
Name: "{userprograms}\{#App}"; Filename: "{app}\Dropferry.exe"; AppUserModelID: "Dropferry.PC"
Name: "{userdesktop}\{#App}"; Filename: "{app}\Dropferry.exe"; AppUserModelID: "Dropferry.PC"; Tasks: desktop
Name: "{userstartup}\{#App}"; Filename: "{app}\Dropferry.exe"; Parameters: "--background"; Tasks: login
; Explorer's menu on a right click: Send to > Dropferry.
Name: "{usersendto}\Dropferry"; Filename: "{app}\Dropferry.exe"; Parameters: "--send"; IconFilename: "{app}\_internal\dropferry.ico"

[Registry]
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\Dropferry.PC"; ValueType: string; ValueName: "DisplayName"; ValueData: "Dropferry"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\Dropferry.PC"; ValueType: string; ValueName: "IconUri"; ValueData: "{app}\_internal\dropferry.png"

[Run]
; Also stops a copy that was started from another folder.
Filename: "{app}\Dropferry.exe"; Parameters: "--quit"; Flags: waituntilterminated
Filename: "{app}\Dropferry.exe"; Description: "Open Dropferry"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{app}\Dropferry.exe"; Parameters: "--quit"; Flags: waituntilterminated; RunOnceId: "quit"

[UninstallDelete]
; Keys of connected devices, this PC's certificate and copies waiting for a phone. Received files stay.
Type: filesandordirs; Name: "{localappdata}\DropferryApp"

[Code]
var
  Looked: Boolean;

{ An update does not undo "Start with Windows: off" from the program's own settings. }
procedure CurPageChanged(Page: Integer);
begin
  if (Page = wpSelectTasks) and not Looked then begin
    Looked := True;
    if FileExists(ExpandConstant('{userprograms}\{#App}.lnk')) and not FileExists(ExpandConstant('{userstartup}\{#App}.lnk')) then
      WizardSelectTasks('!login');
  end;
end;

const Rule = 'name="Dropferry for PC"';

function Netsh(Parameters: String; Elevated: Boolean): Boolean;
var
  Code: Integer;
begin
  Parameters := 'advfirewall firewall ' + Parameters;
  if Elevated and not IsAdmin then
    Result := ShellExec('runas', ExpandConstant('{sys}\netsh.exe'), Parameters, '', SW_HIDE, ewWaitUntilTerminated, Code)
  else
    Result := Exec(ExpandConstant('{sys}\netsh.exe'), Parameters, '', SW_HIDE, ewWaitUntilTerminated, Code);
  Result := Result and (Code = 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code: Integer;
begin
  if FileExists(ExpandConstant('{app}\Dropferry.exe')) then
    Exec(ExpandConstant('{app}\Dropferry.exe'), '--quit', '', SW_HIDE, ewWaitUntilTerminated, Code);
  Result := '';
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and not Netsh('show rule ' + Rule, False) then
    { Only this program, only its port, and only from the same network or from the user's own Tailscale devices. }
    if not Netsh('add rule ' + Rule + ' dir=in action=allow protocol=TCP localport=8918 profile=any ' +
                 'remoteip=localsubnet,100.64.0.0/10 program="' + ExpandConstant('{app}\Dropferry.exe') + '"', True) then
      SuppressibleMsgBox('Windows was not allowed to let your phone in, so it may not find this PC. ' +
                         'Run this installer again and choose Yes to change that.', mbInformation, MB_OK, IDOK);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if (CurUninstallStep = usPostUninstall) and Netsh('show rule ' + Rule, False) then
    Netsh('delete rule ' + Rule, True);
end;
