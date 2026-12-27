Unicode true
Target amd64-unicode
Name "Contoso"
OutFile "contoso-1.0.0.exe"
RequestExecutionLevel admin
InstallDir "$PROGRAMFILES64\Contoso"
Section
  SetRegView 64
  SetOutPath "$INSTDIR"
  File "readme.txt"
  WriteUninstaller "$INSTDIR\uninstall.exe"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Contoso" "DisplayName" "Contoso"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Contoso" "DisplayVersion" "1.0.0"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Contoso" "Publisher" "Contoso"
  WriteRegStr HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Contoso" "UninstallString" '"$INSTDIR\uninstall.exe"'
SectionEnd
Section "Uninstall"
  SetRegView 64
  Delete "$INSTDIR\readme.txt"
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Contoso"
SectionEnd
