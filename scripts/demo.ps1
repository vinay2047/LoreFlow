<#
.SYNOPSIS
  Start Kokoro, FastAPI, ADB port forwarding, and Flutter on a connected Android device.
.EXAMPLE
  .\scripts\demo.ps1
  .\scripts\demo.ps1 -Wireless
  .\scripts\demo.ps1 -NoKokoro
  .\scripts\demo.ps1 -Model ollama
  .\scripts\demo.ps1 -Emulator
#>
[CmdletBinding()]
param(
  [ValidateSet('gemini', 'ollama')]
  [string]$Model = 'gemini',
  [switch]$NoKokoro,
  [switch]$Emulator,
  [switch]$Wireless,
  [string]$DeviceId = ''
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

# Load .env if present (without overriding explicit parameters).
$envFile = Join-Path $Root '.env'
if (Test-Path $envFile) {
  Get-Content $envFile | ForEach-Object {
    if ($_ -match '^\s*([^#\s=]+)\s*=\s*(.*)$') {
      $name = $matches[1].Trim()
      $value = $matches[2].Trim()
      if (-not [Environment]::GetEnvironmentVariable($name, 'Process')) {
        [Environment]::SetEnvironmentVariable($name, $value, 'Process')
      }
    }
  }
}

$provider = if ($Model -eq 'ollama') { 'ollama' } else { 'gemini' }
$env:LOREFLOW_MODEL_PROVIDER = $provider
if (-not $env:LOREFLOW_PACKAGE_ROOT) { $env:LOREFLOW_PACKAGE_ROOT = Join-Path $Root 'content\generated' }
if (-not $env:LOREFLOW_RECAP_ROOT) { $env:LOREFLOW_RECAP_ROOT = Join-Path $Root 'content\recaps' }

$venvPython = Join-Path $Root '.venv\Scripts\python.exe'
if (-not (Test-Path $venvPython)) {
  throw "Missing .venv\Scripts\python.exe. Create the virtual environment first."
}
if (-not (Test-Path (Join-Path $env:LOREFLOW_PACKAGE_ROOT 'catalog.json'))) {
  throw "Missing content packages in $env:LOREFLOW_PACKAGE_ROOT."
}
if ($provider -eq 'gemini' -and -not $env:GEMINI_API_KEY) {
  throw "GEMINI_API_KEY is not set in .env or environment."
}

$adb = $null
if (-not $Emulator -and -not $Wireless) {
  $adb = Get-Command adb -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
  if (-not $adb) {
    $sdkAdb = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
    if (Test-Path $sdkAdb) { $adb = $sdkAdb } else { throw "adb.exe not found." }
  }
}

$logDir = Join-Path $Root '.loreflow\logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

function Test-LocalPort([int]$Port) {
  $client = [System.Net.Sockets.TcpClient]::new()
  try {
    $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
    if ($iar.AsyncWaitHandle.WaitOne(200)) {
      $client.EndConnect($iar)
      return $true
    }
    return $false
  } catch {
    return $false
  } finally {
    $client.Dispose()
  }
}

function Wait-LocalPort([int]$Port, [System.Diagnostics.Process]$Process, [string]$Name, [int]$TimeoutSeconds = 30) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    if ($Process.HasExited) {
      throw "$Name exited early with code $($Process.ExitCode). Check logs in $logDir."
    }
    if (Test-LocalPort $Port) { return }
    Start-Sleep -Milliseconds 300
  }
  throw "Timed out waiting for $Name on 127.0.0.1:$Port."
}

$started = @()
try {
  if ($Wireless) {
    $env:LOREFLOW_BIND_HOST = '0.0.0.0'
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
      Where-Object { $_.IPAddress -ne '127.0.0.1' -and $_.IPAddress -notlike '169.254.*' -and $_.AddressState -eq 'Preferred' } |
      Select-Object -ExpandProperty IPAddress)
    Write-Host "==> Wireless mode: binding FastAPI & Kokoro to 0.0.0.0"
    if ($ips.Count -gt 0) {
      Write-Host "==> Laptop IPv4 address(es): $($ips -join ', ')"
      Write-Host "    Enter one of these in LoreFlow -> Listening settings -> Server host."
    }
  } elseif (-not $Emulator) {
    $devices = @(& $adb devices | ForEach-Object {
      if ($_ -match '^(\S+)\s+device$' -and $matches[1] -notmatch '^emulator-') { $matches[1] }
    })
    if (-not $DeviceId) {
      if ($devices.Count -eq 0) { throw "No authorized USB Android device found. Enable USB debugging and connect your phone." }
      if ($devices.Count -gt 1) { throw "Multiple USB devices found ($($devices -join ', ')). Pass -DeviceId <id>." }
      $DeviceId = $devices[0]
    }
    Write-Host "==> Forwarding ports 8000 and 8002 to $DeviceId"
    & $adb -s $DeviceId reverse tcp:8000 tcp:8000 | Out-Null
    & $adb -s $DeviceId reverse tcp:8002 tcp:8002 | Out-Null
  }

  if (-not $NoKokoro) {
    if (Test-LocalPort 8002) {
      Write-Host "==> Kokoro already listening on 127.0.0.1:8002"
    } else {
      $kokoroDir = if ($env:LOREFLOW_KOKORO_DIR) { $env:LOREFLOW_KOKORO_DIR } else { Join-Path $env:USERPROFILE '.cache\loreflow\kokoro' }
      $kokoroPy = Join-Path $kokoroDir '.venv\Scripts\python.exe'
      $kokoroModel = Join-Path $kokoroDir 'kokoro-v1.0.int8.onnx'
      $kokoroVoices = Join-Path $kokoroDir 'voices-v1.0.bin'
      if (-not (Test-Path $kokoroPy)) { throw "Missing Kokoro venv at $kokoroPy" }
      Write-Host "==> Starting Kokoro speech worker on 127.0.0.1:8002"
      $kokoroProc = Start-Process -FilePath $kokoroPy `
        -ArgumentList @('-m', 'service.kokoro_speech', $kokoroModel, $kokoroVoices) `
        -WorkingDirectory $Root -NoNewWindow -PassThru `
        -RedirectStandardOutput (Join-Path $logDir 'kokoro.log') `
        -RedirectStandardError (Join-Path $logDir 'kokoro.err.log')
      $started += $kokoroProc
      Wait-LocalPort 8002 $kokoroProc 'Kokoro' 30
    }
  }

  if (Test-LocalPort 8000) {
    Write-Host "==> FastAPI already listening on 127.0.0.1:8000"
  } else {
    Write-Host "==> Starting FastAPI answer service ($provider) on 127.0.0.1:8000"
    $backendProc = Start-Process -FilePath $venvPython `
      -ArgumentList @('-m', 'service') `
      -WorkingDirectory $Root -NoNewWindow -PassThru `
      -RedirectStandardOutput (Join-Path $logDir 'backend.log') `
      -RedirectStandardError (Join-Path $logDir 'backend.err.log')
    $started += $backendProc
    Wait-LocalPort 8000 $backendProc 'FastAPI' 60
  }

  if ($Wireless) {
    Write-Host "==> Backend ready for wireless phone demo! Press Enter to stop."
    Read-Host | Out-Null
  } else {
    Write-Host "==> Launching Flutter app"
    Set-Location (Join-Path $Root 'app')
    $flutterArgs = @('run')
    if ($DeviceId) { $flutterArgs += @('-d', $DeviceId) }
    if (-not $Emulator) { $flutterArgs += '--dart-define=LOREFLOW_USB_DEMO=true' }
    & flutter @flutterArgs
  }
} finally {
  Set-Location $Root
  foreach ($proc in $started) {
    if ($proc -and -not $proc.HasExited) {
      Write-Host "==> Stopping background process (PID $($proc.Id))"
      Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
  }
}
