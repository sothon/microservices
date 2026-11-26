@echo off
setlocal EnableExtensions EnableDelayedExpansion

set "SCRIPT_DIR=%~dp0"
for %%I in ("%SCRIPT_DIR%..") do set "PROJECT_ROOT=%%~fI"

set "SERVICES=configserver accounts loans cards"
set "PARALLEL=0"
set "PUSH=0"
set "ARGS="

rem ============================================
rem Parse arguments
rem ============================================

for %%A in (%*) do (
    if /I "%%A"=="--parallel" (
        set "PARALLEL=1"
    ) else if /I "%%A"=="-p" (
        set "PARALLEL=1"
    ) else if /I "%%A"=="--push" (
        set "PUSH=1"
    ) else (
        set "ARGS=!ARGS! %%A"
    )
)

if not "!ARGS!"=="" (
    set "SERVICES=!ARGS!"
)

set "ACTION=built"
if "!PUSH!"=="1" set "ACTION=built and pushed"

rem ============================================
rem Execute builds
rem ============================================

if "!PARALLEL!"=="1" (
    call :build_parallel
) else (
    call :build_sequential
)

exit /b %errorlevel%


rem ============================================
rem Get Docker image reference from pom.xml
rem ============================================

:image_ref

set "IMAGE_REF="

for /f "usebackq tokens=1,* delims=>" %%X in (`findstr /C:"<image>" "%PROJECT_ROOT%\%~1\pom.xml"`) do (
    set "IMAGE_REF=%%Y"
)

set "IMAGE_REF=%IMAGE_REF:</image>=%"
set "IMAGE_REF=!IMAGE_REF:${project.artifactId}=%~1!"

if not defined IMAGE_REF (
    echo ERROR: Cannot find Docker image reference for %~1
    exit /b 1
)

goto :eof


rem ============================================
rem Sequential build
rem ============================================

:build_sequential

for %%S in (%SERVICES%) do (

    echo.
    echo ==^> Building image for %%S

    pushd "%PROJECT_ROOT%\%%S"

    if errorlevel 1 (
        echo ERROR: Cannot access %%S
        exit /b 1
    )

    call mvn compile jib:dockerBuild

    if errorlevel 1 (
        popd
        echo ERROR: Build failed for %%S
        exit /b 1
    )

    popd

    if "!PUSH!"=="1" (

        call :image_ref %%S

        if errorlevel 1 exit /b 1

        echo ==^> Pushing !IMAGE_REF!

        docker push "!IMAGE_REF!"

        if errorlevel 1 (
            echo ERROR: Push failed for %%S
            exit /b 1
        )
    )
)

echo.
echo ==^> All images %ACTION% successfully: %SERVICES%

exit /b 0


rem ============================================
rem Parallel build
rem ============================================

:build_parallel

set "LOG_DIR=%SCRIPT_DIR%.build-logs"

if not exist "%LOG_DIR%" mkdir "%LOG_DIR%"

rem Remove previous build status files

for %%S in (%SERVICES%) do (
    if exist "%LOG_DIR%\%%S.done" del "%LOG_DIR%\%%S.done"
)

rem Generate and start worker scripts

for %%S in (%SERVICES%) do (

    if "!PUSH!"=="1" (
        call :image_ref %%S
        if errorlevel 1 exit /b 1
    )

    rem Generate worker script

    > "%LOG_DIR%\%%S.worker.cmd" (
        echo @echo off
        echo cd /d "%PROJECT_ROOT%\%%S"
        echo call mvn compile jib:dockerBuild ^> "%LOG_DIR%\%%S.log" 2^>^&1
        echo if errorlevel 1 goto :failed
        if "!PUSH!"=="1" (
            echo docker push "!IMAGE_REF!" ^>^> "%LOG_DIR%\%%S.log" 2^>^&1
            echo if errorlevel 1 goto :failed
        )
        echo echo 0 ^> "%LOG_DIR%\%%S.done"
        echo exit /b 0
        echo :failed
        echo echo 1 ^> "%LOG_DIR%\%%S.done"
        echo exit /b 1
    )

    echo ==^> Starting build for %%S
    echo     Log: .build-logs\%%S.log

    start "build-%%S" /B "%ComSpec%" /D /S /C ""%LOG_DIR%\%%S.worker.cmd""
)

rem ============================================
rem Wait for all workers
rem ============================================

:waitloop

set "PENDING=0"

for %%S in (%SERVICES%) do (
    if not exist "%LOG_DIR%\%%S.done" (
        set "PENDING=1"
    )
)

if "!PENDING!"=="1" (
    timeout /t 2 /nobreak >nul
    goto waitloop
)

rem ============================================
rem Check build results
rem ============================================

set "FAILED="

for %%S in (%SERVICES%) do (

    set "RESULT="

    set /p RESULT=<"%LOG_DIR%\%%S.done"

    if not "!RESULT!"=="0" (
        set "FAILED=!FAILED! %%S"
    )
)

if "!FAILED!"=="" (
    echo.
    echo ==^> All images %ACTION% successfully: %SERVICES%
    exit /b 0
) else (
    echo.
    echo ==^> Build FAILED for:!FAILED!
    echo     See logs in "%LOG_DIR%" for details
    exit /b 1
)
