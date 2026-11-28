; Installationsprogram för FastShare på Windows (Inno Setup 6).
; Byggs automatiskt i GitHub Actions, se .github/workflows/build.yml.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{8F3C2A51-6D2B-4E8A-9C1F-FA57A11E0001}
AppName=FastShare
AppVersion={#AppVersion}
AppVerName=FastShare {#AppVersion}
AppPublisher=FastShare
DefaultDirName={autopf}\FastShare
DefaultGroupName=FastShare
DisableProgramGroupPage=yes
DisableDirPage=auto
OutputDir=..\dist
OutputBaseFilename=FastShare-Setup
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\fastshare.exe
UninstallDisplayName=FastShare
CloseApplications=force
UsedUserAreasWarning=no

[Languages]
#if FileExists(AddBackslash(CompilerPath) + "Languages\Swedish.isl")
Name: "swedish"; MessagesFile: "compiler:Languages\Swedish.isl"
#else
Name: "english"; MessagesFile: "compiler:Default.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "Skapa en genväg på skrivbordet"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\FastShare"; Filename: "{app}\fastshare.exe"
Name: "{autodesktop}\FastShare"; Filename: "{app}\fastshare.exe"; Tasks: desktopicon
; Högerklicka på en fil > Skicka till > FastShare
Name: "{usersendto}\FastShare"; Filename: "{app}\fastshare.exe"

[Registry]
; Ta bort autostart när programmet avinstalleras.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "FastShare"; Flags: uninsdeletevalue

[Run]
; Släpp igenom FastShare i brandväggen så att telefonen kan skicka till datorn.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""FastShare"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""FastShare"" dir=in action=allow program=""{app}\fastshare.exe"" enable=yes profile=any"; Flags: runhidden
Filename: "{app}\fastshare.exe"; Description: "Starta FastShare"; Flags: nowait postinstall skipifsilent runasoriginaluser

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""FastShare"""; Flags: runhidden; RunOnceId: "RemoveFirewallRule"

[Code]
procedure StopFastShare();
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM fastshare.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopFastShare();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  StopFastShare();
  Result := True;
end;
