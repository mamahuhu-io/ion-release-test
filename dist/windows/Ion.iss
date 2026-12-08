; The stable root owns uninstall metadata; only app/ is replaced online.
#ifndef SourceDir
  #error SourceDir is required
#endif
#ifndef OutputDir
  #error OutputDir is required
#endif
#ifndef Arch
  #error Arch is required
#endif
#ifndef ReleaseVersion
  #error ReleaseVersion is required
#endif
#ifndef FileVersion
  #error FileVersion is required
#endif

[Setup]
AppId=io.mamahuhu.ion.{#Arch}
AppName=Ion ({#Arch})
AppVersion={#FileVersion}
AppPublisher=Mamahuhu
DefaultDirName={localappdata}\Programs\Ion-{#Arch}
UsePreviousAppDir=no
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
AppMutex=Local\Ion.App.{#Arch},Local\Ion.Updater.{#Arch}
CloseApplications=no
RestartApplications=no
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=Ion-v{#ReleaseVersion}-windows-{#Arch}-setup
VersionInfoVersion={#FileVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
UninstallDisplayIcon={app}\app\Ion.App.exe
UninstallDisplayName=Ion ({#Arch})
SetupLogging=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}\app"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{userprograms}\Ion ({#Arch})"; Filename: "{app}\app\Ion.App.exe"; WorkingDir: "{app}\app"
Name: "{userdesktop}\Ion ({#Arch})"; Filename: "{app}\app\Ion.App.exe"; WorkingDir: "{app}\app"; Tasks: desktopicon

[INI]
Filename: "{app}\ion-user-installation.ini"; Section: "Installation"; Key: "Product"; String: "io.mamahuhu.ion"
Filename: "{app}\ion-user-installation.ini"; Section: "Installation"; Key: "Architecture"; String: "{#Arch}"

[UninstallDelete]
; Online updates introduce files unknown to the original uninstall log.
; This dedicated payload has no settings, connections or vault data.
Type: filesandordirs; Name: "{app}\app"
Type: files; Name: "{app}\ion-user-installation.ini"

[Run]
Filename: "{app}\app\Ion.App.exe"; Description: "{cm:LaunchProgram,Ion}"; Flags: nowait postinstall skipifsilent

[Code]
var
  PreviousPayload: String;
  PayloadMoved, Installed: Boolean;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Payload: String;
  Inventory: AnsiString;
  InstalledMS, InstalledLS: Cardinal;
begin
  Result := '';
  if CompareText(RemoveBackslashUnlessRoot(ExpandConstant('{app}')),
      ExpandConstant('{localappdata}\Programs\Ion-{#Arch}')) <> 0 then begin
    Result := 'Ion supports installation into its dedicated current-user directory only.';
    exit;
  end;
  if CheckForMutexes('Local\Ion.App.{#Arch},Local\Ion.Updater.{#Arch}') then begin
    Result := 'Close all Ion windows and wait for any update to finish, then retry.';
    exit;
  end;
  Payload := ExpandConstant('{app}\app');
  if not DirExists(Payload) then exit;
  if not LoadStringFromFile(Payload + '\ion-installation.json', Inventory) or
      (Pos('io.mamahuhu.ion', String(Inventory)) = 0) then begin
    Result := 'This directory is not an official Ion installation. Its contents have been preserved.';
    exit;
  end;
  if GetVersionNumbers(Payload + '\Ion.App.exe', InstalledMS, InstalledLS) then begin
    if (InstalledMS > {#VersionMS}) or
        ((InstalledMS = {#VersionMS}) and (InstalledLS > {#VersionLS})) then begin
      Result := 'A newer Ion version is installed. Downgrading is not supported.';
      exit;
    end;
  end;
  PreviousPayload := ExpandConstant('{app}\.Ion-setup-backup-') + GetDateTimeString('yyyymmddhhnnss', '', '');
  if DirExists(PreviousPayload) or not RenameFile(Payload, PreviousPayload) then begin
    Result := 'Could not prepare Ion for installation. Close all Ion windows and retry.';
    exit;
  end;
  PayloadMoved := True;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then Installed := True;
end;

procedure DeinitializeSetup();
begin
  if PayloadMoved and not Installed then begin
    DelTree(ExpandConstant('{app}\app'), True, True, True);
    if not RenameFile(PreviousPayload, ExpandConstant('{app}\app')) then
      MsgBox('Restore the previous Ion program directory from: ' + PreviousPayload, mbError, MB_OK);
  end;
end;
