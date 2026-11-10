# =====================================================================
# MIT 8103 Portfolio 5: run every distributed-database demonstration.
#   part A  run_mongo_replication.ps1  MongoDB replica set: grow, consistency,
#                                      failover, majority loss, shrink back (~6 min)
#   part B  run_pg_replication.ps1     PostgreSQL streaming replication (~1 min)
# Needs: Portfolio 4 data in the kobotrust-rs replica set; PostgreSQL kobotrust
# with the Portfolio 3 procedures. Output: evidence\
# =====================================================================
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$t0 = Get-Date
& (Join-Path $here 'run_mongo_replication.ps1')
& (Join-Path $here 'run_pg_replication.ps1')

$mongosh = (Get-Command mongosh -ErrorAction SilentlyContinue).Source
if (-not $mongosh) { $mongosh = "$env:LOCALAPPDATA\Programs\mongosh\mongosh.exe" }
@"
Run date      : $(Get-Date -Format 'yyyy-MM-dd HH:mm')
MongoDB       : $((& $mongosh --port 27018 --quiet --eval 'db.version()').Trim()), replica set kobotrust-rs on 127.0.0.1:27018-27020 (user processes)
PostgreSQL    : $((& 'C:\Program Files\PostgreSQL\16\bin\psql.exe' -w -X -h localhost -U postgres -d postgres -tAc 'SHOW server_version').Trim()), primary = Windows service :5432, standby = user process :5433
CPU / RAM     : $((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()) / $([math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)) GB
Total runtime : $([int]((Get-Date) - $t0).TotalSeconds) s
"@ | Set-Content -Encoding utf8 (Join-Path $here 'evidence\00_test_environment.txt')
Write-Host "Done in $([int]((Get-Date) - $t0).TotalSeconds) s"
