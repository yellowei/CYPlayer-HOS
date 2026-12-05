# Device-only HAR (2026-12-05) — the distribution packer.
#
#   ./scripts/pack.ps1                      # arm64-v8a only, into dist/cyplayer-arm64.har
#   ./scripts/pack.ps1 -Abi arm64-v8a,x86_64  # keep everything (a no-op copy)
#   ./scripts/pack.ps1 -Har <path> -Out <path>
#
# WHY.  The module builds two ABIs because this repo's test device is an x86_64 emulator.
# A consumer never runs x86_64: the measured HAR payload is 40.95 MB unpacked, of which
# libs/x86_64/libcyplayer_native.so is 22.18 MB and libs/arm64-v8a/... is 19.39 MB —
# everything else is 0.35 MB.  Shipping both means every phone app carries ~22 MB of
# emulator code; the fixture's HAP measured 42.08 MB for that reason.
#
# HOW.  The .har is a gzipped tar (magic 1f 8b — not a zip), so the trim is a repack, not
# a rebuild: gunzip, drop the ABI dirs the target does not need, tar+gzip again with the
# same `package/` root.  No tracked build file is rewritten, so the emulator build keeps
# working exactly as before.
#
# WHAT THIS DOES NOT PROVE.  The emulator cannot run an arm64-only HAP, so the trimmed
# artifact is verified at build time (ohpm install + assembleHap accept it, and the HAP's
# libs/ contains one ABI) and on a real device, not here.
$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent $PSScriptRoot
$har = if ($args.Count -ge 1 -and $args[0]) { $args[0] } else { Join-Path $root 'cyplayer\build\default\outputs\default\cyplayer.har' }
$out = if ($args.Count -ge 2 -and $args[1]) { $args[1] } else { Join-Path $root 'dist\cyplayer-arm64.har' }
$keep = if ($args.Count -ge 3 -and $args[2]) { $args[2].Split(',') } else { @('arm64-v8a') }

if (-not (Test-Path -LiteralPath $har)) {
    throw "HAR not found: $har — run scripts/build.ps1 first"
}
$before = (Get-Item -LiteralPath $har).Length
$tmp = Join-Path $env:TEMP ('cypack_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

try {
    # 1. gunzip (.har is a gzipped tar — ZipFile cannot open it)
    $tarPath = Join-Path $tmp 'in.tar'
    $in = [System.IO.File]::OpenRead((Resolve-Path -LiteralPath $har))
    try {
        $gz = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
        try {
            $fs = [System.IO.File]::Create($tarPath)
            try { $gz.CopyTo($fs) } finally { $fs.Dispose() }
        } finally { $gz.Dispose() }
    } finally { $in.Dispose() }

    # 2. untar (bsdtar ships with Windows 10+)
    $x = Join-Path $tmp 'x'
    New-Item -ItemType Directory -Force -Path $x | Out-Null
    & tar -xf $tarPath -C $x
    if ($LASTEXITCODE -ne 0) { throw "tar -xf failed ($LASTEXITCODE)" }

    # 3. drop the ABIs the target does not need
    $libs = Join-Path $x 'package\libs'
    $dropped = @()
    if (Test-Path -LiteralPath $libs) {
        Get-ChildItem -LiteralPath $libs -Directory | ForEach-Object {
            if ($keep -notcontains $_.Name) {
                $mb = ((Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB
                $dropped += [pscustomobject]@{ Abi = $_.Name; MB = [math]::Round($mb, 2) }
                Remove-Item -LiteralPath $_.FullName -Recurse -Force
            }
        }
    }
    Get-ChildItem -LiteralPath $libs -Directory | ForEach-Object {
        $mb = ((Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB
        Write-Host ("keep {0,-12} {1,7:N2} MB" -f $_.Name, $mb)
    }
    $dropped | ForEach-Object { Write-Host ("drop {0,-12} {1,7:N2} MB" -f $_.Abi, $_.MB) }

    # 4. tar+gzip again, same `package/` root
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $out) | Out-Null
    & tar -czf $out -C $x package
    if ($LASTEXITCODE -ne 0) { throw "tar -czf failed ($LASTEXITCODE)" }
}
finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

$after = (Get-Item -LiteralPath $out).Length
Write-Host ("har: {0:N2} MB -> {1:N2} MB ({2:N1}% smaller)" -f ($before / 1MB), ($after / 1MB), (100 * (1 - $after / $before)))
Write-Host "out: $out" -ForegroundColor Green
