#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\dist_release\.staging\windows"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist_release"
#endif

[Setup]
AppId={{8F6E6E1A-5B2B-4E12-9F57-9F3D7F1B6D10}
AppName=KoeStream
AppVersion={#MyAppVersion}
AppPublisher=flm33p
AppPublisherURL=https://koestream.flm33p.com
AppSupportURL=https://github.com/flm33p/koestream/issues
AppUpdatesURL=https://github.com/flm33p/koestream/releases
DefaultDirName={autopf}\KoeStream
DefaultGroupName=KoeStream
DisableProgramGroupPage=yes
LicenseFile=..\..\LICENSE
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\koestream.exe
OutputDir={#OutputDir}
OutputBaseFilename=koestream-windows-x64-setup
Compression=lzma2/ultra64
SolidCompression=yes
CloseApplications=yes
RestartApplications=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\KoeStream"; Filename: "{app}\koestream.exe"
Name: "{autodesktop}\KoeStream"; Filename: "{app}\koestream.exe"; Tasks: desktopicon

[Run]
Filename: "{sys}\regsvr32.exe"; Parameters: "/s ""{app}\koestream_vcam_filter.dll"""; Flags: runhidden waituntilterminated; Check: FileExists(ExpandConstant('{app}\koestream_vcam_filter.dll'))
Filename: "{app}\koestream.exe"; Description: "{cm:LaunchProgram,KoeStream}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\regsvr32.exe"; Parameters: "/s /u ""{app}\koestream_vcam_filter.dll"""; Flags: runhidden waituntilterminated; RunOnceId: "UnregVCam"; Check: FileExists(ExpandConstant('{app}\koestream_vcam_filter.dll'))
