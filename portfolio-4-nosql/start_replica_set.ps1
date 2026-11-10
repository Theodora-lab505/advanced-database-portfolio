# =====================================================================
# Start the KoboTrust MongoDB replica set used by Portfolios 4 and 5.
#
# Multi-document transactions need a replica set (or sharded cluster); the
# Windows service installed on port 27017 is a standalone server, so this
# script runs a separate mongod as an ordinary user process (no admin rights):
#   replica set : kobotrust-rs
#   member      : 127.0.0.1:27018   (Portfolio 5 adds more members)
#   data        : ..\mongo-data\node27018  (git-ignored)
#   cache       : 0.5 GB WiredTiger cache (this laptop has ~2 GB free RAM)
#
# Safe to re-run: it starts mongod only if it is not running, and runs
# rs.initiate() only the first time.
# Stop it with:  mongosh --port 27018 --eval "db.adminCommand({shutdown: 1})"
# =====================================================================
param([int]$Port = 27018, [string]$ReplSet = 'kobotrust-rs', [double]$CacheGB = 0.5)
$ErrorActionPreference = 'Continue'

$mongod  = 'C:\Program Files\MongoDB\Server\9.0\bin\mongod.exe'
$mongosh = (Get-Command mongosh -ErrorAction SilentlyContinue).Source
if (-not $mongosh) { $mongosh = "$env:LOCALAPPDATA\Programs\mongosh\mongosh.exe" }
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$data = Join-Path $root "mongo-data\node$Port"
New-Item -ItemType Directory -Force $data | Out-Null

function Test-Ping { (& $mongosh --port $Port --quiet --eval 'db.adminCommand({ping: 1}).ok' 2>$null) -eq '1' }

if (Test-Ping) {
    Write-Host "mongod already running on port $Port"
} else {
    Write-Host "starting mongod --replSet $ReplSet on port $Port"
    Start-Process -FilePath $mongod -WindowStyle Hidden -ArgumentList @(
        '--replSet', $ReplSet, '--port', $Port, '--bind_ip', '127.0.0.1',
        '--dbpath', "`"$data`"", '--logpath', "`"$data\mongod.log`"", '--logappend',
        '--wiredTigerCacheSizeGB', $CacheGB)
    for ($i = 0; $i -lt 60 -and -not (Test-Ping); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not (Test-Ping)) { throw "mongod did not start; see $data\mongod.log" }
}

$init = @"
try { rs.status().ok; print('replica set already initiated'); }
catch (e) {
  if (e.codeName !== 'NotYetInitialized') throw e;
  rs.initiate({ _id: '$ReplSet', members: [ { _id: 0, host: '127.0.0.1:$Port' } ] });
  print('rs.initiate() done');
}
for (let i = 0; i < 60 && !db.hello().isWritablePrimary; i++) sleep(500);
print('primary ready: ' + db.hello().isWritablePrimary + ', set ' + db.hello().setName);
"@
& $mongosh --port $Port --quiet --eval $init
