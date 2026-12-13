@echo off
powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0pyre.ps1" -Preset claude -Lan %*
