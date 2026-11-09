# =====================================================================
# MIT 8103 Portfolio 2: rebuild, measure, index, re-measure, report.
# Usage (from this folder):   .\run_portfolio2.ps1
#   -Cooldown <seconds>  pause before each benchmark (default 15)
#
# Needs PostgreSQL 16 and a pgpass.conf entry for postgres@localhost
# (see ../SETUP.md). Takes about 10 minutes. All output goes to evidence\.
# =====================================================================
param([int]$Cooldown = 15)
$ErrorActionPreference = 'Stop'

if (-not (Get-Command psql -ErrorAction SilentlyContinue)) {
    $env:Path += ';C:\Program Files\PostgreSQL\16\bin'
}
$env:PGHOST = 'localhost'
$env:PGUSER = 'postgres'
$db   = 'kobotrust_perf'
$here = $PSScriptRoot
$p1   = Join-Path $here '..\portfolio-1-database-design'
$ev   = Join-Path $here 'evidence'
New-Item -ItemType Directory -Force $ev | Out-Null

function Run-Sql([string]$File, [string]$Out, [string]$Extra = '') {
    cmd /c "psql -w -d $db $Extra -f `"$File`" > `"$Out`" 2>&1"
    if ($LASTEXITCODE -ne 0) { throw "psql failed on $File (see $Out)" }
}

function Bench([string]$Phase) {
    $qids = psql -w -d $db -tA -c "SELECT qid FROM perf.queries ORDER BY qid"
    foreach ($q in $qids) {
        # Cooling pause: this laptop CPU throttles under sustained load (README §5.1).
        # A fresh session per query gives every query the same starting conditions.
        Start-Sleep -Seconds $Cooldown
        psql -w -d $db -q -c "SELECT perf.bench('$Phase', '$q')" | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "bench failed for $q" }
        Write-Host "  $Phase $q done"
    }
}

$t0 = Get-Date
Write-Host '1/8 Rebuilding database from the Portfolio 1 scripts'
dropdb -w --if-exists $db
createdb -w $db
foreach ($f in '01_schema.sql', '02_seed_reference.sql', '03_seed_sample.sql') {
    psql -w -d $db -q -v ON_ERROR_STOP=1 -f (Join-Path $p1 $f) | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Portfolio 1 script $f failed" }
}

Write-Host '2/8 Bulk load (about 3 minutes)'
Run-Sql (Join-Path $here '01_bulk_data.sql') (Join-Path $ev '01_bulk_load_output.txt')
Run-Sql (Join-Path $here '02_define_queries.sql') (Join-Path $ev '02_workload_definition.txt')
# Flush the ~500 MB of dirty pages from the load so it cannot disturb the baseline
psql -w -d $db -q -c 'CHECKPOINT' | Out-Null

Write-Host '3/8 Execution plans BEFORE indexes'
Run-Sql (Join-Path $here '03_capture_plans.sql') (Join-Path $ev '03_plans_before.txt') '-v phase=before'

Write-Host '4/8 Benchmark BEFORE indexes'
Bench 'before'

Write-Host '5/8 Creating indexes'
Run-Sql (Join-Path $here '04_create_indexes.sql') (Join-Path $ev '04_create_indexes_output.txt')
psql -w -d $db -q -c 'CHECKPOINT' | Out-Null

Write-Host '6/8 Execution plans AFTER indexes'
Run-Sql (Join-Path $here '03_capture_plans.sql') (Join-Path $ev '05_plans_after.txt') '-v phase=after'

Write-Host '7/8 Benchmark AFTER indexes'
Bench 'after'

Write-Host '8/8 Experiments and comparison report'
Run-Sql (Join-Path $here '05_experiments.sql') (Join-Path $ev '06_experiments_output.txt')
Run-Sql (Join-Path $here '06_report.sql')      (Join-Path $ev '07_comparison_report.txt')

$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
$ver = (psql -w -d $db -tA -c 'SHOW server_version').Trim()
$ac  = (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1).BatteryStatus -eq 2
@"
Run date      : $(Get-Date -Format 'yyyy-MM-dd HH:mm')
PostgreSQL    : $ver (default configuration: shared_buffers 128MB, work_mem 4MB)
CPU           : $cpu
On AC power   : $ac
Cooldown      : $Cooldown s before each benchmark
Total runtime : $([int]((Get-Date) - $t0).TotalMinutes) min
"@ | Set-Content -Encoding utf8 (Join-Path $ev '00_test_environment.txt')

Write-Host "Done in $([int]((Get-Date) - $t0).TotalMinutes) min. Results: evidence\07_comparison_report.txt"
