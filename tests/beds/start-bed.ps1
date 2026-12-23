# The protocol test bed — whoever runs the suite starts it locally (2026-12-23 rule;
# the old Mac bed at 192.168.50.20 is retired).  Three containers, test credentials only:
#
#   cyplayer-bed-ftp   fauria/vsftpd     host 2121 -> 21   cyp / cyp-pass   root = golden.mp4
#   cyplayer-bed-sftp  atmoz/sftp:alpine host 2222 -> 22   cyp / cyp-pass   /golden.mp4
#   cyplayer-bed-smb   dperson/samba     host 4445 -> 445  cyp / cyp-pass   share "share"
#
# REUSE, not churn (2026-12-23 rule): `up` starts the existing containers and only creates
# what is missing; `down` STOPS them, never removes.  A container is recreated only when its
# own layout changed (media dir or PASV address, tracked as container labels) or -Recreate.
#
# The served media dir is tests/beds/media — ONLY the fixtures the protocol cases open:
# golden.mp4 (the script's copy from rawfile, untracked) and bbb-4k60-hevc.mp4 (the real
# 4K60 source, COMMITTED — test resources <=100 MB live in git, 2026-12-23 rule).
# Mounting the whole rawfile buried the fixture among ~40 unrelated files (the "hard to
# find" complaint); don't do that again.
#
# SMB rides 4445, NOT 445: Windows' own SMB service owns 445 and cannot be displaced;
# smbp:// carries host:port (parse_smbp keeps the port attached, libsmb2 connects to it).
#
# Usage (repo root or anywhere):
#   pwsh tests/beds/start-bed.ps1 up                              # emulator (PASV 10.0.2.2)
#   pwsh tests/beds/start-bed.ps1 up -PasvAddress 192.168.50.220  # real device on the LAN
#   pwsh tests/beds/start-bed.ps1 down                            # stop, keep for reuse
#   pwsh tests/beds/start-bed.ps1 up -Recreate                    # explicit full rebuild
#
# Measured traps this script encodes (docs/integration.md, 协议测试台节):
#   - fauria/vsftpd defaults REVERSE_LOOKUP_ENABLE=YES: the reverse DNS lookup costs ~12 s
#     per connection and trips the SDK's 2 s network-open deadline.  NO -> ~130 ms.
#   - fauria's local_root is /home/vsftpd/$USER — mount the media at /home/vsftpd/cyp,
#     not /home/vsftpd.
#   - atmoz/sftp: a Windows bind mount as the chroot root fails sshd's ownership check
#     ("bad ownership or modes for chroot directory").  Keep /home/cyp container-local and
#     docker cp the fixture in; the host key must be keys/sftp_host_ed25519 — the test's
#     known_hosts hard-codes that public key (a throwaway test key, not a secret).
param(
  [ValidateSet('up', 'down')] [string] $Action = 'up',
  [string] $PasvAddress = '10.0.2.2',
  [switch] $Recreate
)
$ErrorActionPreference = 'Stop'
$beds = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $beds '..\..')).Path
$raw = Join-Path $repo 'cyplayer\src\ohosTest\resources\rawfile'
$media = Join-Path $beds 'media'
$names = @('cyplayer-bed-ftp', 'cyplayer-bed-sftp', 'cyplayer-bed-smb')

function Test-Exists([string] $n) {
  return [bool](docker ps -a --format '{{.Names}}' | Where-Object { $_ -eq $n })
}
function Test-Up([string] $n) {
  return [bool](docker ps --format '{{.Names}}' | Where-Object { $_ -eq $n })
}
function Get-BedLabel([string] $n, [string] $key) {
  if (-not (Test-Exists $n)) { return '' }
  $v = docker inspect $n --format "{{index .Config.Labels `"$key`"}}" 2>$null
  if ($LASTEXITCODE -ne 0) { return '' }
  return [string] $v
}

if ($Action -eq 'down') {
  $present = @($names | Where-Object { Test-Exists $_ })
  if ($present.Count) { docker stop @present | Out-Null }
  Write-Host 'bed stopped (containers kept for reuse)'
  exit 0
}

if (-not (Test-Path (Join-Path $raw 'golden.mp4'))) { throw "fixture missing: $raw\golden.mp4" }

# Clean media dir: only what the protocol cases open.  Refresh when the fixture changes.
New-Item -ItemType Directory -Force $media | Out-Null
$src = Get-Item (Join-Path $raw 'golden.mp4')
$dst = Join-Path $media 'golden.mp4'
if (-not (Test-Path $dst) -or (Get-Item $dst).Length -ne $src.Length) {
  Copy-Item $src $dst -Force
}

# --- FTP ---------------------------------------------------------------------
$ftpStale = (Get-BedLabel 'cyplayer-bed-ftp' 'cyplayer-media') -ne $media -or
            (Get-BedLabel 'cyplayer-bed-ftp' 'cyplayer-pasv') -ne $PasvAddress
if ((Test-Exists 'cyplayer-bed-ftp') -and ($Recreate -or $ftpStale)) {
  Write-Host 'ftp bed layout changed — recreating (once)'
  docker rm -f cyplayer-bed-ftp | Out-Null
}
if (-not (Test-Exists 'cyplayer-bed-ftp')) {
  docker run -d --name cyplayer-bed-ftp -p 2121:21 -p 42000-42100:42000-42100 `
    --label "cyplayer-media=$media" --label "cyplayer-pasv=$PasvAddress" `
    -v "${media}:/home/vsftpd/cyp:ro" `
    -e FTP_USER=cyp -e FTP_PASS=cyp-pass `
    -e PASV_ADDRESS=$PasvAddress -e PASV_ADDR_RESOLVE=NO -e PASV_ENABLE=YES `
    -e PASV_MIN_PORT=42000 -e PASV_MAX_PORT=42100 `
    -e REVERSE_LOOKUP_ENABLE=NO fauria/vsftpd
  if ($LASTEXITCODE -ne 0) { throw 'ftp bed failed to start' }
} elseif (-not (Test-Up 'cyplayer-bed-ftp')) { docker start cyplayer-bed-ftp | Out-Null }

# --- SFTP (container-local chroot; fixture + fixed host key ensured in place) --
if ((Test-Exists 'cyplayer-bed-sftp') -and $Recreate) { docker rm -f cyplayer-bed-sftp | Out-Null }
if (-not (Test-Exists 'cyplayer-bed-sftp')) {
  docker run -d --name cyplayer-bed-sftp -p 2222:22 atmoz/sftp:alpine cyp:cyp-pass:1001:1001
  if ($LASTEXITCODE -ne 0) { throw 'sftp bed failed to start' }
  Start-Sleep 2
} elseif (-not (Test-Up 'cyplayer-bed-sftp')) {
  docker start cyplayer-bed-sftp | Out-Null
  Start-Sleep 2
}
docker exec cyplayer-bed-sftp test -f /home/cyp/golden.mp4
if ($LASTEXITCODE -ne 0) {
  docker cp $dst cyplayer-bed-sftp:/home/cyp/golden.mp4
  docker exec -u 0 cyplayer-bed-sftp sh -c 'chown root:root /home/cyp/golden.mp4; chmod 644 /home/cyp/golden.mp4'
}
# The real-footage 4K60 source — committed (<=100 MB rule); get-media.ps1 only regenerates it.
$real = Join-Path $media 'bbb-4k60-hevc.mp4'
if (Test-Path $real) {
  docker exec cyplayer-bed-sftp test -f /home/cyp/bbb-4k60-hevc.mp4
  if ($LASTEXITCODE -ne 0) {
    docker cp $real cyplayer-bed-sftp:/home/cyp/bbb-4k60-hevc.mp4
    docker exec -u 0 cyplayer-bed-sftp sh -c 'chown root:root /home/cyp/bbb-4k60-hevc.mp4; chmod 644 /home/cyp/bbb-4k60-hevc.mp4'
  }
}
$wantPub = (Get-Content (Join-Path $beds 'keys\sftp_host_ed25519.pub') -Raw).Trim()
$havePub = [string] (docker exec cyplayer-bed-sftp sh -c 'cat /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null')
if ($havePub.Trim() -ne $wantPub) {
  docker cp (Join-Path $beds 'keys\sftp_host_ed25519') cyplayer-bed-sftp:/etc/ssh/ssh_host_ed25519_key
  docker cp (Join-Path $beds 'keys\sftp_host_ed25519.pub') cyplayer-bed-sftp:/etc/ssh/ssh_host_ed25519_key.pub
  docker exec -u 0 cyplayer-bed-sftp sh -c 'chown root:root /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub; chmod 600 /etc/ssh/ssh_host_ed25519_key; chmod 644 /etc/ssh/ssh_host_ed25519_key.pub'
  docker restart cyplayer-bed-sftp | Out-Null
}

# --- SMB ---------------------------------------------------------------------
$smbStale = (Get-BedLabel 'cyplayer-bed-smb' 'cyplayer-media') -ne $media
if ((Test-Exists 'cyplayer-bed-smb') -and ($Recreate -or $smbStale)) {
  Write-Host 'smb bed layout changed — recreating (once)'
  docker rm -f cyplayer-bed-smb | Out-Null
}
if (-not (Test-Exists 'cyplayer-bed-smb')) {
  docker run -d --name cyplayer-bed-smb -p 4445:445 --label "cyplayer-media=$media" `
    -v "${media}:/share:ro" dperson/samba -n -u 'cyp;cyp-pass' -s 'share;/share;yes;yes;no;cyp'
  if ($LASTEXITCODE -ne 0) { throw 'smb bed failed to start' }
} elseif (-not (Test-Up 'cyplayer-bed-smb')) { docker start cyplayer-bed-smb | Out-Null }

Start-Sleep 3
docker ps --filter 'name=cyplayer-bed-' --format '{{.Names}}  {{.Status}}  {{.Ports}}'
Write-Host "bed up (PASV_ADDRESS=$PasvAddress); credentials cyp/cyp-pass; media=$media"