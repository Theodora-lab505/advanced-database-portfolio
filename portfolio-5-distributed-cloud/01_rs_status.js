// =====================================================================
// MIT 8103 Portfolio 5: replica set status report
//   mongosh "<uri>" --quiet --eval "const LABEL='...'" --file 01_rs_status.js
// =====================================================================
load('../portfolio-4-nosql/common.js');
header((typeof LABEL !== 'undefined') ? LABEL : 'Replica set status');

const st = rs.status(), conf = rs.conf();
const primary = st.members.find(m => m.stateStr === 'PRIMARY');
table(st.members.map(m => {
    const c = conf.members.find(x => x.host === m.name) || {};
    return {
        member: m.name, state: m.stateStr, health: m.health,
        priority: c.priority, votes: c.votes, hidden: !!c.hidden, delay_s: c.secondaryDelaySecs || 0,
        lag_s: (primary && m.health === 1 && m.optimeDate) ? Math.round((primary.optimeDate - m.optimeDate) / 1000) : '-',
        sync_source: m.syncSourceHost || '-',
    };
}));
print(`set ${st.set}, term ${st.term}; votes needed to elect: ${st.majorityVoteCount} of ${conf.members.filter(m => m.votes).length}; ` +
      `members needed for w:"majority": ${st.writeMajorityCount}`);
print(`electionTimeoutMillis ${conf.settings.electionTimeoutMillis}, heartbeatIntervalMillis ${conf.settings.heartbeatIntervalMillis}`);

const ri = db.getReplicationInfo();
print(`oplog: ${ri.logSizeMB} MB allocated, ${ri.usedMB} MB used, window ${ri.timeDiffHours} h ` +
      `(${ri.tFirst} .. ${ri.tLast})`);

if (primary && st.electionCandidateMetrics) {
    const e = st.electionCandidateMetrics;
    print('Last election won by the current primary:');
    table([{ reason: e.lastElectionReason, election_date: e.lastElectionDate, term: e.electionTerm,
             votes_needed: e.numVotesNeeded, priority: e.priorityAtElection,
             new_term_start: e.newTermStartDate, majority_writes_available: e.wMajorityWriteAvailabilityDate }]);
}
