# Fresh-machine doctor — what this PC needs before the clone can build, test and run the demo.
#
#   pwsh scripts/doctor.ps1
#
# Every line names ONE dependency, where it was found (or what to install / where the override
# goes).  Exit 0 = ready to work (warnings allowed), exit 1 = at least one required item missing.
#
# Required (build + emulator demo):
#   - DevEco Studio (SDK + jbr + node + ohpm + hvigor all live under it; DEVECO_HOME overrides
#     the default C:\Program Files\Huawei\DevEco Studio — the same variable build.ps1 reads)
#   - hdc on PATH (DevEco's sdk\default\openharmony\toolchains, or command-line-tools's copy)
#   - git
# Required for the protocol bed (tests/beds/start-bed.ps1) — only when running the FTP/SFTP/SMB
# tests or the demo's 真实 4K60 source:
#   - Docker CLI + a running daemon
# Optional:
#   - python (fixture regeneration only: tests/ladder/gen.py, tests/beds/get-media.ps1 -Force)
#   - signing.local.json (only for an installable demo HAP on a real device / release signing;
#     absent → unsigned build, which is fine for the HAR and the emulator)
#
# The repo carries everything else a new clone needs: oh-package-lock.json5 (ohpm install runs
# in build.ps1), the codec-ladder fixtures, the golden fixtures, the bed keys, and the 48.7 MB
# real 4K60 source (tests/beds/media, committed on purpose — the ≤100 MB rule).

$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent $PSScriptRoot
$deveco = if ($env:DEVECO_HOME) { $env:DEVECO_HOME } else { 'C:\Program Files\Huawei\DevEco Studio' }

$script:missing = 0
$script:found = 0

function Line([string] $status, [string] $name, [string] $detail) {
    $tag = switch ($status) {
        'ok'   { '[ OK ]'; $script:found++ }
        'fail' { '[FAIL]'; $script:missing++ }
        'warn' { '[WARN]' }
        default { '[INFO]' }
    }
    Write-Host ("{0} {1,-22} {2}" -f $tag, $name, $detail)
}

function CheckFile([string] $name, [string] $path, [string] $hint, [switch] $Optional) {
    if (Test-Path -LiteralPath $path) {
        Line 'ok' $name $path
    } elseif ($Optional) {
        Line 'warn' $name ("missing: {0}" -f $hint)
    } else {
        Line 'fail' $name ("missing: {0} — {1}" -f $path, $hint)
    }
}

Write-Host "CYPlayer-HOS doctor — repo: $root"
Write-Host ''

Write-Host '— DevEco Studio / toolchain —'
if (Test-Path -LiteralPath $deveco) {
    Line 'ok' 'DEVECO_HOME' $deveco
} else {
    Line 'fail' 'DEVECO_HOME' ("missing: {0} — install DevEco Studio there or set DEVECO_HOME" -f $deveco)
}
CheckFile 'jbr (java)' (Join-Path $deveco 'jbr\bin\java.exe') 'comes with DevEco Studio'
CheckFile 'node' (Join-Path $deveco 'tools\node\node.exe') 'comes with DevEco Studio'
CheckFile 'ohpm' (Join-Path $deveco 'tools\ohpm\bin\ohpm.bat') 'comes with DevEco Studio'
CheckFile 'hvigorw' (Join-Path $deveco 'tools\hvigor\bin\hvigorw.js') 'comes with DevEco Studio'
CheckFile 'SDK' (Join-Path $deveco 'sdk') 'Open DevEco Studio → SDK Manager once'

$hdcCmd = Get-Command hdc -ErrorAction SilentlyContinue
$hdcBundled = Join-Path $deveco 'sdk\default\openharmony\toolchains\hdc.exe'
if ($hdcCmd) {
    Line 'ok' 'hdc' $hdcCmd.Source
} elseif (Test-Path -LiteralPath $hdcBundled) {
    Line 'warn' 'hdc' ("not on PATH; bundled copy at {0} — add that dir to PATH" -f $hdcBundled)
} else {
    Line 'fail' 'hdc' 'missing — install the SDK toolchains (or Huawei command-line-tools) and put hdc on PATH'
}

$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if ($gitCmd) { Line 'ok' 'git' $gitCmd.Source } else { Line 'fail' 'git' 'missing — install Git for Windows' }

Write-Host ''
Write-Host '— Docker (protocol bed: tests/beds/start-bed.ps1) —'
$dockerCmd = Get-Command docker -ErrorAction SilentlyContinue
if (-not $dockerCmd) {
    Line 'fail' 'docker' 'missing — install Docker Desktop (needed for the FTP/SFTP/SMB protocol tests and the real 4K60 demo source)'
} else {
    $ver = & docker info --format '{{.ServerVersion}}' 2>$null
    if ($LASTEXITCODE -eq 0 -and $ver) {
        Line 'ok' 'docker' ("{0} (daemon {1})" -f $dockerCmd.Source, $ver)
    } else {
        Line 'fail' 'docker' ("CLI at {0}, but the daemon is not answering — start Docker Desktop" -f $dockerCmd.Source)
    }
}

Write-Host ''
Write-Host '— Optional —'
$pyCmd = Get-Command python -ErrorAction SilentlyContinue
if ($pyCmd) {
    Line 'info' 'python' ("{0} (fixture regeneration only)" -f $pyCmd.Source)
} else {
    Line 'info' 'python' 'absent — fine; needed only to regenerate fixtures (tests/ladder/gen.py, tests/beds/get-media.ps1 -Force)'
}
$signFile = Join-Path $root 'signing.local.json'
if (Test-Path -LiteralPath $signFile) {
    Line 'info' 'signing' ("{0} present — build.ps1 loads it into CYP_SIGN_*" -f $signFile)
} else {
    Line 'info' 'signing' 'signing.local.json absent — unsigned build (fine for HAR + emulator; see signing.local.example.json for device installs)'
}

Write-Host ''
Write-Host '— Devices (informational) —'
if ($hdcCmd) {
    $targets = & hdc list targets 2>$null | Where-Object { $_ -and $_ -ne '[Empty]' }
    if ($targets) {
        foreach ($t in $targets) { Line 'info' 'target' $t.Trim() }
    } else {
        Line 'info' 'target' 'none online — start the emulator (DevEco Device Manager) or plug in a device'
    }
} else {
    Line 'info' 'target' 'skipped (no hdc)'
}

Write-Host ''
if ($script:missing -gt 0) {
    Write-Host ("NOT READY — {0} required item(s) missing, {1} found." -f $script:missing, $script:found) -ForegroundColor Red
    Write-Host 'Fix the [FAIL] lines above, then run this script again.'
    exit 1
}
Write-Host ("READY — {0} checks passed." -f $script:found) -ForegroundColor Green
Write-Host ''
Write-Host 'Next steps (see README “换一台电脑”):'
Write-Host '  1. ./scripts/build.ps1 test               # ohpm install + HAR + demo HAP + test HAPs'
Write-Host '  2. pwsh tests/beds/start-bed.ps1 up      # docker bed: ftp 2121 / sftp 2222 / smb 4445'
Write-Host '  3. hdc list targets                      # emulator (127.0.0.1:5555) or a device'
Write-Host '  4. hdc -t <target> install -r entry/build/default/outputs/default/entry-default-signed.hap'
Write-Host '     then open the app → 4K 专项测试 (or any demo page)'
exit 0