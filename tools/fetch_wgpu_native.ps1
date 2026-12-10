param(
    [string]$Version = "v29.0.1.1",
    [ValidateSet("gnu", "msvc")]
    [string]$Toolchain = "gnu",
    [ValidateSet("x86_64", "aarch64")]
    [string]$Arch = "x86_64",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$RepoRoot = Split-Path -Parent $PSScriptRoot
$TargetName = "windows-$Arch-$Toolchain"
$DestDir = Join-Path $RepoRoot ".cache\wgpu-native\$Version\$TargetName"
$StampFile = Join-Path $DestDir ".fetched"

if ((Test-Path $StampFile) -and (-not $Force)) {
    Write-Host "wgpu-native $Version ($TargetName) already cached at $DestDir"
    exit 0
}

$AssetName = "wgpu-$TargetName-release.zip"
$Url = "https://github.com/gfx-rs/wgpu-native/releases/download/$Version/$AssetName"
$TmpZip = Join-Path $env:TEMP "$AssetName"

New-Item -ItemType Directory -Force -Path $DestDir | Out-Null

Write-Host "Fetching $Url ..."
& curl.exe -fL --retry 3 --retry-delay 2 -o $TmpZip $Url
if ($LASTEXITCODE -ne 0) {
    throw "Failed to download $Url (exit code $LASTEXITCODE)"
}

Write-Host "Extracting to $DestDir ..."
Expand-Archive -Path $TmpZip -DestinationPath $DestDir -Force
Remove-Item -Force $TmpZip -ErrorAction SilentlyContinue

Set-Content -Path $StampFile -Value "$Version $TargetName"
Write-Host "Done: $DestDir"
