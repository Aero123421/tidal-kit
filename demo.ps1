param(
    [ValidateSet("demo","studio","hybrid","editor","monitor","momus","gallery")]
    [string]$App = "demo",
    [Parameter(ValueFromRemainingArguments=$true)] [string[]]$AppArgs
)
$ErrorActionPreference = "Stop"
$binary = Join-Path $PSScriptRoot "dist/windows-x64/bin/$App.exe"
if (-not (Test-Path -LiteralPath $binary)) { $binary = Join-Path $PSScriptRoot "zig-out/bin/$App.exe" }
& $binary @AppArgs
exit $LASTEXITCODE
