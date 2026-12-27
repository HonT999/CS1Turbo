@echo off
tasklist /FI "IMAGENAME eq LosslessScaling.exe" 2>NUL | find /I "LosslessScaling.exe" >NUL
if errorlevel 1 (
    start "" /MIN "C:\Program Files (x86)\Steam\steamapps\common\Lossless Scaling\LosslessScaling.exe"
    timeout /t 2 /nobreak >NUL
)
%*
