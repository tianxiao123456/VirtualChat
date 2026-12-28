[Setup]
AppId=VirtualChat.Windows
AppName=VirtualChat
AppVersion=2.6.13-preview.1
VersionInfoVersion=2.6.13.1
DefaultDirName={localappdata}\Programs\VirtualChat
DefaultGroupName=VirtualChat
PrivilegesRequired=lowest
MinVersion=10.0.19041
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\VirtualChat.Windows.exe
WizardStyle=modern
OutputDir=artifacts
OutputBaseFilename=VirtualChat-2.6.13-preview.1-win-x64-Setup
Compression=lzma2/fast
SolidCompression=yes
[Files]
Source: "artifacts\win-x64\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[Icons]
Name: "{group}\VirtualChat"; Filename: "{app}\VirtualChat.Windows.exe"
[Run]
Filename: "{app}\VirtualChat.Windows.exe"; Description: "Start VirtualChat"; Flags: nowait postinstall skipifsilent
