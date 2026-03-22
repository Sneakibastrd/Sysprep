# Prep-And-Sysprep.ps1
# Purpose: Remove handwriting blockers, harden against re-staging, then run Sysprep.
# Run as: Administrator

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------
# 0) Start logging
# ---------------------------
$log = 'C:\Windows\Temp\PrepSysprep.log'
"[$(Get-Date -Format s)] Starting cleanup + sysprep" | Add-Content $log

function Write-Info($msg)  { Write-Host $msg; "[$(Get-Date -Format s)] $msg" | Add-Content $log }
function Write-Warn($msg)  { Write-Warning $msg; "[$(Get-Date -Format s)] WARN: $msg" | Add-Content $log }
function Write-Err ($msg)  { Write-Error $msg; "[$(Get-Date -Format s)] ERROR: $msg" | Add-Content $log }

# ---------------------------
# 1) Sanity checks
# ---------------------------
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] "Administrator")) {
  Write-Err "Please run this script as Administrator."
  exit 1
}

$sysprepPath = "$env:WINDIR\System32\Sysprep\Sysprep.exe"
if (-not (Test-Path $sysprepPath)) {
  Write-Err "Sysprep not found at $sysprepPath"
  exit 1
}

# ---------------------------
# 2) Stop services that re-stage Store apps/updates
# ---------------------------
Write-Info "Stopping update/app services…"
$services = 'wuauserv','bits','DoSvc','ClipSVC','AppXSvc'
foreach ($s in $services) {
  try {
    $svc = Get-Service $s -ErrorAction Stop
    if ($svc.Status -ne 'Stopped') { Stop-Service $s -Force -ErrorAction Stop }
  } catch { Write-Warn "Couldn’t stop service $s: $($_.Exception.Message)" }
}

# ---------------------------
# 3) Disable Store auto-updates (policy)
#    2 = Turn off Automatic Download and Install of updates
# ---------------------------
try {
  New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' -Force | Out-Null
  Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' -Name AutoDownload -Type DWord -Value 2
  Write-Info "Disabled Microsoft Store auto-updates via policy."
} catch { Write-Warn "Failed to set Store policy: $($_.Exception.Message)" }

# ---------------------------
# 4) Remove handwriting Appx for all users & deprovision
# ---------------------------
$matchPatterns = @(
  '*Microsoft.Ink.Handwriting*',
  '*Ink.Handwriting.Main.en-US*'
)

Write-Info "[Before] Appx packages matching handwriting:"
Get-AppxPackage -AllUsers *Ink.Handwriting* | Select Name, PackageFullName | Tee-Object -Variable BeforeAppx | Out-String | Add-Content $log

foreach ($pat in $matchPatterns) {
  # Remove per-user installs (all users)
  Get-AppxPackage -AllUsers $pat | ForEach-Object {
    $pkg = $_.PackageFullName
    try {
      Write-Info "Removing Appx (all users): $pkg"
      # Newer builds support -AllUsers switch; fallback if it errors
      try {
        Remove-AppxPackage -Package $pkg -AllUsers -ErrorAction Stop
      } catch {
        Write-Warn "Retry without -AllUsers for $pkg: $($_.Exception.Message)"
        Remove-AppxPackage -Package $pkg -ErrorAction Stop
      }
    } catch { Write-Warn "Remove-AppxPackage failed for $pkg: $($_.Exception.Message)" }
  }
}

# Deprovision (remove from image so NEW users don’t get it)
Get-AppxProvisionedPackage -Online |
  Where-Object { $_.DisplayName -like '*Ink.Handwriting*' } |
  ForEach-Object {
    try {
      Write-Info "Removing provisioned package: $($_.DisplayName)"
      Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null
    } catch { Write-Warn "Remove-AppxProvisionedPackage failed for $($_.DisplayName): $($_.Exception.Message)" }
  }

# Clean stray "Deprovisioned" registry keys that can trip Sysprep validation
$deprovRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned'
if (Test-Path $deprovRoot) {
  Get-ChildItem $deprovRoot | Where-Object Name -like '*Ink.Handwriting*' | ForEach-Object {
    try {
      Write-Info "Deleting Deprovisioned key: $($_.Name)"
      Remove-Item $_.PsPath -Recurse -Force -ErrorAction Stop
    } catch { Write-Warn "Failed deleting $($_.Name): $($_.Exception.Message)" }
  }
}

# ---------------------------
# 5) Remove handwriting Capability (FOD) so it can’t re-seed
# ---------------------------
$installedCaps = Get-WindowsCapability -Online |
  Where-Object { $_.Name -like 'Language.Handwriting*' -and $_.State -eq 'Installed' }

foreach ($cap in $installedCaps) {
  try {
    Write-Info "Removing capability: $($cap.Name)"
    Remove-WindowsCapability -Online -Name $cap.Name -ErrorAction Stop | Out-Null
  } catch { Write-Warn "Failed removing capability $($cap.Name): $($_.Exception.Message)" }
}

# ---------------------------
# 6) Show post-clean state
# ---------------------------
Write-Info "`n[After] Remaining handwriting Appx (all users):"
Get-AppxPackage -AllUsers *Ink.Handwriting* | Select Name, PackageFullName | Tee-Object -Variable AfterAppx | Out-String | Add-Content $log

Write-Info "`n[After] Remaining handwriting capabilities:"
Get-WindowsCapability -Online | Where-Object { $_.Name -like 'Language.Handwriting*' } | Select Name, State | Out-String | Add-Content $log

# If anything remains, warn but continue (Sysprep will tell us if it’s still a blocker)
if ($AfterAppx) { Write-Warn "Some handwriting Appx may remain. Sysprep will validate; check $log if it fails." }

# ---------------------------
# 7) Run Sysprep (blocks until complete)
# ---------------------------
Write-Info "Launching Sysprep: /oobe /generalize /shutdown (this can take a while)…"
try {
  Start-Process -FilePath $sysprepPath -ArgumentList "/oobe /generalize /shutdown" -Wait
  Write-Info "Sysprep exited (system should be shutting down)."
} catch {
  Write-Err "Sysprep process threw an exception: $($_.Exception.Message)"
  exit 2
}
