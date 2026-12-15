param(
    [ValidateSet("projects","commands","jobs","worker","review","changes","compose","stream","choose","logs","files","editor","gallery","demo","studio","hybrid","inspect","preferences","scroll-form","sheet","timings","plot","easing","palette","contact-sheet","meter","help")]
    [string]$App = "demo",
    [Parameter(ValueFromRemainingArguments=$true)] [string[]]$AppArgs,
    [switch]$Local
)
$ErrorActionPreference = "Stop"
if ($App -eq "help" -or (-not $PSBoundParameters.ContainsKey("App") -and
    $AppArgs.Count -eq 1 -and $AppArgs[0] -in "-h", "--help")) {
    $choices = $MyInvocation.MyCommand.Parameters["App"].Attributes |
        Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
    "Usage: .\demo.ps1 [-Local] [app] [arguments]"
    "Apps: " + (($choices.ValidValues -ne "help") -join " ")
    ""
    "  .\demo.ps1 gallery              Explore five interactive views"
    "  .\demo.ps1 files                Browse the current directory"
    "  .\demo.ps1 inspect              Compare two maps"
    "  .\demo.ps1 plot                 Explore a spectrum"
    "  .\demo.ps1 projects --svg       Export the project list to stdout"
    "  .\demo.ps1 <app> --help         Show options without starting an app"
    "  .\demo.ps1 -Local choose        Use only zig-out/bin, ignoring dist"
    exit 0
}
$name = if ($App -eq "review") { "tidal-review" } else { $App }
$binary = Join-Path $PSScriptRoot "dist/windows-x64/bin/$name.exe"
if ($Local -or -not (Test-Path -LiteralPath $binary -PathType Leaf)) {
    $binary = Join-Path $PSScriptRoot "zig-out/bin/$name.exe"
}
if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) {
    [Console]::Error.WriteLine("Cannot find $binary. From the project root, run zig build apps -Dapp=$App with Zig 0.14.1.")
    exit 1
}
& $binary @AppArgs
exit $LASTEXITCODE
