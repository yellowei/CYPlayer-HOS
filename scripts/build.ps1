# CI build entry (task 5.4) — the measured recipe, encoded.
#
#   ./scripts/build.ps1          # HAR + demo HAP
#   ./scripts/build.ps1 test     # + the on-device test HAP
#
# The two facts this script exists to pin (both measured, both in the design's
# pitfalls list — design.md 打包那一步 / 踩过的坑):
#   1. PackageHap calls BARE `java`; the Oracle javapath stub resolves the real
#      JRE through a registry key it may not have and dies with "could not find
#      java.dll".  JAVA_HOME does not fix it (the stub never reads it).  The fix
#      is DevEco's jbr\bin FIRST on PATH so bare `java` hits a real JDK.
#   2. DEVECO_SDK_HOME must point at the SDK; and ohpm install must have run at
#      least once before the HAR dependency resolves (the script does it).
#
# On a machine without DevEco at this path, set DEVECO_HOME to its install dir.

# NOT 'Stop': hvigor/ohpm write WARNINGS to stderr, and PowerShell's EAP wraps
# native stderr into an ErrorRecord under Stop (the pitfall design.md records for
# `2>&1` on native exes).  Each step checks $LASTEXITCODE explicitly instead.
$ErrorActionPreference = 'Continue'

$deveco = if ($env:DEVECO_HOME) { $env:DEVECO_HOME } else { 'C:\Program Files\Huawei\DevEco Studio' }
$env:DEVECO_SDK_HOME = Join-Path $deveco 'sdk'
$env:PATH = (Join-Path $deveco 'jbr\bin') + ';' + (Join-Path $deveco 'tools\node') + ';' + $env:PATH

$node    = Join-Path $deveco 'tools\node\node.exe'
$hvigorw = Join-Path $deveco 'tools\hvigor\bin\hvigorw.js'
$ohpm    = Join-Path $deveco 'tools\ohpm\bin\ohpm.bat'   # PowerShell needs the .bat form
$root    = Split-Path -Parent $PSScriptRoot

Push-Location $root
try {
    & $ohpm install
    if ($LASTEXITCODE -ne 0) { throw "ohpm install failed ($LASTEXITCODE)" }

    & $node $hvigorw --mode module -p product=default assembleHar --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "assembleHar failed ($LASTEXITCODE)" }

    & $node $hvigorw --mode module -p product=default assembleHap --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "assembleHap failed ($LASTEXITCODE)" }

    if ($args[0] -eq 'test') {
        & $node $hvigorw --mode module -p module=cyplayer@ohosTest genOnDeviceTestHap --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "genOnDeviceTestHap failed ($LASTEXITCODE)" }
    }
    Write-Host 'BUILD OK' -ForegroundColor Green
}
finally {
    Pop-Location
}
