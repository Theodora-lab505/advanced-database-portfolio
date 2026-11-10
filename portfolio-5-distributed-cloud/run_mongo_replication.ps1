# =====================================================================
# MIT 8103 Portfolio 5, part A: MongoDB replication, consistency, failover.
# Grows the Portfolio 4 replica set kobotrust-rs from 1 to 3 members, runs
# the demonstrations, then shrinks it back to 1 member (so Portfolio 4's
# runner keeps working). About 4 minutes. Output: evidence\0*_*.txt
# =====================================================================
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot
$root = (Resolve-Path (Join-Path $here '..')).Path
$ev   = Join-Path $here 'evidence'
New-Item -ItemType Directory -Force $ev | Out-Null
Set-Location $here
$mongod  = 'C:\Program Files\MongoDB\Server\9.0\bin\mongod.exe'
$mongosh = (Get-Command mongosh -ErrorAction SilentlyContinue).Source
if (-not $mongosh) { $mongosh = "$env:LOCALAPPDATA\Programs\mongosh\mongosh.exe" }
$rsUri = 'mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=kobotrust-rs'

function Now { (Get-Date).ToString('HH:mm:ss.fff') }
function Log([string]$File, [string]$Text) { Add-Content -Path (Join-Path $ev $File) -Value $Text; Write-Host $Text }
function Js([string]$Uri, [string]$Code) {
    $f = Join-Path $env:TEMP ("p5_" + [guid]::NewGuid().ToString('N') + '.js')
    Set-Content -Path $f -Value $Code -Encoding utf8
    $out = & $mongosh $Uri --quiet --file $f 2>&1 | ForEach-Object { "$_" }
    Remove-Item $f
    return $out
}
function Direct([int]$Port) { "mongodb://127.0.0.1:$Port/?directConnection=true&serverSelectionTimeoutMS=2000" }
function Ping([int]$Port) { (Js (Direct $Port) 'print(db.adminCommand({ping: 1}).ok)') -contains '1' }
function State([int]$Port) { $s = Js (Direct $Port) 'try { print(rs.status().myState) } catch (e) { print("down") }'; if ($s) { "$($s[-1])" } else { 'down' } }
function Start-Node([int]$Port, [double]$CacheGB = 0.25, [switch]$Fresh) {
    $d = Join-Path $root "mongo-data\node$Port"
    if ($Fresh -and (Test-Path $d)) { Remove-Item -Recurse -Force $d }
    New-Item -ItemType Directory -Force $d | Out-Null
    Start-Process -FilePath $mongod -WindowStyle Hidden -ArgumentList @(
        '--replSet', 'kobotrust-rs', '--port', $Port, '--bind_ip', '127.0.0.1',
        '--dbpath', "`"$d`"", '--logpath', "`"$d\mongod.log`"", '--logappend', '--wiredTigerCacheSizeGB', $CacheGB)
    for ($i = 0; $i -lt 60 -and -not (Ping $Port); $i++) { Start-Sleep -Milliseconds 500 }
}
function Wait-State([int]$Port, [string]$Wanted, [int]$TimeoutS = 300) {   # 1 = PRIMARY, 2 = SECONDARY
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutS) {
        if ((State $Port) -eq $Wanted) { return [math]::Round($sw.Elapsed.TotalSeconds, 1) }
        Start-Sleep -Milliseconds 500
    }
    return -1
}
function Shutdown-Node([int]$Port) { Js (Direct $Port) 'try { db.adminCommand({shutdown: 1, force: true}) } catch (e) {}' | Out-Null }

# (-Filter does not understand [1-5] character ranges, so match the names with a regex)
Get-ChildItem $ev -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^0[1-5]b?_.*\.txt$' } | Remove-Item

# ---------------------------------------------------------------------
Write-Host '[A1] Grow the replica set to 3 members'
& (Join-Path $root 'portfolio-4-nosql\start_replica_set.ps1') | Out-Null
$f1 = '01_replica_set_grow.txt'
Log $f1 "$(Now) starting mongod 27019 and 27020 with EMPTY data directories"
Start-Node 27019 -Fresh
Start-Node 27020 -Fresh
Log $f1 "$(Now) rs.add 27019 (normal secondary) and 27020 (priority 0, hidden, secondaryDelaySecs 30)"
Js (Direct 27018) @'
rs.add({ host: '127.0.0.1:27019', priority: 1 });
rs.add({ host: '127.0.0.1:27020', priority: 0, hidden: true, secondaryDelaySecs: 30 });
'@ | Out-Null
$s1 = Wait-State 27019 '2'; Log $f1 "$(Now) 27019 reached SECONDARY after initial sync of the whole kobotrust database: $s1 s"
$s2 = Wait-State 27020 '2'; Log $f1 "$(Now) 27020 reached SECONDARY: $s2 s after 27019"
Start-Sleep -Seconds 35   # let the delayed member settle 30 s behind
(Js $rsUri "const LABEL='Replica set after adding two members'; load('01_rs_status.js')") | ForEach-Object { Log $f1 $_ }

# ---------------------------------------------------------------------
Write-Host '[A2] Consistency demonstrations'
& $mongosh $rsUri --quiet --file 02_consistency.js 2>&1 | ForEach-Object { "$_" } | Set-Content (Join-Path $ev '02_consistency_output.txt')

# ---------------------------------------------------------------------
Write-Host '[A3] Failover: crash the primary while transfers are running'
$f3 = '03_failover_events.txt'
# A delayed member that VOTES would make w:"majority" writes wait 30 s once a normal
# member is down (shown separately in A3b), so the failover test runs with no delay.
Js $rsUri "const c = rs.conf(); c.members.find(m => m.host === '127.0.0.1:27020').secondaryDelaySecs = 0; rs.reconfig(c);" | Out-Null
Start-Sleep -Seconds 5
Log $f3 "$(Now) 27020 delay set to 0 for this test (still priority 0 + hidden, so it can vote but never become primary)"
$writerOut = Join-Path $ev '03_failover_writer.txt'
$writer = Start-Process -FilePath $mongosh -PassThru -WindowStyle Hidden -RedirectStandardOutput $writerOut `
    -ArgumentList @("`"$rsUri`"", '--quiet', '--eval', '"const SECONDS=60"', '--file', '03_failover_writer.js')
Log $f3 "$(Now) writer started (60 s of transfers through the replica set URI)"
Start-Sleep -Seconds 12
$pidPrimary = (Get-NetTCPConnection -LocalPort 27018 -State Listen | Select-Object -First 1).OwningProcess
Stop-Process -Id $pidPrimary -Force
Log $f3 "$(Now) KILLED mongod pid $pidPrimary on port 27018 (the primary): simulated crash, no clean shutdown"
$e = Wait-State 27019 '1' 60
Log $f3 "$(Now) 27019 became PRIMARY $e s after the kill (polled from outside)"
$writer | Wait-Process
Log $f3 "$(Now) writer finished"
(Js $rsUri "const LABEL='After the crash of 27018'; load('01_rs_status.js')") | ForEach-Object { Log $f3 $_ }
Log $f3 "$(Now) restarting 27018 (WiredTiger recovers from its journal, then it rejoins)"
Start-Node 27018 -CacheGB 0.5
$r = Wait-State 27018 '2' 120
Log $f3 "$(Now) 27018 rejoined as SECONDARY after $r s"
(Js $rsUri "const LABEL='After 27018 rejoined'; load('01_rs_status.js')") | ForEach-Object { Log $f3 $_ }
Log $f3 "$(Now) raising 27018 to priority 2: it should take the primary role back once caught up"
Js $rsUri "const c = rs.conf(); c.members.find(m => m.host === '127.0.0.1:27018').priority = 2; rs.reconfig(c);" | Out-Null
$p = Wait-State 27018 '1' 120
Log $f3 "$(Now) 27018 is PRIMARY again after $p s (priority takeover)"
Set-Location (Join-Path $root 'portfolio-4-nosql')
& $mongosh $rsUri --quiet --eval "const LABEL='ledger after the failover'" --file 06_verify.js 2>&1 | ForEach-Object { "$_" } |
    Set-Content (Join-Path $ev '03_failover_verify.txt')
Set-Location $here

# ---------------------------------------------------------------------
Write-Host '[A3b] Caveat: a delayed member that votes slows down majority writes'
$f3b = '03b_delayed_member_caveat.txt'
Js $rsUri "const c = rs.conf(); c.members.find(m => m.host === '127.0.0.1:27020').secondaryDelaySecs = 30; rs.reconfig(c);" | Out-Null
Start-Sleep -Seconds 35
Log $f3b "$(Now) 27020 delayed by 30 s again. Shutting down the NORMAL secondary 27019."
Log $f3b "         w:'majority' (2 of 3) can now only be satisfied by 27018 + the delayed 27020."
Shutdown-Node 27019
Start-Sleep -Seconds 3
# Direct connection to the primary: a replica-set client keeps probing the stopped member,
# and mongosh then took minutes to exit. w:"majority" is still enforced by the server.
(Js (Direct 27018) @'
const c = db.getSiblingDB('kobotrust').p5_markers;
for (const wc of [{ w: 1 }, { w: 'majority' }]) {
    const t = Date.now();
    try { c.insertOne({ _id: 'caveat-' + wc.w + '-' + Date.now() }, { writeConcern: wc }); print(`  insert with ${JSON.stringify(wc)} acknowledged after ${((Date.now() - t) / 1000).toFixed(1)} s`); }
    catch (e) { print(`  insert with ${JSON.stringify(wc)} => ${e.codeName || e.name} after ${((Date.now() - t) / 1000).toFixed(1)} s`); }
}
'@) | ForEach-Object { Log $f3b $_ }
Log $f3b "$(Now) restarting 27019"
Start-Node 27019
Wait-State 27019 '2' 120 | Out-Null

# ---------------------------------------------------------------------
Write-Host '[A4] Lose the majority'
$f4 = '04_majority_loss.txt'
Log $f4 "$(Now) shutting down 27019 and 27020: only 27018 (1 of 3 voting members) is left"
Shutdown-Node 27019; Shutdown-Node 27020
$d = Wait-State 27018 '2' 60
Log $f4 "$(Now) 27018 stepped down from PRIMARY to SECONDARY by itself after $d s"
& $mongosh (Direct 27018) --quiet --file 04_majority_loss.js 2>&1 | ForEach-Object { "$_" } | ForEach-Object { Log $f4 $_ }
Log $f4 "$(Now) restarting 27019 and 27020"
Start-Node 27019; Start-Node 27020
$back = Wait-State 27018 '1' 120
Log $f4 "$(Now) majority restored: 27018 PRIMARY again after $back s"

# ---------------------------------------------------------------------
Write-Host '[A5] Shrink back to a single member'
$f5 = '05_shrink_back.txt'
# A normal reconfig may add or remove only ONE voting member at a time.
Js $rsUri @'
for (const host of ['127.0.0.1:27020', '127.0.0.1:27019']) {
    rs.remove(host);
    print('removed ' + host + '; members now: ' + rs.conf().members.map(m => m.host).join(', '));
}
const c = rs.conf(); c.members[0].priority = 1; rs.reconfig(c);
'@ | ForEach-Object { Log $f5 $_ }
Shutdown-Node 27019; Shutdown-Node 27020
Start-Sleep -Seconds 2
foreach ($p in 27019, 27020) { Remove-Item -Recurse -Force (Join-Path $root "mongo-data\node$p") -ErrorAction SilentlyContinue }
(Js (Direct 27018) "const LABEL='Back to the single-member set used by Portfolio 4'; load('01_rs_status.js')") | ForEach-Object { Log $f5 $_ }
