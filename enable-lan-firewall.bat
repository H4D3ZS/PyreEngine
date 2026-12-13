@echo off
:: PyreEngine — One-Click Windows Firewall Allow Rule for LAN + Tailscale (TCP 8080, Private Profile)
:: Automatically elevates via UAC when double-clicked.
net session >nul 2>&1
if %errorlevel% neq 0 (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo Opening Windows Firewall TCP 8080 (Private profile: LAN + Tailscale)...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "Get-NetFirewallRule -DisplayName 'PyreEngine TCP 8080' -ErrorAction SilentlyContinue | Remove-NetFirewallRule;" ^
  "New-NetFirewallRule -DisplayName 'PyreEngine TCP 8080' -Direction Inbound -Protocol TCP -LocalPort 8080 -Profile Private -Action Allow | Format-Table DisplayName, Profile, Enabled, Action -AutoSize"

echo.
echo Done! Your MacBook Air M1 / LAN / Tailscale devices can now reach port 8080.
pause
