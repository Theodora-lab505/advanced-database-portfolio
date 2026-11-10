// =====================================================================
// MIT 8103 Portfolio 5: replication, write concern and consistency
// Members: 27018 primary, 27019 secondary, 27020 hidden secondary delayed 30 s.
//   mongosh "<replica set uri>" --quiet --file 02_consistency.js
// =====================================================================
load('../portfolio-4-nosql/common.js');

function direct(port) {                       // a client pinned to one member
    const m = new Mongo(`mongodb://127.0.0.1:${port}/?directConnection=true`);
    m.setReadPref('secondaryPreferred');
    return m;
}
const S = direct(27019), DLY = direct(27020);
const coll = (m) => m.getDB('kobotrust').p5_markers;
kt.p5_markers.drop();
kt.createCollection('p5_markers', { writeConcern: { w: 'majority' } });
sleep(1500);

// ---------------------------------------------------------------------
header('C1. Asynchronous replication, seen from each member');
const id = 'marker-' + Date.now();
let t0 = Date.now();
kt.p5_markers.insertOne({ _id: id, at: new Date() }, { writeConcern: { w: 'majority' } });
print(`  [27018 primary]   insert ${id}, w:"majority" acknowledged after ${Date.now() - t0} ms`);
print(`  [27019 secondary] read => ${coll(S).findOne({ _id: id }) ? 'FOUND (replicated)' : 'not found'}`);
print(`  [27020 delayed]   read => ${coll(DLY).findOne({ _id: id }) ? 'FOUND' : 'NOT FOUND: a stale read from a lagging copy'}`);
let seen = null;
for (let i = 0; i < 90 && seen === null; i++) {
    if (coll(DLY).findOne({ _id: id })) seen = Date.now() - t0; else sleep(1000);
}
print(`  [27020 delayed]   the document appeared after ${(seen / 1000).toFixed(1)} s (secondaryDelaySecs = 30)`);

// ---------------------------------------------------------------------
header('C2. Write concern: how many members must confirm a write?\n' +
       '    w:3 needs the delayed member too, so it cannot be confirmed in time.');
const rows = [];
for (const wc of [{ w: 1 }, { w: 'majority' }, { w: 2 }, { w: 3, wtimeout: 5000 }]) {
    const docId = 'wc-' + wc.w + '-' + Date.now();
    const s = Date.now();
    let result;
    try {
        const r = kt.p5_markers.insertOne({ _id: docId }, { writeConcern: wc });
        result = r.acknowledged ? 'acknowledged' : 'not acknowledged';
    } catch (e) {
        result = `${e.codeName || e.name} (code ${e.code || (e.writeConcernError && e.writeConcernError.code)}): ` +
                 (e.writeConcernError ? e.writeConcernError.errmsg : e.message);
    }
    const onPrimary = !!kt.p5_markers.findOne({ _id: docId });
    rows.push({ write_concern: JSON.stringify(wc), ms: Date.now() - s, result: result, on_primary_afterwards: onPrimary });
}
table(rows);
print('  The w:3 write was APPLIED on the primary but not CONFIRMED by 3 members within');
print('  wtimeout: a write-concern error means "unknown durability", not "rolled back".');

// ---------------------------------------------------------------------
header('C3. Causal consistency ("read your own writes") from secondaries\n' +
       '    A client writes on the primary, then reads from a secondary. The second\n' +
       '    session is given the first session\'s cluster time, so a read must\n' +
       '    reflect the write or WAIT; it may never return older data.');
const s1 = db.getMongo().startSession({ causalConsistency: true });
const val = 'v-' + Date.now();
s1.getDatabase('kobotrust').p5_markers.updateOne({ _id: 'causal' }, { $set: { v: val } },
    { upsert: true, writeConcern: { w: 'majority' } });
print(`  [27018 primary] wrote v = ${val} (operationTime ${s1.getOperationTime()})`);
const plain = coll(DLY).findOne({ _id: 'causal' });
print(`  [27020 delayed] plain read, no session        => ${plain ? 'v = ' + plain.v : 'document missing'}  (stale)`);
function causalRead(m, label) {
    const s2 = m.startSession({ causalConsistency: true });
    s2.advanceClusterTime(s1.getClusterTime());
    s2.advanceOperationTime(s1.getOperationTime());
    const t = Date.now();
    try {
        const d = s2.getDatabase('kobotrust').p5_markers.find({ _id: 'causal' })
                    .readConcern('majority').maxTimeMS(5000).toArray()[0];
        print(`  ${label} => v = ${d ? d.v : '(missing)'} after ${Date.now() - t} ms ` +
              (d && d.v === val ? '(sees the write)' : '(STALE)'));
    } catch (e) {
        print(`  ${label} => ${e.codeName || e.name} after ${Date.now() - t} ms: it WAITED for the`);
        print('                                                   write instead of returning stale data');
    }
    s2.endSession();
}
causalRead(S,   '[27019 secondary] causal read, majority');
causalRead(DLY, '[27020 delayed]   causal read, majority');
s1.endSession();

// ---------------------------------------------------------------------
header('C4. Read preference: which member answers?');
table(['primary', 'secondary', 'nearest'].map(pref => {
    const m = new Mongo('mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=kobotrust-rs');
    m.setReadPref(pref);
    // explain() of a query is routed like the query itself and reports the member that ran it
    const si = m.getDB('kobotrust').p5_markers.find({ _id: 'causal' }).explain().serverInfo;
    return { read_preference: pref, answered_by: si.host.replace(/^[^:]*$/, '127.0.0.1') + ':' + si.port,
             note: pref === 'secondary' ? 'hidden 27020 is never chosen' : '' };
}));
