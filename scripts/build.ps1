# CI build entry (task 5.4) — the measured recipe, encoded.
#
#   ./scripts/build.ps1          # HAR + demo HAP (debug bytecode)
#   ./scripts/build.ps1 release  # the HAR in release mode (obfuscated bytecode, debug:false)
#   ./scripts/build.ps1 test     # + the on-device test HAP
#
# The release HAR is what a consumer should get: `buildMode=release` turns `debug` off in the
# packaged metadata and shrinks ets/modules.abc 179 KB -> 101 KB.  It does NOT shrink the .so
# (18.94 -> 18.90 MB) — that is code, not build settings.  The demo HAP stays debug on purpose:
# a release HAP would need its own signing story and the demo is not shipped.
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
#
# SIGNING (task 1.1) — build-profile.json5 carries no certificate paths on purpose.
# To get a SIGNED HAP, either export
#   CYP_SIGN_STORE_FILE / CYP_SIGN_STORE_PASSWORD / CYP_SIGN_KEY_ALIAS /
#   CYP_SIGN_KEY_PASSWORD / CYP_SIGN_PROFILE / CYP_SIGN_CERT_PATH
#   (optional: CYP_SIGN_SIGN_ALG, default SHA256withECDSA; CYP_SIGN_NAME, default "default")
# or drop a signing.local.json at the repo root (see signing.local.example.json) —
# this script loads it into the environment, and the project hvigorfile hands the
# whole set to hvigor as overrides.signingConfig.  Neither present = unsigned build,
# which is what a HAR wants and what any keyless machine gets.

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

# Machine-local signing material -> CYP_SIGN_* (variables already in the
# environment win, so CI can override the file).  Absent file: build unsigned.
$signingFile = Join-Path $root 'signing.local.json'
if (Test-Path -LiteralPath $signingFile) {
    $local = Get-Content -LiteralPath $signingFile -Raw | ConvertFrom-Json
    $fields = [ordered]@{
        storeFile     = 'CYP_SIGN_STORE_FILE'
        storePassword = 'CYP_SIGN_STORE_PASSWORD'
        keyAlias      = 'CYP_SIGN_KEY_ALIAS'
        keyPassword   = 'CYP_SIGN_KEY_PASSWORD'
        certpath      = 'CYP_SIGN_CERT_PATH'
        profile       = 'CYP_SIGN_PROFILE'
    }
    foreach ($k in $fields.Keys) {
        $v = $local.$k
        if ($v -and -not [Environment]::GetEnvironmentVariable($fields[$k])) {
            [Environment]::SetEnvironmentVariable($fields[$k], [string]$v)
        }
    }
    $state = if ($env:CYP_SIGN_STORE_FILE) { 'material loaded' } else { 'INCOMPLETE (missing storeFile)' }
    Write-Host "signing: signing.local.json — $state"
} else {
    Write-Host 'signing: none configured (artifacts will be unsigned)'
}

Push-Location $root
try {
    # The license texts have to travel INSIDE the HAR (build-and-package / 许可证统一:
    # "随包附...许可证清单"), but hvigor packs only the module's own resources — a file
    # sitting in cyplayer/LICENSES never reaches package/.  Mirror the canonical texts
    # into resources/rawfile/licenses on every build, so the shipped copy cannot drift
    # from the repo copy and nobody has to remember a manual step.
    $licDir = Join-Path $root 'cyplayer\src\main\resources\rawfile\licenses'
    New-Item -ItemType Directory -Force -Path $licDir | Out-Null
    Copy-Item -Path (Join-Path $root 'cyplayer\LICENSES\*.txt') -Destination $licDir -Force
    Copy-Item -Path (Join-Path $root 'cyplayer\THIRD_PARTY_LICENSES.md') -Destination $licDir -Force

    & $ohpm install
    if ($LASTEXITCODE -ne 0) { throw "ohpm install failed ($LASTEXITCODE)" }

    if ($args[0] -eq 'release') {
        & $node $hvigorw --mode module -p product=default -p buildMode=release assembleHar --no-daemon
    } else {
        & $node $hvigorw --mode module -p product=default assembleHar --no-daemon
    }
    if ($LASTEXITCODE -ne 0) { throw "assembleHar failed ($LASTEXITCODE)" }

    & $node $hvigorw --mode module -p product=default assembleHap --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "assembleHap failed ($LASTEXITCODE)" }

    if ($args[0] -eq 'test') {
        & $node $hvigorw --mode module -p module=cyplayer@ohosTest genOnDeviceTestHap --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "genOnDeviceTestHap failed ($LASTEXITCODE)" }
        # split-cyffmpeg-engine (task 3.3/5.1): the engine module's own test HAP — the engine
        # test module (cyffmpeg_test) runs kernel-B suites (shape, protocol, golden, render…).
        & $node $hvigorw --mode module -p module=cyffmpeg@ohosTest genOnDeviceTestHap --no-daemon
        if ($LASTEXITCODE -ne 0) { throw "cyffmpeg genOnDeviceTestHap failed ($LASTEXITCODE)" }
    }
    Write-Host 'BUILD OK' -ForegroundColor Green
}
finally {
    Pop-Location
}
