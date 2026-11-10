// =====================================================================
// MIT 8103 Portfolio 5: what happens when a MAJORITY of members is lost.
// run_portfolio5.ps1 shuts down 27019 and 27020, waits for the election
// timeout, then runs this against the only survivor:
//   mongosh "mongodb://127.0.0.1:27018/?directConnection=true" --quiet --file 04_majority_loss.js
// =====================================================================
load('../portfolio-4-nosql/common.js');
header('A1. 27019 and 27020 are down: 1 of 3 members (no majority) is left');

const h = db.hello();
print(`  27018 now: isWritablePrimary=${h.isWritablePrimary}, secondary=${h.secondary}, ` +
      `known primary=${h.primary || '(none)'}`);
print('  A primary that cannot see a majority steps down by itself, so that two halves');
print('  of a split network can never both accept writes (no split brain).');

try {
    kt.p5_markers.insertOne({ _id: 'during-outage-' + Date.now() });
    print('  write on 27018 => ACCEPTED (unexpected)');
} catch (e) {
    print(`  write on 27018 directly                => ${e.codeName || e.name}: ${e.message}`);
}
{
    const t = Date.now();
    try {
        const m = new Mongo('mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=kobotrust-rs&serverSelectionTimeoutMS=5000');
        m.getDB('kobotrust').p5_markers.insertOne({ x: 1 });
        print('  application write => ACCEPTED (unexpected)');
    } catch (e) {
        print(`  application write (replica set URI)    => no primary to send it to; failed after ${Date.now() - t} ms:`);
        print(`                                             ${e.name}: ${String(e.message).slice(0, 90)}`);
    }
}

db.getMongo().setReadPref('secondaryPreferred');
const t = Date.now();
const c = kt.customers.findOne({ 'accounts.account_number': '3010000003' }, { 'accounts.$': 1 });
print(`  read with readPreference secondaryPreferred => Fatima's balance ${c.accounts[0].balance} ` +
      `(${Date.now() - t} ms): reads stay AVAILABLE, writes do not`);
print('  => in CAP terms the replica set chooses Consistency over Availability for writes during a partition.');
