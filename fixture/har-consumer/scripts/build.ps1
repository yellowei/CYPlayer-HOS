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

Push-Location $root
try {
    & $ohpm install
    if ($LASTEXITCODE -ne 0) { throw "ohpm install failed ($LASTEXITCODE)" }

    & $node $hvigorw assembleHap --no-daemon
    if ($LASTEXITCODE -ne 0) { throw "assembleHap failed ($LASTEXITCODE)" }
    Write-Host 'BUILD OK' -ForegroundColor Green
}
finally {
    Pop-Location
}
