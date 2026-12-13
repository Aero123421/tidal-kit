param(
    [ValidateSet("projects","commands","jobs","worker","changes","compose","stream","choose","logs","editor","gallery","demo","studio","hybrid")]
    [string]$App = "demo",
    [Parameter(ValueFromRemainingArguments=$true)] [string[]]$AppArgs
)
$ErrorActionPreference = "Stop"
$binary = Join-Path $PSScriptRoot "dist/windows-x64/bin/$App.exe"
if (-not (Test-Path -LiteralPath $binary)) { $binary = Join-Path $PSScriptRoot "zig-out/bin/$App.exe" }
& $binary @AppArgs
exit $LASTEXITCODE
