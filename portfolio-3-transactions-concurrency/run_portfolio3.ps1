# =====================================================================
# MIT 8103 Portfolio 3: run every transaction/concurrency demo and the
# pgbench stress tests, writing all output to evidence\.
# Usage (from this folder):  .\run_portfolio3.ps1 [-StressSeconds 20] [-Clients 8]
#
# Needs PostgreSQL 16 and a pgpass.conf entry for postgres@localhost.
# The application role kobotrust_app gets a NEW random password on every
# run; it only lives in this process and is never written to the repo.
# =====================================================================
param([int]$StressSeconds = 20, [int]$Clients = 8)
# 'Continue': in Windows PowerShell 5.1, a NOTICE that psql writes to stderr
# would otherwise count as a fatal error. Failures are caught by checking
# $LASTEXITCODE after each command instead.
$ErrorActionPreference = 'Continue'

if (-not (Get-Command psql -ErrorAction SilentlyContinue)) {
    $env:Path += ';C:\Program Files\PostgreSQL\16\bin'
}
$env:PGHOST = 'localhost'
$env:PGUSER = 'postgres'
$db   = 'kobotrust'
$here = $PSScriptRoot
$p1   = Join-Path $here '..\portfolio-1-database-design'
$ev   = Join-Path $here 'evidence'
New-Item -ItemType Directory -Force $ev | Out-Null
$appPw = [guid]::NewGuid().ToString('N')

function Invoke-Psql([string]$Sql, [string]$Database = $db) {
    $Sql | psql -w -d $Database -q -v ON_ERROR_STOP=1 -v "pw=$appPw" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "psql failed: $Sql" }
}

function Rebuild {
    foreach ($f in '01_schema.sql', '02_seed_reference.sql', '03_seed_sample.sql') {
        psql -w -d $db -q -v ON_ERROR_STOP=1 -f (Join-Path $p1 $f) *> $null
        if ($LASTEXITCODE -ne 0) { throw "Portfolio 1 script $f failed" }
    }
    psql -w -d $db -q -v ON_ERROR_STOP=1 -f (Join-Path $here '01_procedures.sql') *> $null
    if ($LASTEXITCODE -ne 0) { throw '01_procedures.sql failed' }
}

function Run-Demo([string]$File, [string]$Out) {
    Rebuild
    cmd /c "psql -w -d $db -v app_pw=$appPw -f `"$(Join-Path $here $File)`" > `"$(Join-Path $ev $Out)`" 2>&1"
    Write-Host "  $File -> evidence\$Out"
}

function Run-Stress([string]$Script, [string]$Label) {
    Rebuild
    Invoke-Psql 'SELECT pg_stat_reset();'
    $env:PGPASSWORD = $appPw
    # note: for pgbench, -d means --debug; the database name is the last argument
    cmd /c "pgbench -n -U kobotrust_app -c $Clients -j 4 -T $StressSeconds --max-tries=20 --failures-detailed -r -f `"$(Join-Path $here $Script)`" $db > `"$(Join-Path $ev "$Label`_pgbench.txt")`" 2>&1"
    $code = $LASTEXITCODE
    Remove-Item Env:PGPASSWORD
    Start-Sleep -Seconds 2   # let the backends flush their statistics
    cmd /c "psql -w -d $db -f `"$(Join-Path $here '08_stress_verify.sql')`" > `"$(Join-Path $ev "$Label`_verify.txt")`" 2>&1"
    Write-Host "  $Script -> evidence\$Label`_*.txt (pgbench exit $code)"
}

$t0 = Get-Date
Write-Host '1/4 Application role with a fresh random password'
Invoke-Psql @'
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'kobotrust_app') THEN
        CREATE ROLE kobotrust_app LOGIN;
    END IF;
END $$;
ALTER ROLE kobotrust_app WITH LOGIN PASSWORD :'pw';
'@ 'postgres'

Write-Host '2/4 Commit / rollback / savepoint demo (as kobotrust_app)'
Rebuild
$env:PGPASSWORD = $appPw
cmd /c "psql -w -U kobotrust_app -d $db -f `"$(Join-Path $here '02_commit_rollback.sql')`" > `"$(Join-Path $ev '02_commit_rollback_output.txt')`" 2>&1"
Remove-Item Env:PGPASSWORD

Write-Host '3/4 Two-session demos'
Run-Demo '03_isolation_levels.sql' '03_isolation_levels_output.txt'
Run-Demo '04_lost_update.sql'      '04_lost_update_output.txt'
Run-Demo '05_locking_deadlocks.sql' '05_locking_deadlocks_output.txt'

Write-Host "4/4 Stress tests: $Clients clients x $StressSeconds s each"
Run-Stress '06_stress_naive.pgbench' '06_stress_naive'
Run-Stress '07_stress_safe.pgbench'  '07_stress_safe'

# Leave kobotrust in its clean Portfolio 1 state (plus the P3 procedures)
Rebuild
Write-Host "Done in $([int]((Get-Date) - $t0).TotalSeconds) s"
