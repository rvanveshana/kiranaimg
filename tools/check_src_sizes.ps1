$ErrorActionPreference = "Stop"
$krnLimit = 450
$zigLimit = 800
$violations = @()
$roots = @("src", "lib", "tests", "tools")
foreach ($r in $roots) {
    if (-not (Test-Path $r)) { continue }
    Get-ChildItem -Path $r -Recurse -File | Where-Object { $_.Extension -in @(".zig", ".krn", ".ps1") } | ForEach-Object {
        $limit = if ($_.Extension -eq ".zig") { $zigLimit } else { $krnLimit }
        $content = Get-Content $_.FullName
        $lines = if ($_.Extension -eq ".krn") {
            @($content | Where-Object { $_.TrimStart() -notlike '##*' }).Count
        } else {
            @($content).Count
        }
        if ($lines -gt $limit) {
            $violations += [PSCustomObject]@{ File = $_.FullName; Lines = $lines; Limit = $limit }
        }
    }
}
if ($violations.Count -gt 0) {
    $violations | Format-Table -AutoSize
    exit 1
}
Write-Host "All kiranaimg files satisfy line budgets (.krn non-KDoc/.ps1 <= $krnLimit, .zig <= $zigLimit)."
