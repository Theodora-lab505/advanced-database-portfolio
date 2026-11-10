// =====================================================================
// MIT 8103 Portfolio 4: graph traversal, key-value access, and analytics
// Run: mongosh "<uri>" --quiet --file 07_graph_keyvalue.js
// =====================================================================
load('common.js');
const mongo = db.getMongo();

// ---------------------------------------------------------------------
header('G1. Seed a "round-tripping" ring for the anti-money-laundering demo\n' +
       '    Money leaves account A and comes back to A through B and C within\n' +
       '    minutes; B also sends a little to D as noise.');
const [A, B, C, Dd] = ['4000000101', '4000000202', '4000000303', '4000000404'];
table([
    transferFunds(mongo, A, B, 45000, { reference: 'TRF-M-RING-1', narration: 'consultancy' }),
    transferFunds(mongo, B, C, 44000, { reference: 'TRF-M-RING-2', narration: 'supplies' }),
    transferFunds(mongo, B, Dd, 5000, { reference: 'TRF-M-RING-N', narration: 'lunch' }),
    transferFunds(mongo, C, A, 43000, { reference: 'TRF-M-RING-3', narration: 'refund' }),
].map(r => ({ reference: r.reference, status: r.status, reason: r.reason || '-' })));

// ---------------------------------------------------------------------
header('G2. $graphLookup: follow the money from A (graph traversal)\n' +
       '    Nodes = accounts, edges = successful transfers today.\n' +
       '    connectToField from_account uses index ix_from_account_time.');
const since = lagosMidnight();
const edge = { type: 'TRANSFER', status: 'SUCCESS', created_at: { $gte: since } };
const g0 = Date.now();
const flows = kt.transactions.aggregate([
    { $match: Object.assign({ from_account: A }, edge) },
    { $graphLookup: { from: 'transactions', startWith: '$to_account',
                      connectFromField: 'to_account', connectToField: 'from_account',
                      as: 'path', maxDepth: 4, depthField: 'depth', restrictSearchWithMatch: edge } },
    { $project: { from_account: 1, to_account: 1, amount: 1,
                  path: { $sortArray: { input: { $map: { input: '$path', in: {
                      hop: { $toInt: { $add: ['$$this.depth', 2] } }, ref: '$$this._id',
                      from: '$$this.from_account', to: '$$this.to_account', amount: '$$this.amount' } } },
                      sortBy: { hop: 1, ref: 1 } } } } },
    { $addFields: { returns_to_origin: { $in: [A, '$path.to'] } } },
]).toArray();
const graphMs = Date.now() - g0;
flows.forEach(f => {
    table([{ hop: 1, ref: f._id, from: f.from_account, to: f.to_account, amount: f.amount }].concat(f.path));
    print(f.returns_to_origin
        ? `  ALERT: funds that left ${A} came back to ${A} after ${Math.max(...f.path.filter(p => p.to === A).map(p => p.hop))} hops (round-tripping)`
        : '  no cycle back to the origin');
});
print(`  ($graphLookup took ${graphMs} ms)`);

// ---------------------------------------------------------------------
const AUG1 = new Date('2026-08-01T00:00:00+01:00'), SEP1 = new Date('2026-09-01T00:00:00+01:00');
const histEdge = { type: 'TRANSFER', status: 'SUCCESS', created_at: { $gte: AUG1, $lt: SEP1 } };
// customer-to-customer edges only (NIP transfers end at the GL settlement account)
const custEdge = Object.assign({ to_account: /^40/ }, histEdge);
const busiest = kt.transactions.aggregate([
    { $match: Object.assign({ from_account: /^40/ }, custEdge) },
    { $group: { _id: '$from_account', n: { $sum: 1 } } }, { $sort: { n: -1, _id: 1 } }, { $limit: 1 }]).toArray()[0];
header(`G3. Three-hop reach from the busiest August sender, ${busiest._id} (${busiest.n} transfers)\n` +
       '    Historical data: how many accounts can be reached, hop by hop?');
const reach = kt.transactions.aggregate([
    { $match: Object.assign({ from_account: busiest._id }, custEdge) },
    { $graphLookup: { from: 'transactions', startWith: '$to_account', connectFromField: 'to_account',
                      connectToField: 'from_account', as: 'down', maxDepth: 1, depthField: 'depth',
                      restrictSearchWithMatch: custEdge } },
    { $project: { first: { to: '$to_account', amount: '$amount' }, down: 1 } },
]).toArray();
const rows = [{ hop: 1, transfers: reach.length, accounts_reached: new Set(reach.map(r => r.first.to)).size }];
[0, 1].forEach(d => {
    const e = [].concat(...reach.map(r => r.down.filter(x => Number(x.depth) === d)));
    rows.push({ hop: d + 2, transfers: new Set(e.map(x => x._id)).size, accounts_reached: new Set(e.map(x => x.to_account)).size });
});
table(rows);

// ---------------------------------------------------------------------
header('K1. Key-value access: the KYC daily-usage counter\n' +
       '    _id = "<customer_id>:<day>" -> one O(1) primary-key lookup, and a TTL\n' +
       '    index deletes each counter automatically after it expires.');
const ringCustomers = kt.customers.find({ 'accounts.account_number': { $in: [A, B, C] } }, { _id: 1 }).toArray().map(c => c._id);
const keys = ringCustomers.map(id => id + ':' + lagosDay());
table(kt.kyc_usage.find({ _id: { $in: keys } }).toArray().map(u => ({ _id: u._id, sent: u.sent, expires_at: u.expires_at })));
print('  plan for one key: ' + explainSummary(kt.kyc_usage.find({ _id: keys[0] }).explain('executionStats')).plan);

header('K2. Atomic conditional increment on ONE document needs no transaction\n' +
       '    Limit 50,000: requests of 30,000, 15,000, then 10,000 for one customer.\n' +
       '    The check and the increment are a single atomic operation, so two\n' +
       '    concurrent requests can never both pass (compare Portfolio 3, I3a).');
const demoKey = 'demo:' + lagosDay();
kt.kyc_usage.deleteOne({ _id: demoKey });
kt.kyc_usage.insertOne({ _id: demoKey, sent: D('0.00'), expires_at: new Date(Date.now() + 86400e3) });
table([30000, 15000, 10000].map(a => {
    const r = kt.kyc_usage.updateOne(
        { _id: demoKey, $expr: { $lte: [{ $add: ['$sent', D(a)] }, D(50000)] } },
        { $inc: { sent: D(a) } });
    return { request: a, accepted: r.modifiedCount === 1, sent_after: kt.kyc_usage.findOne({ _id: demoKey }).sent };
}));
kt.kyc_usage.deleteOne({ _id: demoKey });

// ---------------------------------------------------------------------
header('A1. Aggregation pipeline with $lookup: August 2026 outflow by customer state');
const a0 = Date.now();
table(kt.transactions.aggregate([
    { $match: histEdge },
    { $project: { amount: 1, cust: { $first: '$legs.customer_id' } } },        // DR leg is stored first
    { $group: { _id: '$cust', outflow: { $sum: '$amount' }, transfers: { $sum: 1 } } },
    { $lookup: { from: 'customers', localField: '_id', foreignField: '_id', as: 'c',
                 pipeline: [{ $project: { 'address.state.name': 1 } }] } },
    { $group: { _id: { $ifNull: [{ $first: '$c.address.state.name' }, '(no address)'] },
                customers: { $sum: 1 }, transfers: { $sum: '$transfers' }, outflow: { $sum: '$outflow' } } },
    { $sort: { outflow: -1 } },
    { $project: { _id: 0, state: '$_id', customers: 1, transfers: 1, outflow: 1 } },
]).toArray(), ['state', 'customers', 'transfers', 'outflow']);
print(`  (pipeline took ${Date.now() - a0} ms)`);
