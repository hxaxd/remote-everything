# Scheduled tasks and SSH are simulated. All process probes use temporary files.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
. (Join-Path $Root 'scripts/lib/windows-process.ps1')
function Assert($condition, [string]$message) { if (-not $condition) { throw $message } }

$scratch = Join-Path ([IO.Path]::GetTempPath()) ('remote-everything-maintenance-' + [guid]::NewGuid().ToString('N'))
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    $release = Join-Path $Root 'scripts/release-local.ps1'
    $plan = & $release -Mode Plan | ConvertFrom-Json
    $module = go mod edit -json (Join-Path $Root 'go.mod') | ConvertFrom-Json
    Assert ($plan.goVersion -ceq "go$($module.Go)") 'The release toolchain differs from go.mod'
    $fingerprint = (Get-Content -LiteralPath "$Root/clients/android/release-signer.sha256" -Raw).Trim()
    Assert ($plan.androidSigner -ceq $fingerprint) 'The release signer differs from the published fingerprint'
    foreach ($name in 'internal/gateway/gatewaycore', 'nodes/windows', 'server/lan', 'server/public') {
        Assert ($plan.packages -contains "$($module.Module.Path)/$name") "Release checks omit $name"
    }
    Assert (-not ($plan.packages -match '/dist/')) 'Release checks include local deployment outputs'
    $expected = @('app-release.apk', 'SHA256SUMS')
    foreach ($arch in 'amd64', 'arm64') {
        $expected += "remote-everything-gateway-linux-$arch"
        foreach ($component in 'control', 'lan-server') {
            $expected += "remote-everything-$component-windows-$arch.exe"
            $expected += "remote-everything-$component-linux-$arch"
            $expected += "remote-everything-$component-macos-$arch"
        }
    }
    $difference = Compare-Object $expected $plan.assets -CaseSensitive
    Assert (-not $difference) "Unexpected release contents: $($difference | Out-String)"

    $project = Join-Path $scratch 'release'
    New-Item -ItemType Directory -Path "$project/clients/android" | Out-Null
    Copy-Item -LiteralPath "$Root/scripts" -Destination $project -Recurse
    Copy-Item -LiteralPath "$Root/clients/release.json" -Destination "$project/clients"
    Copy-Item -LiteralPath "$Root/go.mod" -Destination $project
    Set-Content -LiteralPath "$project/clients/android/release-signer.sha256" -Value 'invalid'
    $rejected = $false
    try { & "$project/scripts/release-local.ps1" -Mode Plan | Out-Null }
    catch { $rejected = $_.Exception.Message -match 'signing fingerprint' }
    Assert $rejected 'An invalid signing fingerprint did not block the release plan'

    $bin = Join-Path $scratch 'tunnel executable'
    New-Item -ItemType Directory -Path $bin | Out-Null
    $exe = Join-Path $bin 'frpc.exe'
    $fixture = Join-Path $scratch 'fixture.go'
    Set-Content $fixture 'package main; import "time"; func main() { for { time.Sleep(time.Hour) } }'
    go build -o $exe $fixture
    Assert ($LASTEXITCODE -eq 0) 'Process fixture did not build'
    $config = Join-Path $scratch 'gateway A/config.toml'
    $otherConfig = $config + '.other'
    $component = [pscustomobject]@{ executable=$exe; arguments=@('-c', $config) }
    function Start-Fixture([string]$configuration) {
        $process = Start-Process -FilePath $exe -ArgumentList @('-c', ('"' + $configuration + '"')) -WindowStyle Hidden -PassThru
        $processes.Add($process)
        return $process
    }
    $first = Start-Fixture $config
    $other = Start-Fixture $otherConfig
    $snapshot = @(Get-ComponentProcess $component)
    Assert ($snapshot.Count -eq 1 -and $snapshot[0].ProcessId -eq $first.Id) 'Selected another tunnel'
    $stale = $snapshot[0] | Select-Object *
    $stale.CreationDate = $stale.CreationDate.AddSeconds(-1)
    $rejected = $false
    try { Stop-ComponentProcess $stale $component } catch { $rejected = $true }
    Assert ($rejected -and -not $first.HasExited) 'Stale process identity was not rejected'
    $withEmptyArgument = Start-Process -FilePath $exe -ArgumentList @('-c', ('"' + $config + '"'), '""') -WindowStyle Hidden -PassThru
    $processes.Add($withEmptyArgument)
    $emptyArgument = [pscustomobject]@{ executable=$exe; arguments=@('-c', $config, '') }
    $matched = @(Get-ComponentProcess $emptyArgument)
    Assert ($matched.Count -eq 1 -and $matched[0].ProcessId -eq $withEmptyArgument.Id) 'Quoted or empty arguments were lost'
    $duplicate = Start-Fixture $config

    $installation = 'a' * 64
    $runtime = Get-Content (Join-Path $Root 'skills/remote-everything-install/assets/runtime.minimal.json') -Raw | ConvertFrom-Json
    $runtime.installation_id = $installation
    $runtime.root = $scratch
    $runtime.platform = 'windows'
    $runtime.mode = 'public'
    $runtime.components = @([pscustomobject]@{
        id='frpc-a'; managed=$true; executable=$exe; arguments=$component.arguments
        sha256=('b' * 64); working_directory=$scratch; log=(Join-Path $scratch 'frpc.log')
        manager=@{type='scheduled-task'; id="\RemoteEverything\$installation\frpc-a"}
        expected=@{}; observed=@{}; verification=@{}
    })
    $runtimePath = Join-Path $scratch 'runtime.json'
    $runtime | ConvertTo-Json -Depth 10 | Set-Content $runtimePath
    $global:MaintenancetaskCalls = [Collections.Generic.List[string]]::new()
    $global:MaintenancesshCalls = [Collections.Generic.List[string]]::new()
    function Get-ScheduledTask { param($TaskPath, $TaskName) return @{TaskPath=$TaskPath; TaskName=$TaskName} }
    function Stop-ScheduledTask { param($TaskPath, $TaskName) $global:MaintenancetaskCalls.Add("stop:$TaskPath$TaskName") }
    function Start-ScheduledTask {
        param($TaskPath, $TaskName)
        $global:MaintenancetaskCalls.Add("start:$TaskPath$TaskName")
        Assert $first.HasExited 'Recovery did not stop the selected FRPC'
        Assert $duplicate.HasExited 'Recovery left a duplicate of the selected FRPC'
        Assert (-not $other.HasExited) 'Recovery stopped another FRPC'
        Assert (-not $withEmptyArgument.HasExited) 'Recovery stopped a process with different arguments'
        Start-Fixture $config | Out-Null
    }
    function ssh {
        $global:MaintenancesshCalls.Add(($args -join ' '))
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -match 'curl ') { '200' }
    }
    function Start-Sleep { param($Seconds) }
    $python = if ($env:MAINTENANCE_PYTHON) { $env:MAINTENANCE_PYTHON } else { 'python' }
    $recovery = Join-Path $Root 'scripts/recover-frp-tunnel.ps1'
    $rejected = $false
    try { & $recovery -InstallationId ('c' * 64) -RuntimePath $runtimePath -ComponentId frpc-a -ServerAlias fixture -TunnelProbe 'http://127.0.0.1:34567/__remote_everything/apps' -Python $python }
    catch { $rejected = $true }
    Assert ($rejected -and $global:MaintenancetaskCalls.Count -eq 0 -and $global:MaintenancesshCalls.Count -eq 0) 'Mismatched installation reached mutations'
    & (Join-Path $Root 'scripts/recover-frp-tunnel.ps1') -InstallationId $installation -RuntimePath $runtimePath -ComponentId frpc-a -ServerAlias fixture -TunnelProbe 'http://127.0.0.1:34567/__remote_everything/apps' -Python $python
    Assert (-not $other.HasExited) 'Other tunnel was terminated'
    Assert ($global:MaintenancetaskCalls.Count -eq 2) 'Unexpected scheduled task mutation'
    Assert ($global:MaintenancesshCalls.Count -eq 3) 'Unexpected remote operations'

    $ci = Join-Path $Root 'nodes/windows/tests/check.ps1'
    $global:Maintenancecommands = [Collections.Generic.List[string]]::new()
    function gofmt { $global:Maintenancecommands.Add('gofmt'); $global:LASTEXITCODE = if ($global:MaintenancefailAt -eq 'gofmt') { 23 } else { 0 } }
    function go { $global:Maintenancecommands.Add([string]$args[0]); $global:LASTEXITCODE = if ($global:MaintenancefailAt -eq $args[0]) { 23 } else { 0 } }
    foreach ($global:MaintenancefailAt in @('gofmt', 'vet', 'test')) {
        $global:Maintenancecommands.Clear()
        $rejected = $false
        try { & $ci } catch { $rejected = $true }
        Assert ($rejected -and $global:Maintenancecommands[$global:Maintenancecommands.Count-1] -eq $global:MaintenancefailAt) "CI continued after failed $global:MaintenancefailAt"
    }
    Write-Output '{"ok":true,"suite":"windows-maintenance","checks":["release-toolchain","signer-source","release-package-scope","release-assets","tunnel-isolation","stale-pid","ci-fail-fast"]}'
} finally {
    foreach ($process in $processes) {
        if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
    }
    $resolvedScratch = [IO.Path]::GetFullPath($scratch)
    $temporaryRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
    if (-not $resolvedScratch.StartsWith($temporaryRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid test cleanup path' }
    Remove-Item -LiteralPath $resolvedScratch -Recurse -Force
}

# Discard the exit status left by the intentionally failing command.
exit 0
