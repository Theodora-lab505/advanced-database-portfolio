// =====================================================================
// MIT 8103 Portfolio 4: reconciliation of the MongoDB ledger
// Run after the import (migration check) and after the stress test.
//   mongosh "<uri>" --quiet --eval "const LABEL='after import'" --file 06_verify.js
// Same idea as v_balance_audit in Portfolio 1: every stored balance must
// equal the balance derived from the ledger legs, and the whole bank must
// net to zero.
// =====================================================================
load('common.js');
const label = (typeof LABEL !== 'undefined') ? LABEL : 'verification';
header('Reconciliation: ' + label);

const counts = {
    customers: kt.customers.countDocuments(),
    customer_accounts: kt.customers.aggregate([{ $project: { n: { $size: '$accounts' } } },
                                               { $group: { _id: null, n: { $sum: '$n' } } }]).toArray()[0].n,
    gl_accounts: kt.gl_accounts.countDocuments(),
    transactions: kt.transactions.estimatedDocumentCount(),
    ledger_legs: kt.transactions.aggregate([{ $project: { n: { $size: '$legs' } } },
                                            { $group: { _id: null, n: { $sum: '$n' } } }]).toArray()[0].n,
};
print('Document counts');
table([counts]);

// Ledger-derived balance per account: CR adds, DR subtracts
const t0 = Date.now();
const ledger = {};
kt.transactions.aggregate([
    { $match: { status: { $in: ['SUCCESS', 'REVERSED'] } } },
    { $unwind: '$legs' },
    { $group: { _id: '$legs.account_number',
                bal: { $sum: { $cond: [{ $eq: ['$legs.entry', 'CR'] }, '$legs.amount',
                                       { $multiply: ['$legs.amount', -1] }] } } } },
], { allowDiskUse: true }).forEach(r => { ledger[r._id] = r.bal; });
const aggMs = Date.now() - t0;

// Stored balances (customer accounts are embedded; GL accounts are separate)
const stored = [];
kt.customers.aggregate([{ $unwind: '$accounts' },
                        { $project: { _id: 0, acct: '$accounts.account_number', bal: '$accounts.balance' } }])
    .forEach(r => stored.push(r));
kt.gl_accounts.find().forEach(g => stored.push({ acct: g._id, bal: g.balance }));

// Decimal arithmetic is done by the server, so collect the pairs and let it sum them.
const pairs = stored.map(s => ({ acct: s.acct, stored: s.bal, ledger: ledger[s.acct] || D(0) }));
const tmp = kt.getCollection('_verify_tmp');
tmp.drop();
tmp.insertMany(pairs);
const summary = tmp.aggregate([
    { $addFields: { diff: { $subtract: ['$stored', '$ledger'] } } },
    { $facet: {
        totals: [{ $group: { _id: null, stored: { $sum: '$stored' }, ledger: { $sum: '$ledger' },
                             unaccounted: { $sum: { $abs: '$diff' } },
                             mismatched: { $sum: { $cond: [{ $ne: ['$diff', 0] }, 1, 0] } },
                             overdrawn: { $sum: { $cond: [{ $and: [{ $lt: ['$ledger', 0] },
                                                                   { $not: [{ $regexMatch: { input: '$acct', regex: '^9' } }] }] }, 1, 0] } } } }],
        rows: [{ $match: { diff: { $ne: D(0) } } }, { $sort: { acct: 1 } }, { $limit: 20 }],
    } },
]).toArray()[0];
tmp.drop();
const tt = summary.totals[0];

print('');
print('Summary: every value except the counts must be 0 for a correct ledger');
table([{
    accounts_checked: pairs.length,
    trial_balance_stored: tt.stored,
    trial_balance_ledger: tt.ledger,
    mismatched_accounts: tt.mismatched,
    naira_unaccounted: tt.unaccounted,
    overdrawn_per_ledger: tt.overdrawn,
}]);
if (summary.rows.length) {
    print('Mismatched accounts (first 20)');
    table(summary.rows.map(r => ({ account: r.acct, stored: r.stored, ledger: r.ledger, difference: r.diff })));
}
print(`(ledger aggregation over ${counts.ledger_legs} legs took ${aggMs} ms)`);

// KYC daily limits: counters (key-value) vs what the ledger says was sent today
const today = lagosDay();
const usage = kt.kyc_usage.find({ day: today }).toArray();
if (usage.length) {
    print('');
    print(`KYC usage for ${today}: key-value counter vs ledger`);
    const rows = usage.map(u => {
        const c = kt.customers.findOne({ _id: u.customer_id }, { name: 1, kyc_tier: 1, 'accounts.account_number': 1 });
        const tier = kt.kyc_tiers.findOne({ _id: c.kyc_tier });
        const accts = c.accounts.map(a => a.account_number);
        const sent = kt.transactions.aggregate([
            { $match: { type: 'TRANSFER', status: 'SUCCESS', from_account: { $in: accts },
                        created_at: { $gte: lagosMidnight() } } },
            { $group: { _id: null, s: { $sum: '$amount' } } }]).toArray();
        return { customer: c.name.first + ' ' + c.name.last, tier: c.kyc_tier,
                 counter_sent: u.sent, ledger_sent: sent.length ? sent[0].s : D(0),
                 limit: tier.daily_transfer_limit };
    }).sort((a, b) => a.customer.localeCompare(b.customer));
    table(rows);
}
