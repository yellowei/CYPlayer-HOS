# Split HAR packer (split-cyffmpeg-engine, task 5.2) — produces the two publishable artifacts.
#
#   ./scripts/pack.ps1
#
#   dist/cyplayer.har        — the player package, PASSTHROUGH.  It carries no .so: the engine's
#                             .so belongs to cyffmpeg, and the player package is the light half
#                             (UI + state machine + kernel A + the registry).  Nothing to trim.
#   dist/cyffmpeg-dual.har   — the engine package, DUAL-ABI (arm64-v8a + x86_64), the PUBLISH form.
#                             The .so IS the payload (libs/<abi>/libcyffmpeg.so).  Shipping both
#                             ABIs means a phone app AND an emulator consumer both work straight
#                             from the registry; the cost is the x86_64 .so (~10 MB) riding along.
#
# WHY the trim is a repack, not a rebuild.  The .har is a gzipped tar (magic 1f 8b — not a zip),
# so the trim is gunzip -> drop the ABI dirs -> tar+gzip again with the same `package/` root.  No
# tracked build file is rewritten, so the emulator build keeps working exactly as before.
#
# WHAT THIS DOES NOT PROVE.  The emulator cannot run an arm64-only HAP, so the trimmed artifact
# is verified at build time (ohpm install + assembleHap accept it) and on a real device, not here.
$ErrorActionPreference = 'Continue'

$root = Split-Path -Parent $PSScriptRoot
$distDir = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $distDir | Out-Null

function Trim-Har {
    param([string]$Har, [string]$Out, [string[]]$Keep, [hashtable]$RewriteDeps, [hashtable]$Inject)
    if (-not (Test-Path -LiteralPath $Har)) { throw "HAR not found: $Har — run scripts/build.ps1 first" }
    $before = (Get-Item -LiteralPath $Har).Length
    $tmp = Join-Path $env:TEMP ('cypack_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        # 1. gunzip (.har is a gzipped tar — ZipFile cannot open it)
        $tarPath = Join-Path $tmp 'in.tar'
        $in = [System.IO.File]::OpenRead((Resolve-Path -LiteralPath $Har))
        try {
            $gz = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
            try { $fs = [System.IO.File]::Create($tarPath); try { $gz.CopyTo($fs) } finally { $fs.Dispose() } }
            finally { $gz.Dispose() }
        } finally { $in.Dispose() }

        # 2. untar (bsdtar ships with Windows 10+)
        $x = Join-Path $tmp 'x'
        New-Item -ItemType Directory -Force -Path $x | Out-Null
        & tar -xf $tarPath -C $x
        if ($LASTEXITCODE -ne 0) { throw "tar -xf failed ($LASTEXITCODE)" }

        # 2b. inject docs into the package/ root — hvigor's HAR carries LICENSE but not
        # README/CHANGELOG; the engine package's three-piece set should ship together (6.2).
        if ($Inject) {
            foreach ($k in $Inject.Keys) {
                Copy-Item -LiteralPath $Inject[$k] -Destination (Join-Path $x ('package\' + $k)) -Force
            }
        }

        # 3. drop the ABIs the target does not need
        $libs = Join-Path $x 'package\libs'
        $dropped = @()
        if (Test-Path -LiteralPath $libs) {
            Get-ChildItem -LiteralPath $libs -Directory | ForEach-Object {
                if ($Keep -notcontains $_.Name) {
                    $mb = ((Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB
                    $dropped += [pscustomobject]@{ Abi = $_.Name; MB = [math]::Round($mb, 2) }
                    Remove-Item -LiteralPath $_.FullName -Recurse -Force
                }
            }
        }
        Get-ChildItem -LiteralPath $libs -Directory | ForEach-Object {
            $mb = ((Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB
            Write-Host ("  keep {0,-12} {1,7:N2} MB" -f $_.Name, $mb)
        }
        $dropped | ForEach-Object { Write-Host ("  drop {0,-12} {1,7:N2} MB" -f $_.Abi, $_.MB) }

        # 3b. rewrite dependency entries — a repo-local file: path only resolves inside the
        # player repo; in a consumer's oh_modules the same path resolves against the .ohpm
        # cache layout, where the sibling never exists (measured 2026-12-14: cyffmpeg's
        # "file:../cyplayer" died there).  A version spec lets ohpm dedupe against the
        # player package the consumer already installed (key-match).
        if ($RewriteDeps) {
            $pkgJson = Join-Path $x 'package\oh-package.json5'
            if (-not (Test-Path -LiteralPath $pkgJson)) { throw "oh-package.json5 not found inside $Har" }
            $txt = [System.IO.File]::ReadAllText($pkgJson, [System.Text.Encoding]::UTF8)
            foreach ($k in $RewriteDeps.Keys) {
                $pattern = '("' + [regex]::Escape($k) + '"\s*:\s*)"[^"]*"'
                $txt = [regex]::Replace($txt, $pattern, ('${1}"' + $RewriteDeps[$k] + '"'))
            }
            [System.IO.File]::WriteAllText($pkgJson, $txt, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host ("  rewrite deps: " + (($RewriteDeps.Keys) -join ', '))
        }

        # 4. tar+gzip again, same `package/` root
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Out) | Out-Null
        & tar -czf $Out -C $x package
        if ($LASTEXITCODE -ne 0) { throw "tar -czf failed ($LASTEXITCODE)" }
    }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    $after = (Get-Item -LiteralPath $Out).Length
    Write-Host ("  {0}: {1:N2} MB -> {2:N2} MB" -f (Split-Path -Leaf $Har), ($before / 1MB), ($after / 1MB)) -ForegroundColor Green
}

# 1. cyplayer.har — passthrough (the player package is .so-free; nothing to trim)
$cyplayerHar = Join-Path $root 'cyplayer\build\default\outputs\default\cyplayer.har'
if (-not (Test-Path -LiteralPath $cyplayerHar)) {
    throw "cyplayer.har not found: $cyplayerHar — run scripts/build.ps1 first"
}
$cyplayerOut = Join-Path $distDir 'cyplayer.har'
Copy-Item -LiteralPath $cyplayerHar -Destination $cyplayerOut -Force
Write-Host ("cyplayer.har -> dist/cyplayer.har (passthrough, {0:N2} MB)" -f ((Get-Item -LiteralPath $cyplayerOut).Length / 1MB)) -ForegroundColor Green

# 1b. cyhwdecode.har — the standalone hardware decode package (fix-4k-hevc-playback).  It is NOT
# part of cyffmpeg's HAR: the engine loads libcyhwdecode.so at runtime via dlopen, so consumers
# install @cy/harmonyos-hwdecode alongside the engine (the demo's oh-package.json5 does the
# same in-repo).  Publish form: both ABIs kept, README/CHANGELOG injected (hvigor's HAR carries
# LICENSE but not the other two — same rule as the engine package; ohpm publish requires all
# three non-empty).  No dependency rewrite: its only dep is the in-package .so types path.
$hwdecodeHar = Join-Path $root 'cyhwdecode\build\default\outputs\default\cyhwdecode.har'
$hwdecodeDocs = @{ 'README.md' = (Join-Path $root 'cyhwdecode\README.md')
                   'CHANGELOG.md' = (Join-Path $root 'cyhwdecode\CHANGELOG.md') }
Trim-Har -Har $hwdecodeHar -Out (Join-Path $distDir 'cyhwdecode.har') `
         -Keep @('arm64-v8a','x86_64') -Inject $hwdecodeDocs

# The engine's player dependency must be rewritten for the consumer context: in the repo it
# is "file:../cyplayer" (a sibling folder), but inside a consumer's oh_modules the same
# relative path resolves against the .ohpm cache layout, where the sibling never exists.
# Pointing it straight at the consumer's libs/cyplayer.har (six levels up from the engine's
# oh-package.json5 inside the cache) makes ohpm fetch the real artifact.
$depRewrite = @{
    '@cy/harmonyos-player'   = 'file:../../../../../../libs/cyplayer.har'
    '@cy/harmonyos-hwdecode' = 'file:../../../../../../libs/cyhwdecode.har'
}

# The PUBLISH form needs a version spec, not a local path — ohpm rejects a local (file:)
# dependency in a released package ("Local dependency cannot be configured in the package
# during release", measured 2026-12-17).  The arm64 artifact is the publish/device form, so it
# depends on the player package by version; the dual-ABI artifact stays the fixture form (file:
# rewrite, because the fixture consumes it straight from libs/ with no registry).
$depRewritePublish = @{
    '@cy/harmonyos-player'   = '^1.0.0'
    '@cy/harmonyos-hwdecode' = '^1.0.0'
}

# The engine package's three-piece set ships together (6.2): hvigor's HAR carries LICENSE but
# not README/CHANGELOG, so inject them into the package/ root at pack time.
$docsInject = @{ 'README.md' = (Join-Path $root 'cyffmpeg\README.md')
                 'CHANGELOG.md' = (Join-Path $root 'cyffmpeg\CHANGELOG.md') }

# 2. cyffmpeg.har — two artifacts from the same source, BOTH now dual-ABI.  They differ only in
# the player dependency: the PUBLISH form carries a version spec (ohpm rejects a file: local dep in
# a released package), the FIXTURE form keeps the file: rewrite so it resolves the sibling player
# with no registry.  The publish form ships both ABIs so an emulator consumer works off the
# registry too (the x86_64 emulator refuses an arm64-only HAP — measured 2026-12-14, install
# error 9568347 "Abi type does not match"); the cost is the x86_64 .so (~10 MB) riding along.
Trim-Har -Har (Join-Path $root 'cyffmpeg\build\default\outputs\default\cyffmpeg.har') `
         -Out (Join-Path $distDir 'cyffmpeg-dual.har') -Keep @('arm64-v8a','x86_64') -RewriteDeps $depRewritePublish -Inject $docsInject
Trim-Har -Har (Join-Path $root 'cyffmpeg\build\default\outputs\default\cyffmpeg.har') `
         -Out (Join-Path $distDir 'cyffmpeg.har') -Keep @('arm64-v8a','x86_64') -RewriteDeps $depRewrite -Inject $docsInject

Write-Host "out: dist/cyplayer.har + dist/cyhwdecode.har + dist/cyffmpeg-dual.har + dist/cyffmpeg.har" -ForegroundColor Green
