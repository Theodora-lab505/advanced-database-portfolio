// =====================================================================
// MIT 8103 Portfolio 4: print sample documents (the data model in practice)
// Run: mongosh "<uri>" --quiet --file 08_sample_documents.js
// =====================================================================
load('common.js');
const show = (title, doc) => { header(title); print(EJSON.stringify(doc, null, 2, { relaxed: true })); };

show('customers: Ngozi Eze (_id 5), two accounts embedded',
     kt.customers.findOne({ _id: 5 }));
show('customers: Emeka Nwosu (_id 2), a saved beneficiary embedded',
     kt.customers.findOne({ _id: 2 }, { name: 1, kyc_tier: 1, beneficiaries: 1, 'accounts.account_number': 1, 'accounts.balance': 1 }));
show('transactions: inter-bank (NIP) transfer, external bank embedded, 2 legs',
     kt.transactions.findOne({ _id: 'TRF-20261006-0001' }));
show('transactions: a reversal, referencing the original by its reference',
     kt.transactions.findOne({ _id: 'REV-20261010-0001' }));
show('transactions: a FAILED transfer (no legs, failure_reason required by the validator)',
     kt.transactions.findOne({ status: 'FAILED', _id: /^TRF-M-T2/ }));
show('kyc_tiers (reference collection) and kyc_usage (key-value)',
     { kyc_tiers: kt.kyc_tiers.find().toArray(), kyc_usage_sample: kt.kyc_usage.findOne() });
