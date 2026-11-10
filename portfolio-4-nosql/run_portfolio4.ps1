# =====================================================================
# MIT 8103 Portfolio 4: migrate KoboTrust to MongoDB and run every test.
# Usage (from this folder):  .\run_portfolio4.ps1 [-Reexport] [-Workers 8] [-StressSeconds 20]
#
# Needs: PostgreSQL database kobotrust_perf (built by ..\portfolio-2-query-optimisation\run_portfolio2.ps1),
#        MongoDB 9 + mongosh + Database Tools (see ..\SETUP.md).
# Takes about 3 minutes (+2 minutes if the JSON export is regenerated).
# =====================================================================
param([switch]$Reexport, [int]$Workers = 8, [int]$StressSeconds = 20)
$ErrorActionPreference = 'Continue'   # native-command stderr is not fatal; exit codes are checked

if (-not (Get-Command psql -ErrorAction SilentlyContinue)) { $env:Path += ';C:\Program Files\PostgreSQL\16\bin' }
$mongosh = (Get-Command mongosh -ErrorAction SilentlyContinue).Source
if (-not $mongosh) { $mongosh = "$env:LOCALAPPDATA\Programs\mongosh\mongosh.exe" }
$mongoimport = 'C:\Program Files\MongoDB\Tools\100\bin\mongoimport.exe'
$env:PGHOST = 'localhost'; $env:PGUSER = 'postgres'
$uri  = 'mongodb://127.0.0.1:27018/?replicaSet=kobotrust-rs'
$here = $PSScriptRoot
$ev   = Join-Path $here 'evidence'
New-Item -ItemType Directory -Force $ev, (Join-Path $here 'export') | Out-Null
Set-Location $here   # mongosh load('common.js') is relative to the current folder

function Run-Mongo([string]$File, [string]$Out, [string]$Eval = '') {
    $evalArg = if ($Eval) { "--eval `"$Eval`"" } else { '' }
    cmd /c "`"$mongosh`" `"$uri`" --quiet $evalArg --file $File > `"$(Join-Path $ev $Out)`" 2>&1"
    if ($LASTEXITCODE -ne 0) { Write-Host "  WARNING: $File exited with $LASTEXITCODE (see evidence\$Out)" }
}

$t0 = Get-Date
Write-Host '1/8 Replica set'
& (Join-Path $here 'start_replica_set.ps1')

if ($Reexport -or -not (Test-Path (Join-Path $here 'export\transactions.json'))) {
    Write-Host '2/8 Exporting from PostgreSQL kobotrust_perf (about 2 minutes)'
    $s = Get-Date
    cmd /c "psql -w -d kobotrust_perf -f 01_export_from_postgres.sql > `"$(Join-Path $ev '01_export_output.txt')`" 2>&1"
    if ($LASTEXITCODE -ne 0) { throw 'export failed: is kobotrust_perf built? (run Portfolio 2 first)' }
    Add-Content (Join-Path $ev '01_export_output.txt') "export wall time: $([int]((Get-Date) - $s).TotalSeconds) s"
} else {
    Write-Host '2/8 Using existing export\*.json (pass -Reexport to regenerate)'
}

Write-Host '3/8 Collections with validators'
Run-Mongo '02_create_collections.js' '02_collections_output.txt'

Write-Host '4/8 mongoimport'
$imp = Join-Path $ev '03_import_output.txt'
Set-Content $imp "mongoimport into kobotrust @ $uri`r`n"
foreach ($c in 'kyc_tiers', 'gl_accounts', 'customers', 'transactions') {
    $s = Get-Date
    $lines = cmd /c "`"$mongoimport`" --uri `"mongodb://127.0.0.1:27018/kobotrust?replicaSet=kobotrust-rs`" --collection $c --file export\$c.json --numInsertionWorkers 4 2>&1"
    $last = ($lines | Where-Object { $_ -match 'imported successfully' }) -replace '^\S+\s+', ''
    Add-Content $imp ("{0,-13} {1}  ({2:N1} s)" -f $c, $last, ((Get-Date) - $s).TotalSeconds)
}
Run-Mongo '06_verify.js' '04_migration_verify.txt' "const LABEL='migration from PostgreSQL'"

Write-Host '5/8 Queries and indexes (explain executionStats)'
Start-Sleep -Seconds 15   # let the CPU cool after the import (see Portfolio 2 README 5.1)
Run-Mongo '03_queries_indexes.js' '05_queries_indexes_output.txt'

Write-Host '6/8 Transactions'
Run-Mongo '04_transactions.js' '06_transactions_output.txt'

Write-Host "7/8 Stress test: $Workers workers x $StressSeconds s"
$procs = 1..$Workers | ForEach-Object {
    Start-Process -FilePath $mongosh -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $env:TEMP "p4_worker_$_.txt") `
        -ArgumentList @("`"$uri`"", '--quiet', '--eval', "`"const WORKER=$_, SECONDS=$StressSeconds`"", '--file', '05_stress_worker.js')
}
$procs | Wait-Process
$stats = 1..$Workers | ForEach-Object { Get-Content (Join-Path $env:TEMP "p4_worker_$_.txt") | Where-Object { $_ -match '^\{' } | ConvertFrom-Json }
$sum = [pscustomobject]@{
    worker = 'TOTAL'
    transfers = ($stats | Measure-Object transfers -Sum).Sum
    success   = ($stats | Measure-Object success -Sum).Sum
    failed    = ($stats | Measure-Object failed -Sum).Sum
    attempts  = ($stats | Measure-Object attempts -Sum).Sum
    retried   = ($stats | Measure-Object retried -Sum).Sum
    errors    = ($stats | Measure-Object errors -Sum).Sum
    seconds   = $StressSeconds
}
$report = @("Stress test: $Workers concurrent mongosh workers x $StressSeconds s, random transfers between the 6 funded sample accounts",
            "Each transfer = one multi-document transaction (transferFunds in common.js); 'attempts' > 'transfers' means withTransaction retried after a WriteConflict.", '')
$report += (@($stats) + $sum | Select-Object worker, transfers, success, failed, attempts, retried, errors, seconds | Format-Table -AutoSize | Out-String).TrimEnd()
$report += ''
$report += ('Throughput: {0:N1} transfers/s; transfers that needed at least one retry: {1} ({2:P1})' -f ($sum.transfers / $StressSeconds), $sum.retried, ($sum.retried / [math]::Max(1, $sum.transfers)))
$report | Set-Content (Join-Path $ev '07_stress_workers.txt')
Run-Mongo '06_verify.js' '08_stress_verify.txt' "const LABEL='after the $Workers-worker stress test'"

Write-Host '8/8 Graph, key-value, analytics and sample documents'
Run-Mongo '07_graph_keyvalue.js' '09_graph_keyvalue_output.txt'
Run-Mongo '08_sample_documents.js' '10_sample_documents.txt'

$ver = (& $mongosh $uri --quiet --eval 'db.version()').Trim()
@"
Run date      : $(Get-Date -Format 'yyyy-MM-dd HH:mm')
MongoDB       : $ver, replica set kobotrust-rs (1 member, 127.0.0.1:27018), WiredTiger cache 0.5 GB
mongosh       : $((& $mongosh --version).Trim())
CPU           : $((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim())
Total runtime : $([int]((Get-Date) - $t0).TotalSeconds) s
"@ | Set-Content -Encoding utf8 (Join-Path $ev '00_test_environment.txt')
Write-Host "Done in $([int]((Get-Date) - $t0).TotalSeconds) s. Evidence in evidence\"
