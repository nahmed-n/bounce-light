@echo off
rem Builds out\compare.exe and out\compare_bvh.exe with Microsoft's C++ Build Tools.
rem Keep this folder somewhere with a short path: the tools fail past about 260 characters.
setlocal
set "PATH=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer;%PATH%"
for /f "usebackq delims=" %%i in (`vswhere.exe -latest -products * -property installationPath`) do set "VS=%%i"
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
if not exist "%~dp0out" mkdir "%~dp0out"
pushd "%~dp0out"
cl /nologo /std:c++17 /O2 /fp:precise /EHsc /W4 "..\tests\compare.cpp" /Fe:compare.exe
if not errorlevel 1 cl /nologo /std:c++17 /O2 /fp:precise /EHsc /W4 "..\tests\compare_bvh.cpp" /Fe:compare_bvh.exe
if not errorlevel 1 cl /nologo /std:c++17 /O2 /fp:precise /EHsc /W4 "..\tests\compare_thickness.cpp" /Fe:compare_thickness.exe
if not errorlevel 1 cl /nologo /std:c++17 /O2 /fp:precise /EHsc /W4 "..\tests\compare_reflect.cpp" /Fe:compare_reflect.exe
set "RESULT=%ERRORLEVEL%"
popd
exit /b %RESULT%
