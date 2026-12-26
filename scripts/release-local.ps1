[CmdletBinding()]
param(
    [ValidateSet('Plan', 'Validate', 'Build', 'Draft', 'Publish')]
    [string]$Mode = 'Build',
    [switch]$CreateTag,
    [switch]$SkipValidation,
    [switch]$ClobberAssets,
    [string]$SigningKey = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'key\android-release-v2.jks'),
    [string]$SigningPasswordFile = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'key\android-release-v2.password.clixml')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$Release = Get-Content (Join-Path $Root 'clients\release.json') -Raw | ConvertFrom-Json
$Version = [string]$Release.versionName
$BuildNumber = [int]$Release.buildNumber
$Tag = "v$Version"
$Output = Join-Path $Root "dist\release-$Version"
$GoPackages = @('./internal/...', './nodes/...', './server/...')
$GoTargets = foreach ($platform in 'windows', 'linux', 'macos') {
    $os = if ($platform -eq 'macos') { 'darwin' } else { $platform }
    $suffix = if ($platform -eq 'windows') { '.exe' } else { '' }
    foreach ($arch in 'amd64', 'arm64') {
        $name = "$platform-$arch$suffix"
        [pscustomobject]@{ os=$os; arch=$arch; package="./nodes/$platform"; file="remote-everything-control-$name" }
        [pscustomobject]@{ os=$os; arch=$arch; package='./server/lan'; file="remote-everything-lan-server-$name" }
        if ($platform -eq 'linux') {
            [pscustomobject]@{ os=$os; arch=$arch; package='./server/public'; file="remote-everything-gateway-$name" }
        }
    }
}
$Assets = @('app-release.apk') + $GoTargets.file

function Step([string]$Text) { Write-Host "`n==> $Text" -ForegroundColor Cyan }
function Run([scriptblock]$Command, [string]$Failure) {
    & $Command
    if ($LASTEXITCODE -ne 0) { throw "$Failure (exit code $LASTEXITCODE)" }
}
function Need([string]$Command) {
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { throw "Required command is unavailable: $Command" }
}
function Android-Sdk {
    foreach ($candidate in @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk'))) {
        if ($candidate -and (Test-Path $candidate)) { return [IO.Path]::GetFullPath($candidate) }
    }
    $properties = Join-Path $Root 'clients\android\local.properties'
    if (Test-Path $properties) {
        $line = Get-Content $properties | Where-Object { $_ -match '^sdk\.dir=' } | Select-Object -First 1
        if ($line) {
            $candidate = ($line -replace '^sdk\.dir=', '') -replace '\\:', ':' -replace '\\\\', '\'
            if (Test-Path $candidate) { return [IO.Path]::GetFullPath($candidate) }
        }
    }
    throw 'Android SDK was not found. Configure ANDROID_HOME or clients/android/local.properties.'
}
function Apk-Signer([string]$Sdk) {
    $found = @(Get-ChildItem (Join-Path $Sdk 'build-tools') -Recurse -File |
        Where-Object Name -in @('apksigner', 'apksigner.bat') |
        Sort-Object { [version]$_.Directory.Name } -Descending)
    if (-not $found) { throw 'apksigner was not found in Android SDK build-tools.' }
    $found[0].FullName
}
function Expected-Signer {
    $fingerprint = (Get-Content (Join-Path $Root 'clients/android/release-signer.sha256') -Raw).Trim()
    if ($fingerprint -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid Android release signing fingerprint.' }
    $fingerprint
}

function Project-GoToolchain {
    $module = Get-Content (Join-Path $Root 'go.mod') -Raw
    $match = [regex]::Match($module, '(?m)^go\s+(\d+\.\d+\.\d+)\s*$')
    if (-not $match.Success) { throw 'go.mod must pin a Go patch release.' }
    'go' + $match.Groups[1].Value
}

function Harmony-Hvigor {
    foreach ($name in @('hvigorw', 'hvigorw.bat')) {
        $command = Get-Command $name -ErrorAction SilentlyContinue
        if ($command) { return $command.Source }
    }

    $candidates = @()
    if ($env:DEVECO_SDK_HOME) {
        $studio = Split-Path ([IO.Path]::GetFullPath($env:DEVECO_SDK_HOME)) -Parent
        $candidates += Join-Path $studio 'tools\hvigor\bin\hvigorw.bat'
        $candidates += Join-Path $studio 'tools/hvigor/bin/hvigorw'
    }
    if ($IsWindows) {
        $candidates += 'C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat'
    }
    if ($IsMacOS) {
        $candidates += '/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw'
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate -PathType Leaf)) {
            return [IO.Path]::GetFullPath($candidate)
        }
    }
    return $null
}

function Validate-Harmony {
    $hvigor = Harmony-Hvigor
    if (-not $hvigor) {
        Write-Warning 'Native HarmonyOS checks skipped: DevEco Studio with Hvigor is required.'
        return
    }

    Step 'HarmonyOS unsigned builds with type checking: app and test module'
    $bin = Split-Path $hvigor -Parent
    $hvigorHome = Split-Path $bin -Parent
    $tools = Split-Path $hvigorHome -Parent
    $studio = Split-Path $tools -Parent
    $node = Join-Path $tools 'node'
    $sdk = Join-Path $studio 'sdk'
    $oldUnsigned = $env:REMOTE_EVERYTHING_HARMONY_UNSIGNED
    $oldSdk, $oldPath, $oldNodeHome = $env:DEVECO_SDK_HOME, $env:PATH, $env:NODE_HOME
    try {
        $env:REMOTE_EVERYTHING_HARMONY_UNSIGNED = '1'
        if (Test-Path $sdk -PathType Container) { $env:DEVECO_SDK_HOME = $sdk }
        if (Test-Path $node -PathType Container) { $env:PATH = "$node$([IO.Path]::PathSeparator)$oldPath" }
        Remove-Item Env:NODE_HOME -ErrorAction SilentlyContinue
        Push-Location (Join-Path $Root 'clients\harmony')
        try {
            Run { & $hvigor assembleHap --mode module -p product=default -p module=entry@default --no-daemon --type-check } 'HarmonyOS type-checked build failed'
            Run { & $hvigor assembleHap --mode module -p product=default -p module=entry@ohosTest --no-daemon --type-check } 'HarmonyOS test module failed to compile'
        } finally { Pop-Location }
    } finally {
        $env:REMOTE_EVERYTHING_HARMONY_UNSIGNED = $oldUnsigned
        $env:DEVECO_SDK_HOME = $oldSdk
        $env:PATH = $oldPath
        if ($null -eq $oldNodeHome) { Remove-Item Env:NODE_HOME -ErrorAction SilentlyContinue }
        else { $env:NODE_HOME = $oldNodeHome }
    }
    Write-Warning 'HarmonyOS suites (entry/src/ohosTest) not run: they need a device or emulator. Compiled and source-audited above.'
}

function Validate-Repository {
    Step "Validate release metadata $Version ($BuildNumber)"
    Run { python clients/validate_versions.py } 'Client version validation failed'
    Run { python clients/harmony/audit_source.py } 'HarmonyOS source audit failed'
    Validate-Harmony

    Step 'Run client behavior in Chromium and WebKit and check gateway loading'
    Run { npm --prefix clients/behavior test } 'Client behavior tests failed'

    Step 'Validate repository assets and deployment scripts'
    if ($IsWindows) {
        Run { pwsh -NoProfile -File ./scripts/tests/test-maintenance.ps1 } 'Windows maintenance tests failed'
    }
    Run { python scripts/tests/check-doc-links.py } 'Documentation links failed'
    $tracked = @(git ls-files | Where-Object { $_ -match '\.(p12|pfx|jks|keystore|key|key\.pem)$|(^|/)AGENTS\.local\.md$|(^|/)local\.properties$' })
    if ($tracked) { throw "Tracked credential or local files:`n$($tracked -join "`n")" }
    Run { python -m unittest skills/remote-everything-install/scripts/test_runtime.py skills/remote-everything-install/scripts/test_render.py skills/remote-everything-install/scripts/test_validate_deployment.py skills/remote-everything-install/scripts/test_inspect_443.py } 'Deployment tests failed'
    Run { python skills/remote-everything-install/scripts/runtime.py validate skills/remote-everything-install/assets/runtime.minimal.json } 'Minimal runtime validation failed'
    Run { python skills/remote-everything-install/scripts/runtime.py validate skills/remote-everything-install/assets/runtime.full.json } 'Full runtime validation failed'

    Step 'Run Go checks and Windows node probes'
    $unformatted = @(gofmt -l internal nodes server)
    if ($unformatted) { throw "Unformatted Go files:`n$($unformatted -join "`n")" }
    Run { go vet @GoPackages } 'go vet failed'
    Run { go test @GoPackages } 'Go tests failed'
    Need staticcheck
    Need govulncheck
    $gitleaksCommand = Get-Command gitleaks -ErrorAction SilentlyContinue
    $gitleaksPath = if ($gitleaksCommand) { $gitleaksCommand.Source } else { $null }
    if (-not $gitleaksPath) {
        $localGitleaks = Join-Path $Root '.runtime\bin\gitleaks-8.30.1\gitleaks.exe'
        if (Test-Path $localGitleaks -PathType Leaf) { $gitleaksPath = $localGitleaks }
    }
    if (-not $gitleaksPath) { throw 'gitleaks 8.30.1 is required for the full-history secret scan.' }
    Run { staticcheck @GoPackages } 'staticcheck failed'
    Run { govulncheck @GoPackages } 'govulncheck failed'
    Run { & $gitleaksPath git . --log-opts=--all --redact=100 --no-banner } 'Full-history secret scan failed'
    Push-Location (Join-Path $Root 'nodes\windows')
    try { Run { .\tests\run.ps1 } 'Windows node integration tests failed' } finally { Pop-Location }

    Step 'Run Android unit tests, lint, and debug build'
    $sdk = Android-Sdk
    $oldHome, $oldRoot = $env:ANDROID_HOME, $env:ANDROID_SDK_ROOT
    $env:ANDROID_HOME = $sdk; $env:ANDROID_SDK_ROOT = $sdk
    Push-Location (Join-Path $Root 'clients\android')
    try { Run { .\gradlew.bat --no-daemon --console=plain :app:testDebugUnitTest :app:lintDebug :app:assembleDebug } 'Android validation failed' }
    finally { Pop-Location; $env:ANDROID_HOME = $oldHome; $env:ANDROID_SDK_ROOT = $oldRoot }

    if ($IsMacOS -and (Get-Command xcodebuild -ErrorAction SilentlyContinue) -and (Get-Command xcodegen -ErrorAction SilentlyContinue)) {
        Step 'Run native iOS tests and analyzer'
        Run { python clients/ios/validate.py } 'iOS validation failed'
    } else { Write-Warning 'Native iOS checks skipped: macOS with Xcode and XcodeGen is required.' }
}

function Build-Go {
    Step 'Build node, LAN and gateway binaries'
    New-Item -ItemType Directory -Force $Output | Out-Null
    $oldOs, $oldArch, $oldCgo = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
    try {
        $env:CGO_ENABLED = '0'
        foreach ($target in $GoTargets) {
            $env:GOOS = $target.os
            $env:GOARCH = $target.arch
            $flags = if ($target.package -eq './nodes/windows') { '-s -w -H=windowsgui' } else { '-s -w' }
            $path = Join-Path $Output $target.file
            Run { go build -trimpath -ldflags $flags -o $path $target.package } "Build failed: $($target.file)"
        }
    } finally {
        $env:GOOS = $oldOs
        $env:GOARCH = $oldArch
        $env:CGO_ENABLED = $oldCgo
    }
}

function Build-Android {
    Step 'Build and verify signed Android APK'
    foreach ($path in @($SigningKey,$SigningPasswordFile)) { if (-not (Test-Path $path -PathType Leaf)) { throw "Missing signing material: $path" } }
    $secure = Import-Clixml $SigningPasswordFile
    if ($secure -isnot [securestring]) { throw 'Signing password file is not a DPAPI-protected SecureString.' }
    $credential = [Net.NetworkCredential]::new('', $secure); $password = $credential.Password
    $expected = Expected-Signer; $sdk = Android-Sdk
    $env:RE_LOCAL_SIGN_PASSWORD = $password
    try {
        $details = keytool -list -v -keystore $SigningKey -alias agent-remote -storepass:env RE_LOCAL_SIGN_PASSWORD 2>&1 | Out-String
        if ($LASTEXITCODE) { throw 'Signing key could not be opened.' }
        $match = [regex]::Match($details, '(?im)^\s*SHA256:\s*([0-9A-F:]+)\s*$')
        if (-not $match.Success) { throw 'Signing key fingerprint could not be parsed.' }
        $actual = $match.Groups[1].Value.Replace(':','').ToLowerInvariant()
        if ($actual -ne $expected) { throw "Key fingerprint $actual does not match source $expected." }

        $old = @($env:ANDROID_HOME,$env:ANDROID_SDK_ROOT,$env:REMOTE_EVERYTHING_ANDROID_KEYSTORE,$env:REMOTE_EVERYTHING_ANDROID_STORE_PASSWORD,$env:REMOTE_EVERYTHING_ANDROID_KEY_PASSWORD)
        $env:ANDROID_HOME=$sdk; $env:ANDROID_SDK_ROOT=$sdk; $env:REMOTE_EVERYTHING_ANDROID_KEYSTORE=[IO.Path]::GetFullPath($SigningKey)
        $env:REMOTE_EVERYTHING_ANDROID_STORE_PASSWORD=$password; $env:REMOTE_EVERYTHING_ANDROID_KEY_PASSWORD=$password
        Push-Location (Join-Path $Root 'clients\android')
        try { Run { .\gradlew.bat --no-daemon --console=plain :app:assembleRelease } 'Signed Android build failed' }
        finally {
            Pop-Location
            $env:ANDROID_HOME=$old[0]; $env:ANDROID_SDK_ROOT=$old[1]; $env:REMOTE_EVERYTHING_ANDROID_KEYSTORE=$old[2]
            $env:REMOTE_EVERYTHING_ANDROID_STORE_PASSWORD=$old[3]; $env:REMOTE_EVERYTHING_ANDROID_KEY_PASSWORD=$old[4]
        }
        $apk = Join-Path $Root 'clients\android\app\build\outputs\apk\release\app-release.apk'
        if (-not (Test-Path $apk -PathType Leaf)) { throw 'Signed APK was not produced.' }
        $target = Join-Path $Output 'app-release.apk'; Copy-Item $apk $target -Force
        $signer = Apk-Signer $sdk; Run { & $signer verify $target } 'APK signature verification failed'
        $cert = & $signer verify --print-certs $target 2>&1 | Out-String
        $match = [regex]::Match($cert, '(?im)SHA-256 digest:\s*([0-9A-Fa-f:]+)')
        if (-not $match.Success -or $match.Groups[1].Value.Replace(':','').ToLowerInvariant() -ne $expected) { throw 'APK signer fingerprint does not match source.' }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip=[IO.Compression.ZipFile]::OpenRead($target)
        try { if ($zip.Entries | Where-Object FullName -match '(?i)\.p12$|(^|/)remote-everything\.properties$') { throw 'Deployment credentials were packaged in the APK.' } } finally { $zip.Dispose() }
    } finally { Remove-Item Env:RE_LOCAL_SIGN_PASSWORD -ErrorAction SilentlyContinue; $password=$null; $credential=$null; $secure=$null }
}

function Checksums {
    Step 'Verify assets and write SHA256SUMS'
    foreach ($name in $Assets) { $path=Join-Path $Output $name; if (-not (Test-Path $path -PathType Leaf) -or (Get-Item $path).Length -eq 0) { throw "Missing asset: $name" } }
    $extra=@(Get-ChildItem $Output -File | Where-Object Name -notin ($Assets + 'SHA256SUMS'))
    if ($extra) { throw "Unexpected release files:`n$($extra.Name -join "`n")" }
    $lines=foreach($name in $Assets){ "$(Get-FileHash (Join-Path $Output $name) -Algorithm SHA256 | ForEach-Object Hash | ForEach-Object ToLowerInvariant)  $name" }
    Set-Content (Join-Path $Output 'SHA256SUMS') $lines -Encoding utf8NoBOM
}

function Git-State {
    $dirty=git status --porcelain --untracked-files=no; if($dirty){throw "Commit tracked changes before publishing:`n$($dirty -join "`n")"}
    $head=git rev-parse HEAD
    if($CreateTag){
        $branch=git branch --show-current; if($branch -ne 'main'){throw "-CreateTag requires main, not $branch."}
        git show-ref --verify --quiet "refs/tags/$Tag"; if($LASTEXITCODE -eq 0){throw "Tag $Tag already exists."}
        Run { git tag -a $Tag $head -m "Remote Everything $Version" } "Could not create $Tag"
        Run { git push origin "refs/tags/$Tag" } "Could not push $Tag"
    }
    $tagHead=git rev-parse "$Tag^{}" 2>$null; if($LASTEXITCODE -ne 0 -or $tagHead -ne $head){throw "Tag $Tag must point to HEAD $head."}
    $remote=git ls-remote --tags origin "refs/tags/$Tag^{}"; if(-not $remote -or ($remote -split '\s+')[0] -ne $head){throw "Remote $Tag does not point to HEAD."}
}
function Upload-Release {
    Need gh; Git-State; Step "$Mode GitHub release $Tag"
    $paths=@($Assets + 'SHA256SUMS' | ForEach-Object { Join-Path $Output $_ })
    gh release view $Tag *> $null; $exists=$LASTEXITCODE -eq 0
    if(-not $exists){
        $releaseArguments=@('release','create',$Tag)+$paths+@('--verify-tag','--generate-notes','--title',$Tag)
        if($Mode -eq 'Draft'){$releaseArguments+='--draft'}
        & gh @releaseArguments
        if($LASTEXITCODE -ne 0){throw "Could not create release $Tag (exit code $LASTEXITCODE)"}
        return
    }
    $release=gh release view $Tag --json isDraft | ConvertFrom-Json
    if(-not $release.isDraft){throw "Published release $Tag is immutable."}
    if(-not $ClobberAssets){throw "Draft $Tag exists; pass -ClobberAssets to replace assets."}
    Run { gh release upload $Tag @paths --clobber } "Could not upload $Tag assets"
    if($Mode -eq 'Publish'){Run { gh release edit $Tag --draft=false --latest } "Could not publish $Tag"}
}

$previousGoToolchain = $env:GOTOOLCHAIN
Push-Location $Root
try {
    $env:GOTOOLCHAIN = Project-GoToolchain
    if ($Mode -eq 'Plan') {
        $signer = Expected-Signer
        $toolchain = go env GOVERSION
        if ($LASTEXITCODE) { throw 'Cannot resolve the Go toolchain.' }
        $packages = @(go list @GoPackages)
        if ($LASTEXITCODE) { throw 'Cannot list packages for release checks.' }
        [ordered]@{
            tag = $Tag
            buildNumber = $BuildNumber
            goVersion = $toolchain
            packages = $packages
            androidSigner = $signer
            targets = $GoTargets
            assets = $Assets + 'SHA256SUMS'
        } | ConvertTo-Json -Depth 4
        return
    }
    foreach($command in @('git','go','gofmt','python','node','npm','java','keytool')){Need $command}
    if(-not $SkipValidation){Validate-Repository}
    if($Mode -ne 'Validate'){
        Build-Go; Build-Android; Checksums
        if($Mode -in @('Draft','Publish')){Upload-Release}
        Write-Host "`nRelease assets ready: $Output" -ForegroundColor Green
    }
} finally { Pop-Location; $env:GOTOOLCHAIN = $previousGoToolchain }
