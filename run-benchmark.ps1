<#
.SYNOPSIS
  Run benchmarks for Benchmark-REST on Windows (PowerShell).

DESCRIPTION
  PowerShell adaptation of `run-benchmark.sh`. Supports -Variant, -Scenario
  parameters and a -DryRun switch to preview actions without executing commands.

USAGE
  .\run-benchmark.ps1 [-Variant a|c|d] [-Scenario all|1-read-heavy] [-DryRun]

#>

param(
  [ValidateSet('a','c','d')][string]$Variant = 'a',
  [string]$Scenario = 'all',
  [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Color($Text, $Color = 'White') { Write-Host $Text -ForegroundColor $Color }

switch ($Variant) {
  'a' { $VariantName = 'variant-a'; $Port = 8081; $Profile = 'variant-a' }
  'c' { $VariantName = 'variant-c'; $Port = 8082; $Profile = 'variant-c' }
  'd' { $VariantName = 'variant-d'; $Port = 8083; $Profile = 'variant-d' }
  default { Write-Color "Invalid variant: $Variant" Red; exit 1 }
}

$ResultsDir = "jmeter/results"
$WaitTime = 30

Write-Color "=== REST Performance Benchmark Runner ===" Green
Write-Host ""
Write-Color "Variant: $VariantName (Port: $Port)" Yellow
Write-Color "Scenario: $Scenario" Yellow
Write-Host ""

New-Item -ItemType Directory -Path $ResultsDir -Force | Out-Null

function Stop-Variant {
  Write-Color "Stopping $VariantName..." Yellow
  if ($DryRun) { Write-Color "DRYRUN: docker-compose --profile $Profile down" Yellow }
  else {
    Push-Location -Path "docker"
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) { & docker-compose --profile $Profile down } else { & docker compose --profile $Profile down }
    Pop-Location
  }
}

function Start-Variant {
  Write-Color "Starting $VariantName..." Yellow
  if ($DryRun) { Write-Color "DRYRUN: docker-compose --profile $Profile up -d" Yellow }
  else {
    Push-Location -Path "docker"
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) { & docker-compose --profile $Profile up -d } else { & docker compose --profile $Profile up -d }
    Pop-Location
  Write-Color "Waiting ${WaitTime}s for startup..." Yellow
    Start-Sleep -Seconds $WaitTime

    Write-Color "Checking health..." Yellow
    try {
      $resp = Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:$Port/categories?page=0&size=1" -TimeoutSec 10 -ErrorAction Stop
  Write-Color "(OK) $VariantName is healthy" Green
    } catch {
  Write-Color "(FAIL) $VariantName health check failed" Red
      throw "Health check failed"
    }
  }
}

function Run-JMeter($scenarioFile) {
  $scenarioName = [System.IO.Path]::GetFileNameWithoutExtension($scenarioFile)
  $outputFile = "${ResultsDir}/${scenarioName}-${VariantName}.jtl"
  $reportDir = "${ResultsDir}/${scenarioName}-${VariantName}-report"

  if (-not $DryRun) { Remove-Item -Path $outputFile -ErrorAction SilentlyContinue; Remove-Item -Recurse -Path $reportDir -ErrorAction SilentlyContinue }

  Write-Host ""; Write-Color "=== Running: $scenarioName ===" Green

  $jmeterCmd = "jmeter -n -t `"jmeter/scenarios/$scenarioFile`" -Jtarget.host=localhost -Jtarget.port=$Port -l `"$outputFile`" -e -o `"$reportDir`""

  if ($DryRun) { Write-Color "DRYRUN: $jmeterCmd" Yellow }
  else {
    & jmeter -n -t "jmeter/scenarios/$scenarioFile" -Jtarget.host=localhost -Jtarget.port=$Port -l "$outputFile" -e -o "$reportDir"
    if ($LASTEXITCODE -eq 0) {
      Write-Color "(OK) $scenarioName completed successfully" Green
      Write-Color "  Results: $outputFile" Yellow
      Write-Color "  Report:  $reportDir/index.html" Yellow
    } else {
      Write-Color "(FAIL) $scenarioName failed" Red
    }
  }
}

function Export-Metrics {
  $metricsFile = "${ResultsDir}/metrics-${VariantName}-$(Get-Date -Format yyyyMMdd-HHmmss).txt"
  Write-Host ""; Write-Color "Exporting Prometheus metrics..." Yellow
  if ($DryRun) { Write-Color "DRYRUN: curl http://localhost:$Port/actuator/prometheus -> $metricsFile" Yellow }
  else {
    try {
      if ($Variant -eq 'a') { Invoke-WebRequest -UseBasicParsing -Uri 'http://localhost:9091/metrics' -OutFile $metricsFile -ErrorAction Stop }
      else { Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:$Port/actuator/prometheus" -OutFile $metricsFile -ErrorAction Stop }
      Write-Color "✓ Metrics exported to: $metricsFile" Green
    } catch {
      Write-Color "✗ Failed to export metrics: $_" Red
    }
  }
}

try {
  # Ensure we always stop variant on exit
  Start-Variant

  if ($Scenario -eq 'all') {
    $scenarios = @('1-read-heavy.jmx','2-join-filter.jmx','3-mixed-writes.jmx','4-heavy-body.jmx')
    foreach ($s in $scenarios) {
      Run-JMeter $s
      Write-Color "Cooldown period (60s)..." Yellow
      if (-not $DryRun) { Start-Sleep -Seconds 60 }
    }
  } else {
    Run-JMeter "${Scenario}.jmx"
  }

  Export-Metrics

  Write-Host ""; Write-Color "=== Benchmark Completed Successfully! ===" Green
  Write-Host ""
  Write-Color "Results location: $ResultsDir/" Yellow
  Write-Color "View reports: Open HTML files in browser" Yellow

} catch {
  Write-Color "ERROR: $_" Red
  throw
} finally {
  Stop-Variant
}
