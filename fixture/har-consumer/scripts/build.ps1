# The consumer fixture's build (openspec change sdk-consumer, 6.1).
#
#   ./scripts/build.ps1                 # copy the built HAR into libs/, ohpm install, assembleHap
#   ./scripts/build.ps1 <path-to-har>   # same, from an explicit artifact
#
# What this proves: the project compiles against a PACKAGED .har — no source path
# into the player repo, no cyplayer module in build-profile.json5.  If the HAR is
# missing an export, an .so, or a typings entry, this is where it shows.
#
# The DevEco PATH/JAVA_HOME facts are the player repo's (scripts/build.ps1 there):
# bare `java` has to hit DevEco's jbr, or PackageHap dies in the Oracle javapath stub.
param([string]$Profile = 'full')

$ErrorActionPreference = 'Continue'

$deveco = if ($env:DEVECO_HOME) { $env:DEVECO_HOME } else { 'C:\Program Files\Huawei\DevEco Studio' }
$env:DEVECO_SDK_HOME = Join-Path $deveco 'sdk'
$env:PATH = (Join-Path $deveco 'jbr\bin') + ';' + (Join-Path $deveco 'tools\node') + ';' + $env:PATH

$node    = Join-Path $deveco 'tools\node\node.exe'
$hvigorw = Join-Path $deveco 'tools\hvigor\bin\hvigorw.js'
$ohpm    = Join-Path $deveco 'tools\ohpm\bin\ohpm.bat'
$root    = Split-Path -Parent $PSScriptRoot
$repo    = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))

# The artifact under test.  Default: the one the player repo just built.
$har = if ($args[0]) { $args[0] } else { Join-Path $repo 'cyplayer\build\default\outputs\default\cyplayer.har' }
if (-not (Test-Path -LiteralPath $har)) {
    throw "HAR not found: $har — run the player repo's scripts/build.ps1 first"
}
$lib = Join-Path $root 'libs'
New-Item -ItemType Directory -Force -Path $lib | Out-Null
Copy-Item -LiteralPath $har -Destination (Join-Path $lib 'cyplayer.har') -Force
$size = [math]::Round((Get-Item -LiteralPath (Join-Path $lib 'cyplayer.har')).Length / 1MB, 2)
Write-Host "har: $har -> libs\cyplayer.har ($size MB)"

# Machine-local signing, same shape as the player repo: signing.local.json at the
# fixture root (git-ignored) or CYP_SIGN_* already in the environment.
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
    Write-Host 'signing: signing.local.json loaded'
} else {
    Write-Host 'signing: none configured (the HAP will be unsigned and will not install)'
}

# Player-only profile (openspec split-cyffmpeg-engine, 5.3): the consumer installs ONLY the
# player package — no engine.  The toggle drops the engine dependency, removes the engine's
# side-effect import from the page (else the build demands a module that is not there), and
# points the autoplay at the local source (the player-only story is "system kernel plays the
# local file").  Both files are restored afterwards, so the tree always ends in full state.
$playerOnly = ($Profile -eq 'playeronly')
$entryPkg = Join-Path $root 'entry\oh-package.json5'
$idxPage = Join-Path $root 'entry\src\main\ets\pages\Index.ets'
if ($playerOnly) {
    Copy-Item -LiteralPath $entryPkg -Destination "$entryPkg.profile.bak" -Force
    Copy-Item -LiteralPath $idxPage -Destination "$idxPage.profile.bak" -Force
    $pkg = [System.IO.File]::ReadAllText($entryPkg)
    $oldDeps = '"@cy/harmonyos-ffmpeg-player": "file:../libs/cyplayer.har",' + [char]10 + '    "@cy/harmonyos-ffmpeg": "file:../libs/cyffmpeg.har"'
    $pkg = $pkg.Replace($oldDeps, '"@cy/harmonyos-ffmpeg-player": "file:../libs/cyplayer.har"')
    [System.IO.File]::WriteAllText($entryPkg, $pkg)
    $idx = [System.IO.File]::ReadAllText($idxPage)
    $idx = $idx.Replace("import '@cy/harmonyos-ffmpeg';", '')
    $idx = $idx.Replace('this.singleSrc = this.netUrl;', 'this.singleSrc = this.localPath;')
    [System.IO.File]::WriteAllText($idxPage, $idx)
    Write-Host 'profile: playeronly — cyplayer dep only, engine import removed, autoplay local'
}

Push-Location $root
try {
    & $ohpm install
    if ($LASTEXITCODE -ne 0) { throw "ohpm install failed ($LASTEXITCODE)" }

    & $node $hvigorw assembleHap --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "assembleHap failed ($LASTEXITCODE)" }
    Write-Host 'BUILD OK' -ForegroundColor Green
}
finally {
    if ($playerOnly) {
        Copy-Item -LiteralPath "$entryPkg.profile.bak" -Destination $entryPkg -Force
        Copy-Item -LiteralPath "$idxPage.profile.bak" -Destination $idxPage -Force
        Remove-Item -LiteralPath "$entryPkg.profile.bak", "$idxPage.profile.bak" -Force
    }
    Pop-Location
}
