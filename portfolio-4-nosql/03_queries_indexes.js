// =====================================================================
// MIT 8103 Portfolio 4: the Portfolio 2 workload on the document model,
// with explain("executionStats") before and after indexes.
// Run: mongosh "<uri>" --quiet --file 03_queries_indexes.js
// =====================================================================
load('common.js');

const ACCT  = '4000040000';                              // same account as Portfolio 2
const PHONE = '+2347000012345';
const DAY0  = new Date('2026-06-15T00:00:00+01:00'), DAY1 = new Date('2026-06-16T00:00:00+01:00');
const SEP1  = new Date('2026-09-01T00:00:00+01:00');

// Each query: how to run it, and how to explain it.
const workload = [
    { id: 'M1', title: 'Home screen: customer + all accounts by account number', pg: 'Q1/Q2 needed 2 joins',
      run: () => kt.customers.find({ 'accounts.account_number': ACCT }, { name: 1, kyc_tier: 1, accounts: 1 }).toArray(),
      explain: () => kt.customers.find({ 'accounts.account_number': ACCT }, { name: 1, kyc_tier: 1, accounts: 1 }).explain('executionStats') },
    { id: 'M2', title: 'Account statement: latest 20 ledger entries', pg: 'Q1',
      run: () => kt.transactions.find({ 'legs.account_number': ACCT }).sort({ created_at: -1 }).limit(20).toArray(),
      explain: () => kt.transactions.find({ 'legs.account_number': ACCT }).sort({ created_at: -1 }).limit(20).explain('executionStats') },
    { id: 'M3', title: 'Lookup by reference (= _id)', pg: 'Q3',
      run: () => kt.transactions.find({ _id: 'WDR-20251021-B00500000' }).toArray(),
      explain: () => kt.transactions.find({ _id: 'WDR-20251021-B00500000' }).explain('executionStats') },
    { id: 'M4', title: 'Daily channel report (aggregation, 1 day)', pg: 'Q4b',
      pipeline: [{ $match: { created_at: { $gte: DAY0, $lt: DAY1 } } },
                 { $group: { _id: { channel: '$channel', type: '$type' }, txns: { $sum: 1 }, volume: { $sum: '$amount' } } },
                 { $sort: { _id: 1 } }] },
    { id: 'M5', title: 'Failed transactions dashboard (September)', pg: 'Q6',
      run: () => kt.transactions.find({ status: 'FAILED', created_at: { $gte: SEP1 } }).sort({ created_at: -1 }).limit(50).toArray(),
      explain: () => kt.transactions.find({ status: 'FAILED', created_at: { $gte: SEP1 } }).sort({ created_at: -1 }).limit(50).explain('executionStats') },
    { id: 'M6', title: 'Customer lookup by phone number', pg: '(UNIQUE index in P1)',
      run: () => kt.customers.find({ 'contact.phone': PHONE }).toArray(),
      explain: () => kt.customers.find({ 'contact.phone': PHONE }).explain('executionStats') },
];
workload.forEach(q => {
    if (q.pipeline) {
        q.run = () => kt.transactions.aggregate(q.pipeline).toArray();
        q.explain = () => kt.transactions.explain('executionStats').aggregate(q.pipeline);
    }
});

function measure(phase) {
    return workload.map(q => Object.assign(
        { id: q.id, title: q.title, phase: phase, median_ms: medianMs(q.run, 7) },
        explainSummary(q.explain())));
}

header('Phase 1: only the default _id index on each collection');
const before = measure('before');
table(before, ['id', 'title', 'median_ms', 'keys_examined', 'docs_examined', 'returned', 'plan']);

header('Creating indexes');
const specs = [
    ['customers',    { 'accounts.account_number': 1 }, { unique: true, name: 'ux_account_number' }],
    ['customers',    { bvn: 1 },                       { unique: true, name: 'ux_bvn' }],
    ['customers',    { 'contact.phone': 1 },           { unique: true, name: 'ux_phone' }],
    ['customers',    { 'contact.email': 1 },           { unique: true, name: 'ux_email' }],
    ['transactions', { 'legs.account_number': 1, created_at: -1 }, { name: 'ix_legs_account_time' }],
    ['transactions', { created_at: 1 },                { name: 'ix_created_at' }],
    ['transactions', { created_at: -1 },               { name: 'ix_failed_recent',
                                                         partialFilterExpression: { status: 'FAILED' } }],
    ['transactions', { from_account: 1, created_at: 1 }, { name: 'ix_from_account_time' }],   // graph traversal (07)
];
const built = specs.map(([coll, keys, opts]) => {
    const s = Date.now();
    kt.getCollection(coll).createIndex(keys, opts);
    return { collection: coll, index: opts.name, keys: keys,
             options: Object.keys(opts).filter(k => k !== 'name').join(', ') || '-', build_ms: Date.now() - s };
});
table(built);

header('Phase 2: with indexes');
const after = measure('after');
table(after, ['id', 'title', 'median_ms', 'keys_examined', 'docs_examined', 'returned', 'plan']);

header('Before vs after');
table(workload.map((q, i) => ({
    id: q.id, title: q.title, postgres_equivalent: q.pg,
    ms_before: before[i].median_ms, ms_after: after[i].median_ms,
    docs_before: before[i].docs_examined, docs_after: after[i].docs_examined,
    keys_after: after[i].keys_examined,
})));

header('Storage (WiredTiger, snappy-compressed) vs PostgreSQL');
const MB = (b) => Math.round(b / 1048576 * 10) / 10;
table(['customers', 'transactions'].map(c => {
    const s = kt.getCollection(c).aggregate([{ $collStats: { storageStats: {} } }]).toArray()[0].storageStats;
    return { collection: c, documents: s.count, avg_doc_bytes: s.avgObjSize,
             data_uncompressed_mb: MB(s.size), on_disk_mb: MB(s.storageSize),
             indexes_mb: MB(s.totalIndexSize),
             index_sizes_mb: Object.fromEntries(Object.entries(s.indexSizes).map(([k, v]) => [k, MB(v)])) };
}));
print('PostgreSQL (Portfolio 2, kobotrust_perf, incl. indexes): customers 15 MB + accounts 23 MB;');
print('transactions 217 MB + ledger_entries 275 MB (before the Portfolio 2 indexes).');
