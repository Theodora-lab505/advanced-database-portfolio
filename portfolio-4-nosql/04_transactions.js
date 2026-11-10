// =====================================================================
// MIT 8103 Portfolio 4: ACID transactions in MongoDB
// Run: mongosh "<uri>" --quiet --file 04_transactions.js
// Uses the sample customers from Portfolio 1 (account numbers 30100000xx).
// =====================================================================
load('common.js');
const mongo = db.getMongo();
function acct(n) {
    const c = kt.customers.findOne({ 'accounts.account_number': n }, { name: 1, 'accounts.$': 1 });
    return { account: n, owner: c.name.first + ' ' + c.name.last, balance: c.accounts[0].balance, status: c.accounts[0].status };
}

header('T0. Multi-document transactions need a replica set\n' +
       '    The Windows service on port 27017 is a standalone mongod:');
try {
    const standalone = new Mongo('mongodb://127.0.0.1:27017/?retryWrites=false');
    const h = standalone.getDB('admin').hello();
    print(`  port 27017: setName=${h.setName || '(none: standalone)'}, isWritablePrimary=${h.isWritablePrimary}`);
    const s = standalone.startSession();
    s.startTransaction();
    s.getDatabase('scratch').t.insertOne({ x: 1 });
    s.commitTransaction();
    print('  unexpected: the transaction committed');
} catch (e) {
    // Every statement in a transaction carries a transaction number (txnNumber).
    // A standalone server has no oplog and rejects it with error 20 ("Transaction
    // numbers are only allowed on a replica set member or mongos"); the Node.js
    // driver inside mongosh replaces that message with its own hint below.
    print(`  startTransaction + insert on port 27017 => REJECTED (${e.name}): ${e.message}`);
    print('  (the driver rewrites the server\'s error 20 "Transaction numbers are only allowed on a');
    print('   replica set member or mongos"; the cause is the same: no replica set, no transactions)');
}
print(`  port 27018 (replica set "${db.hello().setName}", primary=${db.hello().isWritablePrimary}) is used for everything below.`);

header('T1. A successful transfer: Fatima -> Adaeze 10,000');
table([acct('3010000003'), acct('3010000001')]);
const t1 = transferFunds(mongo, '3010000003', '3010000001', 10000, { reference: 'TRF-M-T1-COMMIT', narration: 'Invoice 17' });
table([t1]);
table([acct('3010000003'), acct('3010000001')]);
print('The transaction document (double-entry legs embedded):');
print(EJSON.stringify(kt.transactions.findOne({ _id: 'TRF-M-T1-COMMIT' }), null, 2, { relaxed: true }));

header('T2. Business failures abort the transaction and are recorded as FAILED\n' +
       '    Tunde: KYC Tier 1 (daily limit 50,000), balance 40,000. Ibrahim: balance 0.');
const t2 = [
    transferFunds(mongo, '3010000004', '3010000001', 30000, { reference: 'TRF-M-T2-RENT1', channel: 'USSD' }),
    transferFunds(mongo, '3010000004', '3010000001', 25000, { reference: 'TRF-M-T2-RENT2', channel: 'USSD' }),
    transferFunds(mongo, '3010000007', '3010000001', 1000,  { reference: 'TRF-M-T2-NOFUNDS', channel: 'USSD' }),
    transferFunds(mongo, '3010000003', '3019999999', 5000,  { reference: 'TRF-M-T2-UNKNOWN' }),
];
table(t2.map(r => ({ reference: r.reference, status: r.status, reason: r.reason || '-', attempts: r.attempts })));
print('Stored documents (FAILED ones keep from/to, with no ledger legs):');
table(kt.transactions.find({ _id: /^TRF-M-T2/ }).toArray().map(t => ({
    _id: t._id, status: t.status, failure_reason: t.failure_reason || '-',
    from: t.from_account, to: t.to_account, legs: t.legs.length })));
print('KYC counters (key-value). Ibrahim\'s failed attempt incremented his counter inside the');
print('transaction, then the abort rolled the increment AND the upsert back, so he has no document:');
table(kt.kyc_usage.find({ day: lagosDay() }).toArray().map(u => ({ _id: u._id, sent: u.sent, expires_at: u.expires_at })));
table([acct('3010000004'), acct('3010000007')]);

header('T3. Idempotency: the app retries TRF-M-T2-RENT1 after a timeout');
table([transferFunds(mongo, '3010000004', '3010000001', 30000, { reference: 'TRF-M-T2-RENT1' })]);
table([acct('3010000004')]);

header('T4. Explicit abort, and isolation of uncommitted changes');
{
    const s = mongo.startSession();
    s.startTransaction({ readConcern: { level: 'snapshot' }, writeConcern: { w: 'majority' } });
    const sd = s.getDatabase('kobotrust');
    sd.customers.updateOne({ 'accounts.account_number': '3010000003' },
                           { $inc: { 'accounts.$.balance': D(-1000000) } });
    const inside = sd.customers.findOne({ 'accounts.account_number': '3010000003' }, { 'accounts.$': 1 }).accounts[0].balance;
    const outsideView = kt.customers.findOne({ 'accounts.account_number': '3010000003' }, { 'accounts.$': 1 }).accounts[0].balance;
    print(`  inside the transaction : Fatima's balance = ${inside}`);
    print(`  another client (outside): Fatima's balance = ${outsideView}   <- no dirty read`);
    s.abortTransaction();
    s.endSession();
    print(`  after abortTransaction(): ${acct('3010000003').balance}`);
}

header('T5. Concurrent transactions on the same document: WriteConflict\n' +
       '    PostgreSQL made the second writer WAIT for the row lock (Portfolio 3).\n' +
       '    MongoDB fails the second writer IMMEDIATELY and labels the error so the\n' +
       '    client knows to retry the whole transaction.');
{
    const s1 = mongo.startSession(), s2 = mongo.startSession();
    const d1 = s1.getDatabase('kobotrust'), d2 = s2.getDatabase('kobotrust');
    s1.startTransaction(); s2.startTransaction();
    d1.customers.updateOne({ 'accounts.account_number': '3010000002' }, { $inc: { 'accounts.$.balance': D(-100) } });
    print('  [A] debited Emeka 100 (not yet committed)');
    const t = Date.now();
    try {
        d2.customers.updateOne({ 'accounts.account_number': '3010000002' }, { $inc: { 'accounts.$.balance': D(-200) } });
        print('  [B] unexpected: second write succeeded');
    } catch (e) {
        print(`  [B] debit Emeka 200 => ${e.codeName} (code ${e.code}) after ${Date.now() - t} ms`);
        print(`      errorLabels: ${JSON.stringify(e.errorLabels)}`);
        try { s2.abortTransaction(); } catch (ignored) { /* already aborted by the server */ }
    }
    s1.commitTransaction();
    print('  [A] commit => OK');
    print('  [B] retries the whole transaction from the start (withTransaction does this automatically):');
    s2.startTransaction();
    d2.customers.updateOne({ 'accounts.account_number': '3010000002' }, { $inc: { 'accounts.$.balance': D(-200) } });
    s2.commitTransaction();
    print(`  [B] retry committed. Emeka: 350,000 - 100 - 200 = ${acct('3010000002').balance}`);
    s1.endSession(); s2.endSession();
    // T5 moved money without ledger legs; put it back so the ledger still reconciles
    kt.customers.updateOne({ 'accounts.account_number': '3010000002' }, { $inc: { 'accounts.$.balance': D(300) } });
}

header('T6. The validators reject invalid documents (error 121)');
function tryWrite(label, fn) {
    try { fn(); print(`  ${label} => ACCEPTED (unexpected)`); }
    catch (e) {
        print(`  ${label}`);
        print(`      => code ${e.code}: ${e.message}`);
        const why = e.code === 121 ? describeValidation(e.errInfo) : '';
        if (why) print(`         failed: ${why}`);
    }
}
tryWrite('unbalanced transaction (DR 500, CR 400)', () => kt.transactions.insertOne({
    _id: 'TRF-M-T6-UNBAL', type: 'TRANSFER', status: 'SUCCESS', amount: D(500), channel: 'MOBILE', created_at: new Date(),
    legs: [{ account_number: '3010000003', entry: 'DR', amount: D(500) },
           { account_number: '3010000001', entry: 'CR', amount: D(400) }] }));
tryWrite('FAILED transaction without failure_reason', () => kt.transactions.insertOne({
    _id: 'TRF-M-T6-NOREASON', type: 'TRANSFER', status: 'FAILED', amount: D(500), channel: 'MOBILE',
    created_at: new Date(), legs: [] }));
tryWrite('amount stored as a binary double (500.1)', () => kt.transactions.insertOne({
    _id: 'TRF-M-T6-DOUBLE', type: 'TRANSFER', status: 'FAILED', amount: 500.1, channel: 'MOBILE',
    failure_reason: 'X', created_at: new Date(), legs: [] }));
tryWrite('set an account balance to -1 (overdraft)', () => kt.customers.updateOne(
    { 'accounts.account_number': '3010000007' }, { $set: { 'accounts.$.balance': D(-1) } }));
tryWrite('customer with a non-+234 phone number', () => kt.customers.insertOne({
    _id: 999999, bvn: '29999999999', name: { first: 'Test', last: 'User' },
    contact: { email: 't@x.example', phone: '08031234567' }, kyc_tier: 1, status: 'ACTIVE',
    created_at: new Date(), accounts: [] }));
tryWrite('duplicate account number in another customer', () => kt.customers.insertOne({
    _id: 999998, bvn: '29999999998', name: { first: 'Test', last: 'User' },
    contact: { email: 't2@x.example', phone: '+2348000000998' }, kyc_tier: 1, status: 'ACTIVE',
    created_at: new Date(), accounts: [{ account_number: '3010000001', product: { code: 'WAL01' },
                                          currency: 'NGN', balance: D(0), status: 'ACTIVE', opened_at: new Date() }] }));
