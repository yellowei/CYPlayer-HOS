# The protocol test bed — whoever runs the suite starts it locally (2026-12-23 rule;
# the old Mac bed at 192.168.50.20 is retired).  Three containers, test credentials only:
#
#   cyplayer-bed-ftp   fauria/vsftpd     host 2121 -> 21   cyp / cyp-pass   root = golden.mp4 et al.
#   cyplayer-bed-sftp  atmoz/sftp:alpine host 2222 -> 22   cyp / cyp-pass   /golden.mp4
#   cyplayer-bed-smb   dperson/samba     host 4445 -> 445  cyp / cyp-pass   share "share"
#
# SMB rides 4445, NOT 445: Windows' own SMB service owns 445 and cannot be displaced;
# smbp:// carries host:port (parse_smbp keeps the port attached, libsmb2 connects to it).
#
# Usage (repo root or anywhere):
#   pwsh tests/beds/start-bed.ps1 up                        # emulator bed (PASV answers 10.0.2.2)
#   pwsh tests/beds/start-bed.ps1 up -PasvAddress 192.168.50.220   # real device on the LAN
#   pwsh tests/beds/start-bed.ps1 down
#
# Measured traps this script encodes (docs/integration.md, 协议测试台节):
#   - fauria/vsftpd defaults REVERSE_LOOKUP_ENABLE=YES: the reverse DNS lookup costs ~12 s
#     per connection and trips the SDK's 2 s network-open deadline.  NO -> ~150 ms.
#   - fauria's local_root is /home/vsftpd/$USER — mount the media at /home/vsftpd/cyp,
#     not /home/vsftpd.
#   - atmoz/sftp: a Windows bind mount as the chroot root fails sshd's ownership check
#     ("bad ownership or modes for chroot directory").  Keep /home/cyp container-local and
#     docker cp the fixture in; the host key must be keys/sftp_host_ed25519 — the test's
#     known_hosts hard-codes that public key (a throwaway test key, not a secret).
param(
  [ValidateSet('up', 'down')] [string] $Action = 'up',
  [string] $PasvAddress = '10.0.2.2'
)
$ErrorActionPreference = 'Stop'
$beds = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $beds '..\..')).Path
$media = Join-Path $repo 'cyplayer\src\ohosTest\resources\rawfile'
$names = @('cyplayer-bed-ftp', 'cyplayer-bed-sftp', 'cyplayer-bed-smb')

if ($Action -eq 'down') {
  docker rm -f @names 2>$null | Out-Null
  Write-Host 'bed down'
  exit 0
}

if (-not (Test-Path (Join-Path $media 'golden.mp4'))) { throw "fixture missing: $media\golden.mp4" }
docker rm -f @names 2>$null | Out-Null   # idempotent re-up

docker run -d --name cyplayer-bed-ftp -p 2121:21 -p 42000-42100:42000-42100 `
  -v "${media}:/home/vsftpd/cyp:ro" `
  -e FTP_USER=cyp -e FTP_PASS=cyp-pass `
  -e PASV_ADDRESS=$PasvAddress -e PASV_ADDR_RESOLVE=NO -e PASV_ENABLE=YES `
  -e PASV_MIN_PORT=42000 -e PASV_MAX_PORT=42100 `
  -e REVERSE_LOOKUP_ENABLE=NO fauria/vsftpd
if ($LASTEXITCODE -ne 0) { throw 'ftp bed failed to start' }

docker run -d --name cyplayer-bed-sftp -p 2222:22 atmoz/sftp:alpine cyp:cyp-pass:1001:1001
if ($LASTEXITCODE -ne 0) { throw 'sftp bed failed to start' }
Start-Sleep 2
docker cp (Join-Path $media 'golden.mp4') cyplayer-bed-sftp:/home/cyp/golden.mp4
docker cp (Join-Path $beds 'keys\sftp_host_ed25519') cyplayer-bed-sftp:/etc/ssh/ssh_host_ed25519_key
docker cp (Join-Path $beds 'keys\sftp_host_ed25519.pub') cyplayer-bed-sftp:/etc/ssh/ssh_host_ed25519_key.pub
docker exec -u 0 cyplayer-bed-sftp sh -c 'chown root:root /home/cyp/golden.mp4 /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub; chmod 644 /home/cyp/golden.mp4 /etc/ssh/ssh_host_ed25519_key.pub; chmod 600 /etc/ssh/ssh_host_ed25519_key'
docker restart cyplayer-bed-sftp | Out-Null

docker run -d --name cyplayer-bed-smb -p 4445:445 -v "${media}:/share:ro" `
  dperson/samba -n -u 'cyp;cyp-pass' -s 'share;/share;yes;yes;no;cyp'
if ($LASTEXITCODE -ne 0) { throw 'smb bed failed to start' }

Start-Sleep 3
docker ps --filter 'name=cyplayer-bed-' --format '{{.Names}}  {{.Status}}  {{.Ports}}'
Write-Host "bed up (PASV_ADDRESS=$PasvAddress); credentials cyp/cyp-pass everywhere"