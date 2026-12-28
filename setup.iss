#ifndef BundleDirectory
  #error BundleDirectory is required
#endif
#ifndef ReleaseDirectory
  #error ReleaseDirectory is required
#endif

[Setup]
AppId={{9581B04B-F9F9-4ECC-8007-847DFC5A6DD6}
AppName=Inna Telegram
AppVersion=1.1.0
DefaultDirName={localappdata}\Programs\InnaTelegram
DefaultGroupName=Inna Telegram
UninstallDisplayIcon={app}\InnaTelegram.exe
OutputDir={#ReleaseDirectory}
OutputBaseFilename=InnaTelegram-Setup-x64
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
PrivilegesRequired=lowest
Compression=lzma2/fast
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#BundleDirectory}\*"; DestDir: "{app}"; Excludes: "*.cmd"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Inna Telegram"; Filename: "{app}\InnaTelegram.exe"
Name: "{autodesktop}\Inna Telegram"; Filename: "{app}\InnaTelegram.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\InnaTelegram.exe"; Description: "{cm:LaunchProgram,Inna Telegram}"; Flags: nowait postinstall skipifsilent
