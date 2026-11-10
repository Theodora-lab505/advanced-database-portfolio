// =====================================================================
// MIT 8103 Portfolio 4: create the KoboTrust collections with validators
// Run: mongosh "mongodb://127.0.0.1:27018/?replicaSet=kobotrust-rs" --quiet --file 02_create_collections.js
//
// MongoDB is "schema-flexible", not schema-less: a $jsonSchema validator
// enforces structure, and $expr enforces rules across fields, including two
// rules that needed a CHECK constraint or a deferred trigger in PostgreSQL.
// =====================================================================
load('common.js');

kt.dropDatabase();

// --- customers: profile + embedded accounts (bounded: at most 10) ---
kt.createCollection('customers', {
    validator: {
        $jsonSchema: {
            bsonType: 'object',
            required: ['_id', 'bvn', 'name', 'contact', 'kyc_tier', 'status', 'created_at', 'accounts'],
            properties: {
                _id:      { bsonType: ['int', 'long'] },
                bvn:      { bsonType: 'string', pattern: '^[0-9]{11}$' },
                name:     { bsonType: 'object', required: ['first', 'last'],
                            properties: { first: { bsonType: 'string', maxLength: 50 },
                                          last:  { bsonType: 'string', maxLength: 50 } } },
                contact:  { bsonType: 'object', required: ['email', 'phone'],
                            properties: { email: { bsonType: 'string', pattern: '^[^@]+@[^@]+\\.[^@]+$' },
                                          phone: { bsonType: 'string', pattern: '^\\+234[0-9]{10}$' } } },
                kyc_tier: { bsonType: ['int', 'long'], minimum: 1, maximum: 3 },
                status:   { enum: ['ACTIVE', 'SUSPENDED', 'CLOSED'] },
                created_at: { bsonType: 'date' },
                accounts: {
                    bsonType: 'array', maxItems: 10,
                    items: {
                        bsonType: 'object',
                        required: ['account_number', 'product', 'currency', 'balance', 'status', 'opened_at'],
                        properties: {
                            account_number: { bsonType: 'string', pattern: '^[0-9]{10}$' },
                            currency:       { enum: ['NGN'] },
                            balance:        { bsonType: 'decimal' },
                            status:         { enum: ['ACTIVE', 'FROZEN', 'CLOSED'] },
                        },
                    },
                },
            },
        },
        // Same rule as chk_no_overdraft in Portfolio 1, but over the embedded array
        $expr: { $allElementsTrue: [{ $map: { input: '$accounts', in: { $gte: ['$$this.balance', 0] } } }] },
    },
    validationLevel: 'strict',
    validationAction: 'error',
});

// --- transactions: one document per business event, ledger legs embedded ---
const sumLegs = (entry) => ({ $sum: { $map: {
    input: { $filter: { input: '$legs', cond: { $eq: ['$$this.entry', entry] } } },
    in: '$$this.amount' } } });

kt.createCollection('transactions', {
    validator: {
        $jsonSchema: {
            bsonType: 'object',
            required: ['_id', 'type', 'status', 'amount', 'channel', 'created_at', 'legs'],
            properties: {
                _id:     { bsonType: 'string', maxLength: 30 },          // the reference
                type:    { enum: ['DEPOSIT', 'WITHDRAWAL', 'TRANSFER', 'REVERSAL'] },
                status:  { enum: ['PENDING', 'SUCCESS', 'FAILED', 'REVERSED'] },
                amount:  { bsonType: 'decimal' },
                channel: { enum: ['MOBILE', 'WEB', 'USSD', 'POS', 'BRANCH', 'SYSTEM'] },
                created_at: { bsonType: 'date' },
                legs: {
                    bsonType: 'array',
                    items: {
                        bsonType: 'object', required: ['account_number', 'entry', 'amount'],
                        properties: {
                            account_number: { bsonType: 'string', pattern: '^[0-9]{10}$' },
                            entry:          { enum: ['DR', 'CR'] },
                            amount:         { bsonType: 'decimal' },
                            balance_after:  { bsonType: 'decimal' },
                        },
                    },
                },
            },
        },
        $expr: { $and: [
            { $gt: ['$amount', 0] },
            // Double entry: total DR = total CR. In PostgreSQL this needed a
            // DEFERRABLE constraint trigger across rows; here the legs are in one
            // document, so a validator can check it on every insert/update.
            { $eq: [sumLegs('DR'), sumLegs('CR')] },
            { $or: [{ $eq: [{ $size: '$legs' }, 0] }, { $eq: [sumLegs('DR'), '$amount'] }] },
            // posted (SUCCESS/REVERSED) <=> has legs
            { $eq: [{ $in: ['$status', ['SUCCESS', 'REVERSED']] }, { $gte: [{ $size: '$legs' }, 2] }] },
            // FAILED <=> failure_reason present
            { $eq: [{ $eq: ['$status', 'FAILED'] }, { $eq: [{ $type: '$failure_reason' }, 'string'] }] },
        ] },
    },
    validationLevel: 'strict',
    validationAction: 'error',
});

// --- small reference collections ---
kt.createCollection('kyc_tiers');
kt.createCollection('gl_accounts', { validator: { $jsonSchema: {
    bsonType: 'object', required: ['_id', 'name', 'balance'],
    properties: { _id: { bsonType: 'string', pattern: '^[0-9]{10}$' }, balance: { bsonType: 'decimal' } } } } });

// --- key-value: per-customer daily KYC usage, _id = "<customer_id>:<YYYY-MM-DD>" ---
kt.createCollection('kyc_usage');
kt.kyc_usage.createIndex({ expires_at: 1 }, { expireAfterSeconds: 0, name: 'ttl_expires_at' });

header('Collections created');
table(kt.getCollectionInfos().map(c => ({
    collection: c.name,
    validator: c.options.validator ? Object.keys(c.options.validator).join(' + ') : '-',
    validation: c.options.validationAction ? c.options.validationLevel + '/' + c.options.validationAction : '-',
})).sort((a, b) => a.collection.localeCompare(b.collection)));
print('kyc_usage TTL index: ' + EJSON.stringify(kt.kyc_usage.getIndexes().find(i => i.name === 'ttl_expires_at')));
