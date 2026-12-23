# Regenerate the REAL-footage 4K60 HEVC bed source (player side).  The trimmed clip is
# COMMITTED (tests/beds/media/bbb-4k60-hevc.mp4, 48.7 MB — test resources <=100 MB live in
# git, 2026-12-23 rule); a fresh clone needs NO download.  This script is provenance /
# regeneration only: it re-fetches the upstream and re-trims when the clip is missing or
# -Force is given.
#
# Source: Big Buck Bunny, (c) 2008 Blender Foundation / www.bigbuckbunny.org, CC-BY 3.0.
# The PlayReady project's clear test stream: HEVC Main10, 3840x2160, 60 fps, ~24 Mbps
# (the bitrate class of the consumer FTP sample that proved single-thread cannot carry 4K60).
# Full file ~328 MB; we trim the first ~10 s by STREAM COPY (tests/beds/trim4k60.py) —
# no re-encode: the packets are the real encoder's output.
#
#   pwsh tests/beds/get-media.ps1            # skip when the committed clip is present
#   pwsh tests/beds/get-media.ps1 -Force     # re-download + re-trim (regeneration)
#   pwsh tests/beds/start-bed.ps1 up         # serve it (ftp/smb mount media; sftp cp)
#
# Needs python on PATH for regeneration (a venv with PyAV is created under scratch/beds-venv
# on first run; the ladder venv scratch/ladder/venv is reused when present).
param([switch] $Force)
$ErrorActionPreference = 'Stop'
$beds = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $beds '..\..')).Path
$trimmed = Join-Path $beds 'media\bbb-4k60-hevc.mp4'
$full = Join-Path $repo 'scratch\bbb-4k60-hevc-full.mp4'
$url = 'https://test.playready.microsoft.com/media/profficialsite/bbb-3840x2160-cfg02-frag-24mbps.mp4'
$expectBytes = 343587771

if ((Test-Path $trimmed) -and -not $Force) {
  Write-Host "committed clip present: $trimmed — nothing to do (-Force to regenerate)"
  exit 0
}

if (-not (Test-Path $full) -or (Get-Item $full).Length -ne $expectBytes) {
  Write-Host "downloading $url (~328 MB) ..."
  curl.exe -sS -o $full $url
  if ($LASTEXITCODE -ne 0) { throw 'download failed' }
}
if ((Get-Item $full).Length -ne $expectBytes) { throw 'download size mismatch — retry' }

$py = Join-Path $repo 'scratch\ladder\venv\Scripts\python.exe'
if (-not (Test-Path $py)) {
  $venv = Join-Path $repo 'scratch\beds-venv'
  $py = Join-Path $venv 'Scripts\python.exe'
  if (-not (Test-Path $py)) {
    python -m venv $venv
    & $py -m pip install --quiet av
  }
}
& $py (Join-Path $beds 'trim4k60.py')
if ($LASTEXITCODE -ne 0) { throw 'trim failed' }
Write-Host 'done — run tests/beds/start-bed.ps1 up to serve it'