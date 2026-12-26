$ErrorActionPreference = 'Stop'
Push-Location (Split-Path -Parent $PSScriptRoot)
try {
    $unformatted = gofmt -l .
    if ($LASTEXITCODE) { throw "gofmt failed (exit code $LASTEXITCODE)" }
    if ($unformatted) { throw "Unformatted Go files: $unformatted" }
    foreach ($command in 'vet', 'test') {
        go $command ./...
        if ($LASTEXITCODE) { throw "go $command failed (exit code $LASTEXITCODE)" }
    }
    & "$PSScriptRoot/run.ps1"
    if ($LASTEXITCODE) { throw "Windows node tests failed (exit code $LASTEXITCODE)" }
} finally { Pop-Location }
