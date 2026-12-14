param(
    [ValidateSet("projects","commands","jobs","worker","review","changes","compose","stream","choose","logs","editor","gallery","demo","studio","hybrid","inspect","scroll-form","sheet","timings","plot","easing","palette","contact-sheet","meter")]
    [string]$App = "demo",
    [Parameter(ValueFromRemainingArguments=$true)] [string[]]$AppArgs
)
$ErrorActionPreference = "Stop"
$name = if ($App -eq "review") { "tidal-review" } else { $App }
$binary = Join-Path $PSScriptRoot "dist/windows-x64/bin/$name.exe"
if (-not (Test-Path -LiteralPath $binary)) { $binary = Join-Path $PSScriptRoot "zig-out/bin/$name.exe" }
& $binary @AppArgs
exit $LASTEXITCODE
