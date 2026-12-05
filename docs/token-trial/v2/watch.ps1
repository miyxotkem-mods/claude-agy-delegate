# Live view of a trial run: finished jobs, running jobs and the Gemini rounds inside them.
# usage: powershell -File watch.ps1 <RUNS dir>     (Ctrl-C to stop)
param([Parameter(Mandatory = $true)][string]$Runs)
$jobs = (Get-Content (Join-Path $PSScriptRoot 'jobs.txt') | Where-Object { $_.Trim() }).Count
while ($true) {
    Clear-Host
    $done = @()
    $doneFile = Join-Path $Runs 'done.txt'
    if (Test-Path $doneFile) { $done = @(Get-Content $doneFile) }
    $doneIds = $done | ForEach-Object { ($_ -split ' ')[0] }
    Write-Host ("Token trial  {0}   finished {1}/{2}" -f (Get-Date -Format 'HH:mm:ss'), $done.Count, $jobs) -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Finished:' -ForegroundColor Green
    foreach ($l in $done) { Write-Host "  $l" }
    Write-Host ''
    Write-Host 'Running:' -ForegroundColor Yellow
    Get-ChildItem $Runs -Directory -ErrorAction SilentlyContinue | Where-Object { $doneIds -notcontains $_.Name } | ForEach-Object {
        $age = [int]((Get-Date) - $_.CreationTime).TotalSeconds
        $extra = ''
        $led = Join-Path $_.FullName '.agy\ledger.jsonl'
        $agyRuns = @(Get-ChildItem (Join-Path $_.FullName '.agy') -Filter 'run-*.json' -ErrorAction SilentlyContinue)
        if ($agyRuns.Count) { $extra = "  gemini rounds started: $($agyRuns.Count)" }
        if (Test-Path $led) {
            $last = Get-Content $led | Select-Object -Last 1 | ConvertFrom-Json
            $extra += "  last: $($last.tier) -> $($last.model), $($last.tokens) tok"
        }
        Write-Host ("  {0,-34} {1,5}s{2}" -f $_.Name, $age, $extra)
    }
    if ($done.Count -ge $jobs) { Write-Host ''; Write-Host 'All jobs finished.' -ForegroundColor Cyan; break }
    Start-Sleep -Seconds 5
}
