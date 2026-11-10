// =====================================================================
// MIT 8103 Portfolio 5: a client that keeps posting transfers while the
// primary is killed. run_portfolio5.ps1 starts this, waits, then kills the
// primary's process (a simulated crash).
//   mongosh "<replica set uri>" --quiet --eval "const SECONDS=45" --file 03_failover_writer.js
// =====================================================================
load('../portfolio-4-nosql/common.js');
const SECS = (typeof SECONDS !== 'undefined') ? SECONDS : 45;
const mongo = db.getMongo();
const log = [];
const t0 = Date.now(), end = t0 + SECS * 1000;

while (Date.now() < end) {
    const f = 1 + Math.floor(Math.random() * 6);
    let t = 1 + Math.floor(Math.random() * 6);
    if (t === f) t = 7;
    const s = Date.now();
    let primaryNow = '?';
    try {
        const r = transferFunds(mongo, '301000000' + f, '301000000' + t, 1 + Math.floor(Math.random() * 50));
        try { primaryNow = db.hello().primary; } catch (ignored) { /* mid-election */ }
        log.push({ start: s, end: Date.now(), ok: true, status: r.status, attempts: r.attempts, primary: primaryNow });
    } catch (e) {
        log.push({ start: s, end: Date.now(), ok: false, error: (e.codeName || e.name) + ': ' + String(e.message).slice(0, 90) });
    }
    sleep(50);
}

const ok = log.filter(l => l.ok);
const rel = (ms) => ((ms - t0) / 1000).toFixed(1) + ' s';
const iso = (ms) => new Date(ms).toISOString();
print(`Writer ran ${SECS} s from ${iso(t0)}`);
print(`transfers committed: ${ok.length}; client-visible errors: ${log.length - ok.length}; ` +
      `transaction attempts: ${ok.reduce((a, l) => a + l.attempts, 0)}`);

// Longest gap between two consecutive successful commits = observed write outage
let gap = { ms: 0 };
for (let i = 1; i < ok.length; i++) {
    const g = ok[i].end - ok[i - 1].end;
    if (g > gap.ms) gap = { ms: g, from: ok[i - 1].end, to: ok[i].end, slowest: ok[i] };
}
print(`longest gap between commits: ${(gap.ms / 1000).toFixed(1)} s, from ${iso(gap.from)} to ${iso(gap.to)} ` +
      `(t = ${rel(gap.from)} .. ${rel(gap.to)})`);
if (gap.slowest) {
    print(`the first transfer after the gap took ${((gap.slowest.end - gap.slowest.start) / 1000).toFixed(1)} s ` +
          `and ${gap.slowest.attempts} transaction attempt(s)`);
}
const errs = {};
log.filter(l => !l.ok).forEach(l => { errs[l.error] = (errs[l.error] || 0) + 1; });
if (Object.keys(errs).length) { print('client-visible errors:'); table(Object.entries(errs).map(([e, n]) => ({ error: e, count: n }))); }

print('');
print('Commits per 2-second window, and which member was primary:');
const buckets = {};
ok.forEach(l => {
    const b = Math.floor((l.end - t0) / 2000) * 2;
    buckets[b] = buckets[b] || { window: `${String(b).padStart(2)}-${String(b + 2).padStart(2)} s`, commits: 0, primary: l.primary };
    buckets[b].commits++;
    buckets[b].primary = l.primary;
});
const rowsOut = [];
for (let b = 0; b < SECS; b += 2) {
    const x = buckets[b] || { window: `${String(b).padStart(2)}-${String(b + 2).padStart(2)} s`, commits: 0, primary: '(none)' };
    rowsOut.push(Object.assign(x, { bar: '#'.repeat(Math.min(x.commits, 60)) }));
}
table(rowsOut, ['window', 'commits', 'primary', 'bar']);
