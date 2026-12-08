# Build the tree-sitter-scheme shared library for ast-grep on Windows.
# Usage: .\tools\ast-grep\setup.ps1
$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$CacheDir = Join-Path $Root ".cache\ast-grep"
$RepoDir = Join-Path $CacheDir "tree-sitter-scheme"
$OutDll = Join-Path $CacheDir "scheme-windows-x86_64.dll"
$Rev = if ($env:TREE_SITTER_SCHEME_REV) { $env:TREE_SITTER_SCHEME_REV } else { "45c72463ac4260ef6e07d1c0642ed43d4e9957b4" }

New-Item -ItemType Directory -Force $CacheDir | Out-Null

function Invoke-Checked {
    param([string]$Label, [scriptblock]$Command)
    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw "$Label failed with exit code $LASTEXITCODE"
    }
}

if (-not (Test-Path (Join-Path $RepoDir ".git"))) {
    Remove-Item -Recurse -Force $RepoDir -ErrorAction SilentlyContinue
    Invoke-Checked "git init" { git init -q $RepoDir }
    Invoke-Checked "git remote add" { git -C $RepoDir remote add origin https://github.com/6cdh/tree-sitter-scheme }
    Invoke-Checked "git fetch" { git -C $RepoDir fetch --depth 1 origin $Rev }
    Invoke-Checked "git checkout" { git -C $RepoDir checkout -q FETCH_HEAD }
}

$ccName = if ($env:CC) { $env:CC } else { "clang" }
$clang = Get-Command $ccName -ErrorAction SilentlyContinue
if (-not $clang) {
    throw "$ccName not found in PATH; install clang or set CC"
}

Invoke-Checked "compile tree-sitter-scheme" {
    & $clang.Source -shared -O2 `
        -I (Join-Path $RepoDir "src") `
        (Join-Path $RepoDir "src\parser.c") `
        "-Wl,--export-all-symbols" `
        -o $OutDll
}

Write-Host "Built $OutDll"
