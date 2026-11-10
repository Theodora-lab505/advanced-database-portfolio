// =====================================================================
// MIT 8103 Portfolio 4: shared helpers for the mongosh scripts.
// Loaded with load('common.js') from the portfolio-4-nosql folder.
// =====================================================================

const kt = db.getSiblingDB('kobotrust');

// ---------- money and dates ----------
// Money is always Decimal128 (exact), never a JavaScript number (binary float).
function D(x) { return NumberDecimal(String(x)); }
function isDec(v) { return v != null && v._bsontype === 'Decimal128'; }
// The calendar day in Lagos (UTC+1), used as the KYC daily-limit window.
function lagosDay(d) { return new Date((d || new Date()).getTime() + 3600e3).toISOString().slice(0, 10); }
function lagosMidnight(d) { return new Date(lagosDay(d) + 'T00:00:00+01:00'); }

// ---------- output ----------
function fmt(v) {
    if (v === null || v === undefined) return '';
    if (v instanceof Date) return v.toISOString().replace('.000Z', 'Z');
    if (isDec(v)) return v.toString();
    if (typeof v === 'object') return EJSON.stringify(v, { relaxed: true });
    return String(v);
}
function header(title) {
    print('');
    print('='.repeat(72));
    title.split('\n').forEach(l => print(' ' + l));
    print('='.repeat(72));
}
function table(rows, cols) {
    if (!rows.length) { print('(0 rows)'); return; }
    cols = cols || Object.keys(rows[0]);
    const w = cols.map(c => Math.max(c.length, ...rows.map(r => fmt(r[c]).length)));
    const line = '+' + w.map(x => '-'.repeat(x + 2)).join('+') + '+';
    print(line);
    print('| ' + cols.map((c, i) => c.padEnd(w[i])).join(' | ') + ' |');
    print(line);
    rows.forEach(r => print('| ' + cols.map((c, i) => {
        const s = fmt(r[c]);
        return (typeof r[c] === 'number' || isDec(r[c])) ? s.padStart(w[i]) : s.padEnd(w[i]);
    }).join(' | ') + ' |'));
    print(line);
    print(`(${rows.length} row${rows.length === 1 ? '' : 's'})`);
}

// ---------- validation errors ----------
// Turn a DocumentValidationFailure (code 121) errInfo into readable lines,
// e.g. "$jsonSchema contact.phone pattern: regular expression did not match".
function describeValidation(errInfo) {
    const out = [];
    (function walk(node, rule, path) {
        if (Array.isArray(node)) return node.forEach(n => walk(n, rule, path));
        if (!node || typeof node !== 'object') return;
        const r = (node.operatorName === '$jsonSchema' || node.operatorName === '$expr') ? node.operatorName : rule;
        const p = node.propertyName ? path.concat(node.propertyName) : path;
        if (node.reason) {
            out.push(`${r} ${p.join('.')}${p.length ? ' ' : ''}${node.operatorName && node.operatorName !== r ? node.operatorName + ': ' : ''}${node.reason}`);
            return;
        }
        Object.keys(node).filter(k => k !== 'specifiedAs').forEach(k => walk(node[k], r, p));
    })(errInfo && errInfo.details, '', []);
    return out.join('; ');
}

// ---------- explain() helpers ----------
function findKey(o, key) {
    if (!o || typeof o !== 'object') return undefined;
    if (Object.prototype.hasOwnProperty.call(o, key)) return o[key];
    for (const k of Object.keys(o)) { const r = findKey(o[k], key); if (r !== undefined) return r; }
    return undefined;
}
function planStages(plan) {
    const out = [];
    (function walk(o) {
        if (Array.isArray(o)) return o.forEach(walk);
        if (o && typeof o === 'object') {
            if (typeof o.stage === 'string') out.push(o.stage + (o.indexName ? '[' + o.indexName + ']' : ''));
            Object.keys(o).forEach(k => walk(o[k]));
        }
    })(plan);
    return [...new Set(out)].join(' <- ');
}
function explainSummary(exp) {
    const es = findKey(exp, 'executionStats') || {};
    return {
        plan: planStages(findKey(exp, 'winningPlan')),
        keys_examined: es.totalKeysExamined,
        docs_examined: es.totalDocsExamined,
        returned: es.nReturned,
    };
}
// Median wall-clock time of `runs` executions after one warm-up.
function medianMs(fn, runs) {
    fn();
    const t = [];
    for (let i = 0; i < (runs || 7); i++) { const s = Date.now(); fn(); t.push(Date.now() - s); }
    t.sort((a, b) => a - b);
    return t[Math.floor(t.length / 2)];
}

// ---------- the transfer ----------
function BusinessError(code, message) {
    const e = new Error(message || code);
    e.business = true; e.code = code;
    return e;
}

// transferFunds: one multi-document ACID transaction (README §4).
//   1. idempotency: the reference is the transaction's _id, so a retry cannot insert twice
//   2. KYC daily limit: key-value counter, conditional atomic $inc
//   3. debit: guarded update, matches only if ACTIVE and balance >= amount (no overdraft)
//   4. credit: guarded update, matches only if ACTIVE
//   5. insert the transaction document with both ledger legs
// withTransaction() retries the whole callback on TransientTransactionError
// (e.g. a WriteConflict with a concurrent transfer touching the same document).
// Business failures abort the transaction and are then recorded as FAILED.
function transferFunds(mongo, from, to, amount, opts) {
    opts = opts || {};
    const amt = D(Number(amount).toFixed(2));           // same scale as the migrated data
    const ref = opts.reference || ('TRF-M-' + new ObjectId().toHexString());
    const channel = opts.channel || 'MOBILE';
    const outside = mongo.getDB('kobotrust');

    const existing = outside.transactions.findOne({ _id: ref }, { status: 1, failure_reason: 1 });
    if (existing) return { status: 'DUPLICATE', reference: ref, original_status: existing.status, attempts: 0 };

    const session = mongo.startSession();
    let attempts = 0, result;
    try {
        session.withTransaction(() => {
            attempts++;
            const d = session.getDatabase('kobotrust');
            const sender = d.customers.findOne({ 'accounts.account_number': from }, { kyc_tier: 1, 'accounts.$': 1 });
            if (!sender) throw BusinessError('UNKNOWN_ACCOUNT', 'Unknown account ' + from);
            const receiver = d.customers.findOne({ 'accounts.account_number': to }, { 'accounts.$': 1 });
            if (!receiver) throw BusinessError('UNKNOWN_ACCOUNT', 'Unknown account ' + to);

            const tier = d.kyc_tiers.findOne({ _id: sender.kyc_tier });
            const day = lagosDay(), key = sender._id + ':' + day;
            d.kyc_usage.updateOne({ _id: key },
                { $setOnInsert: { customer_id: sender._id, day: day, sent: D(0),
                                  expires_at: new Date(Date.now() + 2 * 86400e3) } },
                { upsert: true });
            const k = d.kyc_usage.updateOne(
                { _id: key, $expr: { $lte: [{ $add: ['$sent', amt] }, tier.daily_transfer_limit] } },
                { $inc: { sent: amt } });
            if (k.modifiedCount !== 1) throw BusinessError('DAILY_LIMIT_EXCEEDED');

            const s = d.customers.findOneAndUpdate(
                { _id: sender._id, accounts: { $elemMatch: { account_number: from, status: 'ACTIVE', balance: { $gte: amt } } } },
                { $inc: { 'accounts.$[a].balance': D((-Number(amount)).toFixed(2)) } },
                { arrayFilters: [{ 'a.account_number': from }], returnDocument: 'after',
                  projection: { accounts: { $elemMatch: { account_number: from } } } });
            if (!s) throw BusinessError(sender.accounts[0].status !== 'ACTIVE' ? 'ACCOUNT_NOT_ACTIVE' : 'INSUFFICIENT_FUNDS');

            const r = d.customers.findOneAndUpdate(
                { _id: receiver._id, accounts: { $elemMatch: { account_number: to, status: 'ACTIVE' } } },
                { $inc: { 'accounts.$[a].balance': amt } },
                { arrayFilters: [{ 'a.account_number': to }], returnDocument: 'after',
                  projection: { accounts: { $elemMatch: { account_number: to } } } });
            if (!r) throw BusinessError('ACCOUNT_NOT_ACTIVE');

            const now = new Date();
            d.transactions.insertOne({
                _id: ref, type: 'TRANSFER', status: 'SUCCESS', amount: amt, channel: channel,
                narration: opts.narration, from_account: from, to_account: to,
                created_at: now, completed_at: now,
                legs: [
                    { account_number: from, customer_id: sender._id, entry: 'DR', amount: amt, balance_after: s.accounts[0].balance },
                    { account_number: to, customer_id: receiver._id, entry: 'CR', amount: amt, balance_after: r.accounts[0].balance },
                ],
            });
            result = { status: 'SUCCESS', reference: ref,
                       from_balance: s.accounts[0].balance, to_balance: r.accounts[0].balance };
        }, { readConcern: { level: 'snapshot' }, writeConcern: { w: 'majority' } });
    } catch (e) {
        if (e.business) {
            const now = new Date();
            // Unlike the PostgreSQL schema, the document keeps WHO attempted the
            // failed transfer (from/to), with no ledger legs.
            outside.transactions.insertOne({
                _id: ref, type: 'TRANSFER', status: 'FAILED', amount: amt, channel: channel,
                narration: opts.narration, from_account: from, to_account: to,
                failure_reason: e.code, created_at: now, completed_at: now, legs: [] });
            result = { status: 'FAILED', reference: ref, reason: e.code };
        } else if (e.code === 11000) {
            result = { status: 'DUPLICATE', reference: ref, note: 'concurrent retry with the same reference' };
        } else {
            throw e;
        }
    } finally {
        session.endSession();
    }
    result.attempts = attempts;
    return result;
}
