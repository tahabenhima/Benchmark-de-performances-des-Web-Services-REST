<#
.SYNOPSIS
  Setup script for Benchmark-REST on Windows (PowerShell).

DESCRIPTION
  This script performs the same high-level checks and actions as the original
  `setup.sh` but adapted for PowerShell. It supports a -DryRun switch that will
  print what it would do without executing external commands (safe to run).

USAGE
  .\setup.ps1 [-DryRun]

#>

param(
  [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Color($Text, $Color = 'White') {
  Write-Host $Text -ForegroundColor $Color
}

Write-Color "=== REST Performance Benchmark Setup ===" Green
Write-Host ""

Write-Color "Checking prerequisites..." Yellow

function Check-Command($name, [switch]$optional) {
  $cmd = Get-Command $name -ErrorAction SilentlyContinue
  if ($null -eq $cmd) {
    if ($optional) {
      Write-Color "⚠ $name not found in PATH" Yellow
    } else {
      Write-Color "(FAIL) $name not found" Red
      throw "Missing prerequisite: $name"
    }
  } else {
    try {
      $ver = & $name --version 2>&1 | Select-Object -First 1
    } catch {
      try { $ver = & $name -version 2>&1 | Select-Object -First 1 } catch { $ver = "(version unknown)" }
    }
  Write-Color "(OK) $name $ver" Green
  }
}

try {
  Check-Command java
  Check-Command mvn
  Check-Command docker
  # Docker Compose: could be `docker-compose` or modern `docker compose`
  if (-not (Get-Command docker-compose -ErrorAction SilentlyContinue)) {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
      throw 'docker or docker-compose not found'
    }
  } else {
    Write-Color "(OK) docker-compose found" Green
  }

  if (Get-Command jmeter -ErrorAction SilentlyContinue) {
  Write-Color "(OK) JMeter found" Green
  } else {
  Write-Color "(WARN) JMeter not found in PATH" Yellow
  Write-Color "  Please install JMeter or add it to PATH" Yellow
  }

  Write-Host ""

  Write-Color "Building applications..." Yellow
  if ($DryRun) {
    Write-Color "DRYRUN: mvn clean install -DskipTests" Yellow
  } else {
    & mvn clean install -DskipTests
  }

  Write-Host ""
  Write-Color "Starting infrastructure (PostgreSQL, Prometheus, Grafana, InfluxDB)..." Yellow
  if ($DryRun) {
    Write-Color "DRYRUN: docker-compose up -d postgres prometheus grafana influxdb (from ./docker)" Yellow
  } else {
    Push-Location -Path "docker"
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
      & docker-compose up -d postgres prometheus grafana influxdb
    } else {
      # try modern `docker compose`
      & docker compose up -d postgres prometheus grafana influxdb
    }
    Pop-Location
  }

  Write-Color "Waiting for services to start (45s)..." Yellow
  if (-not $DryRun) { Start-Sleep -Seconds 45 }

  Write-Host ""
  Write-Color "Checking service health..." Yellow

  function Test-Http($url) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Uri $url -TimeoutSec 10 -ErrorAction Stop
      return $true
    } catch {
      return $false
    }
  }

  if ($DryRun) { Write-Color "DRYRUN: check Prometheus http://localhost:9090/-/healthy" Yellow }
  else { if (Test-Http 'http://localhost:9090/-/healthy') { Write-Color "(OK) Prometheus is healthy" Green } else { Write-Color "(FAIL) Prometheus is not responding" Red } }

  if ($DryRun) { Write-Color "DRYRUN: check Grafana http://localhost:3000/api/health" Yellow }
  else { if (Test-Http 'http://localhost:3000/api/health') { Write-Color "(OK) Grafana is healthy" Green } else { Write-Color "(WARN) Grafana might still be starting" Yellow } }

  if ($DryRun) { Write-Color "DRYRUN: check InfluxDB http://localhost:8086/health" Yellow }
  else { if (Test-Http 'http://localhost:8086/health') { Write-Color "(OK) InfluxDB is healthy" Green } else { Write-Color "(FAIL) InfluxDB is not responding" Red } }

  # Database readiness checks using docker-compose exec
  if ($DryRun) {
    Write-Color "DRYRUN: docker-compose exec -T postgres pg_isready -U benchmark" Yellow
  } else {
    Push-Location -Path "docker"
    try {
      if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        & docker-compose -f docker-compose.yml exec -T postgres pg_isready -U benchmark > $null 2>&1
      } else { & docker compose -f docker-compose.yml exec -T postgres pg_isready -U benchmark > $null 2>&1 }
  Write-Color "(OK) PostgreSQL readiness command executed" Green
    } catch {
    Write-Color "(FAIL) PostgreSQL is not responding" Red
    }
    Pop-Location
  }

  Write-Host ""
  Write-Color "Verifying database initialization..." Yellow

  if ($DryRun) {
  Write-Color "DRYRUN: run psql queries to count category and item rows" Yellow
  } else {
    Push-Location -Path "docker"
    try {
      $catCmd = 'psql -U benchmark -d benchmark -t -c "SELECT COUNT(*) FROM category;"'
      $itemCmd = 'psql -U benchmark -d benchmark -t -c "SELECT COUNT(*) FROM item;"'
      if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        $CATEGORY_COUNT = (& docker-compose exec -T postgres bash -lc $catCmd) -replace '\\s',''
        $ITEM_COUNT = (& docker-compose exec -T postgres bash -lc $itemCmd) -replace '\\s',''
      } else {
        $CATEGORY_COUNT = (& docker compose exec -T postgres bash -lc $catCmd) -replace '\\s',''
        $ITEM_COUNT = (& docker compose exec -T postgres bash -lc $itemCmd) -replace '\\s',''
      }
    } catch {
      $CATEGORY_COUNT = '0'
      $ITEM_COUNT = '0'
    }
    Pop-Location

    [int]$catN = 0; [int]$itemN = 0
    [int]::TryParse($CATEGORY_COUNT, [ref]$catN) | Out-Null
    [int]::TryParse($ITEM_COUNT, [ref]$itemN) | Out-Null

    if ($catN -ge 2000 -and $itemN -ge 100000) {
      Write-Color "(OK) Database initialized: $catN categories, $itemN items" Green
    } else {
      Write-Color "(WARN) Database might still be initializing" Yellow
      Write-Color "  Categories: $catN / 2000" Yellow
      Write-Color "  Items: $itemN / 100000" Yellow
    }
  }

  Write-Host ""
  New-Item -ItemType Directory -Path "jmeter/results" -Force | Out-Null
  Write-Color "(OK) Created results directory" Green

  Write-Host ""
  Write-Color "=== Setup Complete! ===" Green
  Write-Host ""
  Write-Color "Access Points:" Yellow
  Write-Host "  - Grafana:    http://localhost:3000 (admin/admin)"
  Write-Host "  - Prometheus: http://localhost:9090"
  Write-Host "  - InfluxDB:   http://localhost:8086 (admin/adminadmin)"
  Write-Host ""
  Write-Color "Next Steps:" Yellow
  Write-Host "  1. Run benchmarks with: .\run-benchmark.ps1 -Variant a -Scenario all"
  Write-Host "  2. View monitoring dashboards in Grafana"
  Write-Host "  3. Analyze results in jmeter/results/"

} catch {
  Write-Color "ERROR: $_" Red
  exit 1
}
