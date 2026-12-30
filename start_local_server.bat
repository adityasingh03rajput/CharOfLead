@echo off
setlocal
cd /d "%~dp0"

set "PORT=7788"
set "BOTS=4"
set "GODOT=godot_console.exe"
where "%GODOT%" >nul 2>nul || set "GODOT=godot.exe"
where "%GODOT%" >nul 2>nul || (
  echo [ERROR] Godot was not found in PATH. Install Godot 4 or set GODOT to its executable.
  exit /b 1
)

set "LAN="
for /f "tokens=*" %%A in ('powershell -NoProfile -Command "(Get-NetIPAddress -AddressFamily IPv4 ^| Where-Object { $_.IPAddress -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' } ^| Select-Object -ExpandProperty IPAddress) -join ', '" 2^>nul') do set "LAN=%%A"

echo ============================================================
echo   CharOfLead - Local Dedicated ENet Server
echo ============================================================
echo   Port     : %PORT%
echo   Bots     : %BOTS%
echo   Join     : 127.0.0.1:%PORT%  (same PC)
if defined LAN echo   LAN IPs  : %LAN%
if not defined LAN echo   LAN IPs  : none auto-detected (run ipconfig)
echo   Menu     : Host Local Match / Join Local IP
echo   Stop     : Press Ctrl+C
echo ============================================================
echo   Launching headless Godot ENet server on port %PORT% ...
echo ============================================================

"%GODOT%" --headless --path . -- --server --port=%PORT% --bots=%BOTS%
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" echo [ERROR] Godot exited with code %RC% (is port %PORT% already in use?)
exit /b %RC%
