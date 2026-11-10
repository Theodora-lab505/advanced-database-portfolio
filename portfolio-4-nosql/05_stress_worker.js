// =====================================================================
// MIT 8103 Portfolio 4: one stress-test worker (run_portfolio4.ps1 starts 8)
//   mongosh "<uri>" --quiet --eval "const WORKER=1, SECONDS=20" --file 05_stress_worker.js
// Random transfers between the six funded sample accounts (same workload as
// the Portfolio 3 pgbench test), each one a multi-document transaction.
// Prints one JSON line of statistics.
// =====================================================================
load('common.js');
const W = (typeof WORKER !== 'undefined') ? WORKER : 1;
const SECS = (typeof SECONDS !== 'undefined') ? SECONDS : 20;
const mongo = db.getMongo();
const stats = { worker: W, transfers: 0, success: 0, failed: 0, attempts: 0, retried: 0, errors: 0 };
const end = Date.now() + SECS * 1000;

while (Date.now() < end) {
    const f = 1 + Math.floor(Math.random() * 6);
    let t = 1 + Math.floor(Math.random() * 6);
    if (t === f) t = 7;
    const amount = 1 + Math.floor(Math.random() * 50);
    try {
        const r = transferFunds(mongo, '301000000' + f, '301000000' + t, amount);
        stats.transfers++;
        stats.attempts += r.attempts;
        if (r.attempts > 1) stats.retried++;
        if (r.status === 'SUCCESS') stats.success++; else stats.failed++;
    } catch (e) {
        stats.errors++;
        stats.last_error = e.message;
    }
}
stats.seconds = SECS;
print(JSON.stringify(stats));
