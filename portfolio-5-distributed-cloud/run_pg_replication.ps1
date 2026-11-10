# =====================================================================
# MIT 8103 Portfolio 5, part B: PostgreSQL streaming replication.
#   primary : the Windows service, port 5432
#   standby : a user-process instance on port 5433 (localhost only),
#             data in ..\pgdata\standby5433 (git-ignored), built with pg_basebackup
# Shows: base backup, streaming state, a replicated transfer, read-only
# standby, async vs sync commit latency, promotion (failover), split brain.
# Leaves the primary exactly as it was (synchronous replication is always
# switched off again, the standby is stopped and deleted). About 2 minutes.
# =====================================================================
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$root = (Resolve-Path (Join-Path $here '..')).Path
$ev   = Join-Path $here 'evidence'
New-Item -ItemType Directory -Force $ev | Out-Null
$bin = 'C:\Program Files\PostgreSQL\16\bin'
if (-not (Get-Command psql -ErrorAction SilentlyContinue)) { $env:Path += ";$bin" }
$env:PGHOST = 'localhost'; $env:PGUSER = 'postgres'
$sb    = Join-Path $root 'pgdata\standby5433'
$sbLog = Join-Path $root 'pgdata\standby5433.log'
$out   = '06_pg_replication.txt'
Remove-Item (Join-Path $ev $out) -ErrorAction SilentlyContinue

function Now { (Get-Date).ToString('HH:mm:ss.fff') }
function Log([string]$Text) { Add-Content -Path (Join-Path $ev $out) -Value $Text; Write-Host $Text }
function Head([string]$Title) { Log ''; Log ('=' * 72); $Title -split "`n" | ForEach-Object { Log " $_" }; Log ('=' * 72) }
# The standby is a copy of the primary, so it has the same postgres password. pgpass.conf has
# an entry for port 5432 only; reuse it for 5433 in THIS process (never written or printed).
$standbyPw = $null
$pgpass = Join-Path $env:APPDATA 'postgresql\pgpass.conf'
if (Test-Path $pgpass) {
    foreach ($l in Get-Content $pgpass) {
        $m = [regex]::Match($l, '^localhost:(?:5432|\*):[^:]*:postgres:(.*)$')
        if ($m.Success) { $standbyPw = $m.Groups[1].Value -replace '\\:', ':' -replace '\\\\', '\'; break }
    }
}
function Q([int]$Port, [string]$Db, [string]$Sql) {
    if ($Port -eq 5433 -and $standbyPw) { $env:PGPASSWORD = $standbyPw }
    $Sql | psql -w -X -q -p $Port -d $Db -P border=2 -P footer=off 2>&1 | ForEach-Object { "$_" -replace '^psql:<stdin>:\d+: ', '' }
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
function QLog([int]$Port, [string]$Db, [string]$Sql) { Log "[$Port/$Db] $($Sql.Trim())"; Q $Port $Db $Sql | ForEach-Object { Log "    $_" } }
# pg_ctl is started with Start-Process (no handle inheritance) and we wait for pg_ctl ONLY.
# Otherwise the postgres server it launches inherits whatever pipe is capturing this script's
# output, and the caller waits for that pipe to close for as long as the server runs.
function PgCtl([string]$ArgLine) {
    $p = Start-Process -FilePath (Join-Path $bin 'pg_ctl.exe') -ArgumentList $ArgLine -WindowStyle Hidden -PassThru
    $p.WaitForExit()
    return $p.ExitCode
}
function Stop-Standby { if (Test-Path (Join-Path $sb 'postmaster.pid')) { PgCtl "-D `"$sb`" stop -m fast -w" | Out-Null } }
# (named Measure-Commit, not "pgbench": PowerShell command names are case-insensitive, so a
#  function called Pgbench would call itself instead of pgbench.exe)
function Measure-Commit([string]$Label, [string]$Options) {
    $env:PGOPTIONS = $Options
    $r = & (Join-Path $bin 'pgbench.exe') -n -c 1 -t 3000 -f (Join-Path $here '07_ping.pgbench') postgres 2>&1 | ForEach-Object { "$_" }
    Remove-Item Env:PGOPTIONS -ErrorAction SilentlyContinue
    $lat = ($r | Select-String 'latency average = ([\d.]+) ms').Matches.Groups[1].Value
    $tps = ($r | Select-String 'tps = ([\d.]+)').Matches.Groups[1].Value
    [pscustomobject]@{ mode = $Label; latency_ms = [double]$lat; commits_per_s = [math]::Round([double]$tps, 0) }
}

# Clean start: no leftover standby, synchronous replication off
Stop-Standby
Remove-Item -Recurse -Force $sb, $sbLog -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Split-Path $sb) | Out-Null   # pg_basebackup does not create parent folders
Q 5432 postgres "ALTER SYSTEM RESET synchronous_standby_names; SELECT pg_reload_conf();" | Out-Null

# ---------------------------------------------------------------------
Head 'P1. Build the standby with pg_basebackup -R (a full physical copy of the cluster)'
$t = Get-Date
$bb = pg_basebackup -h localhost -p 5432 -U postgres -w -D $sb -R -X stream -c fast -d 'application_name=kobotrust_standby' 2>&1 | ForEach-Object { "$_" }
$size = (Get-ChildItem $sb -Recurse -File | Measure-Object Length -Sum).Sum
Log ("$(Now) pg_basebackup copied {0:N0} MB in {1:N1} s (exit {2})" -f ($size / 1MB), ((Get-Date) - $t).TotalSeconds, $LASTEXITCODE)
$bb | Where-Object { $_ } | ForEach-Object { Log "    $_" }
Log "    standby.signal present: $(Test-Path (Join-Path $sb 'standby.signal'))  (tells the copy to start as a standby)"
Get-Content (Join-Path $sb 'postgresql.auto.conf') | Where-Object { $_ -match 'primary_conninfo' } |
    ForEach-Object { Log ("    " + ($_ -replace "password=\S+", 'password=***')) }

Head 'P2. Start the standby on port 5433; it connects to the primary and streams WAL'
$code = PgCtl "-D `"$sb`" -o `"-p 5433 -c listen_addresses=localhost`" -l `"$sbLog`" -w start"
Log "$(Now) pg_ctl start exit code $code"
Start-Sleep -Seconds 2
Q 5433 postgres (Get-Content (Join-Path $here '06_pg_standby.sql') -Raw) | ForEach-Object { Log "    $_" }
Q 5432 postgres (Get-Content (Join-Path $here '05_pg_primary.sql') -Raw) | ForEach-Object { Log "    $_" }

# ---------------------------------------------------------------------
Head 'P3. A transfer committed on the primary appears on the standby'
$ref = 'TRF-P5-REPL-' + (Get-Date -Format 'HHmmss')
QLog 5432 kobotrust "SELECT status, detail FROM transfer_funds('3010000003', '3010000001', 12345, 'WEB', 'P5 replication test', '$ref');"
Start-Sleep -Milliseconds 300
$check = "SELECT t.reference, t.status, a.account_number, a.balance FROM transactions t, accounts a WHERE t.reference = '$ref' AND a.account_number IN ('3010000003', '3010000001') ORDER BY a.account_number;"
QLog 5432 kobotrust $check
QLog 5433 kobotrust $check
QLog 5432 postgres "SELECT application_name, state, sync_state, replay_lag FROM pg_stat_replication;"

Head 'P4. The standby is read-only (hot standby)'
QLog 5433 kobotrust "UPDATE accounts SET balance = balance + 1 WHERE account_number = '3010000001';"
QLog 5433 kobotrust "SELECT status FROM transfer_funds('3010000003', '3010000001', 1, 'WEB');"
QLog 5433 kobotrust "SELECT count(*) AS accounts, sum(balance) AS trial_balance FROM accounts;"

# ---------------------------------------------------------------------
Head "P5. Commit latency: asynchronous vs synchronous replication`n    3,000 single-row INSERT transactions per mode, 1 client (pgbench)"
Q 5432 postgres "CREATE TABLE IF NOT EXISTS p5_ping (id bigserial PRIMARY KEY, at timestamptz DEFAULT now());" | Out-Null
$rows = @()
$streaming = (Q 5432 postgres "SELECT count(*) FROM pg_stat_replication WHERE application_name = 'kobotrust_standby' AND state = 'streaming';" |
              Select-String '^\|\s+1\s+\|').Count -eq 1
try {
    $rows += Measure-Commit 'async (default): commit returns after the local WAL flush' ''
    if (-not $streaming) {
        Log '    standby is not streaming: synchronous replication NOT enabled (every commit would hang)'
    } else {
        QLog 5432 postgres "ALTER SYSTEM SET synchronous_standby_names = 'kobotrust_standby';"
        QLog 5432 postgres "SELECT pg_reload_conf();"
        Start-Sleep -Seconds 1
        QLog 5432 postgres "SELECT application_name, state, sync_state FROM pg_stat_replication;"
        # statement_timeout is a safety net: it cancels a commit stuck waiting for the standby
        $rows += Measure-Commit 'sync, synchronous_commit=on: waits for the standby to FLUSH the WAL' '-c statement_timeout=10s'
        $rows += Measure-Commit 'sync, synchronous_commit=remote_apply: waits for the standby to APPLY it' '-c statement_timeout=10s -c synchronous_commit=remote_apply'
        $rows += Measure-Commit 'sync server, synchronous_commit=local: this transaction opts out' '-c statement_timeout=10s -c synchronous_commit=local'
    }
} catch {
    Log "    ERROR in P5: $($_.Exception.Message)"
} finally {
    Q 5432 postgres "ALTER SYSTEM RESET synchronous_standby_names; SELECT pg_reload_conf();" | Out-Null
    Log "$(Now) synchronous_standby_names reset on the primary (back to asynchronous)"
}
($rows | Format-Table -AutoSize | Out-String).TrimEnd() -split "`r?`n" | ForEach-Object { Log "    $_" }
Q 5432 postgres "DROP TABLE IF EXISTS p5_ping;" | Out-Null

# ---------------------------------------------------------------------
Head 'P6. Failover: promote the standby to a primary'
$t = Get-Date
PgCtl "-D `"$sb`" promote -w" | Out-Null
Log ("$(Now) pg_ctl promote finished in {0:N1} s" -f ((Get-Date) - $t).TotalSeconds)
# the first 8 hex digits of the current WAL file name are the timeline (1 = before promotion);
# pg_control_checkpoint() would still show 1 until the next checkpoint
QLog 5433 postgres "SELECT pg_is_in_recovery() AS in_recovery, ('x' || substr(pg_walfile_name(pg_current_wal_lsn()), 1, 8))::bit(32)::int AS timeline;"
QLog 5433 kobotrust "SELECT status, detail FROM transfer_funds('3010000003', '3010000001', 500, 'WEB', 'written on the promoted standby');"
QLog 5432 postgres "SELECT count(*) AS standbys_still_streaming FROM pg_stat_replication;"
Log ''
Log '    SPLIT BRAIN: both servers now accept writes and their data has diverged:'
QLog 5432 kobotrust "SELECT 'port 5432' AS server, account_number, balance FROM accounts WHERE account_number = '3010000003';"
QLog 5433 kobotrust "SELECT 'port 5433' AS server, account_number, balance FROM accounts WHERE account_number = '3010000003';"
Log '    In production the old primary must be FENCED (stopped / cut off) before a standby is'
Log '    promoted. Tools such as Patroni (with etcd) or a managed service do this automatically.'

# ---------------------------------------------------------------------
Head 'P7. Clean-up'
Stop-Standby
Remove-Item -Recurse -Force $sb -ErrorAction SilentlyContinue
Log "$(Now) standby stopped and its data directory deleted; primary unchanged apart from the P3 test transfer"
QLog 5432 postgres "SHOW synchronous_standby_names;"
