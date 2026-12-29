# Builds the `slopusage` tool for Windows into dist\: script\build_tool.ps1 <version>
# It needs Swift for Windows (swift.org/install). The Swift and C++ runtimes go in the zip.
param([Parameter(Mandatory)][ValidatePattern('^[0-9A-Za-z.-]+$')][string]$Version)

$ErrorActionPreference = "Stop"
$PSNativeCommandUseErrorActionPreference = $true
Set-Location (Join-Path $PSScriptRoot "..")

$versionFile = "Sources\SlopUsageTool\ToolVersion.swift"
$original = Get-Content $versionFile -Raw
try {
    Set-Content $versionFile ($original -replace '"dev"', "`"$Version`"") -NoNewline
    swift build -c release --product slopusage-tool
    $bin = swift build -c release --product slopusage-tool --show-bin-path
} finally {
    Set-Content $versionFile $original -NoNewline
}

$out = "dist\windows"
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory $out | Out-Null
Copy-Item "$bin\slopusage-tool.exe" "$out\slopusage.exe"

$runtime = Split-Path (Get-Command swiftCore.dll).Source
Get-ChildItem $runtime -Filter *.dll | Where-Object { $_.Name -notmatch 'XCTest|Testing' } | Copy-Item -Destination $out
foreach ($name in "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll") { Copy-Item "$env:SystemRoot\System32\$name" $out }

# It has to start with only what is in the folder.
$path = $env:PATH
$env:PATH = "$env:SystemRoot\System32"
try { & "$out\slopusage.exe" version } finally { $env:PATH = $path }

$file = "slopusage-windows-x86_64.zip"
Compress-Archive "$out\*" "dist\$file" -Force
"$((Get-FileHash "dist\$file" -Algorithm SHA256).Hash.ToLower())  $file" | Set-Content "dist\$file.sha256" -NoNewline
Write-Host "Built dist\$file"
