# Adaptive Engine V2 (Whisper Local 2.12.0)

## Local learning
- The acoustic recognizer and raw transcript are unchanged. The adaptive engine suggests replacements, never applies them without a user action.
- Saved edits provide phrase-pair observations. Approval of a segment promotes its evidence. Revised/reverted edits update evidence rather than counting a new sample. The current feedback record is keyed by segment, rule and source phrase; the dashboard counts current recorded decisions, not every click.
- Explicit project domain labels are saved as an optional project field. Legacy evidence remains general until recovered from a project; manual rules may be scoped to a domain. Other domain-specific evidence is excluded from editor suggestions. General rules remain available.
- Exact matching retains the existing context conflict resolver. Conservative spelling/sound-like Persian matching uses character-equivalence groups and bounded edit distance, not an acoustic phoneme model. A candidate requires two reviewed matching contextual observations, no conflicting replacement for that candidate and no negative feedback majority. The score is a ranking heuristic, not a calibrated probability.
- Explicit dismiss and reversal reduce priority; a dismissed rule is hidden for the corresponding segment/domain. Undo/redo feedback uses changes in source/target occurrence counts. Multiple occurrences of the same rule share one feedback record per segment/source.
- There is no neural model training, semantic embedding, ASR prompt conditioning or automatic replacement in this release.

## SQLite migration and storage
- The first launch of V2 loads correction-memory-v1.json into adaptive-memory-v2.sqlite3 if the database is empty. The old JSON remains unchanged as a legacy backup; it is not kept in sync after migration. Quit earlier versions before upgrading. No migration of real user data is performed by the isolated QA harness.
- Records have individual keys and JSON payloads; SQLite transactions persist changed records and remove obsolete ones. Stale concurrent writes are rejected. The database is local, with owner-only permissions.
- Fixed count caps on rules, observations, and evidence per rule are removed. However, the current architecture still loads working memory into RAM and serializes rows for change detection. It is not an unlimited-memory or indexed-query-only engine; large datasets require further profiling and indexing.

## Evaluation
Select a previously reviewed .whisper.json project in the adaptive dashboard. Evaluation runs on a snapshot without importing the project into learning. Only approved, non-excluded segments are counted. Known overlaps (observation keys, feedback keys, and raw-text hashes recorded by V2) are skipped. Legacy observations and differently worded/copied material can still overlap; use a genuinely held-out recording, never opened/imported for training. Proposal precision/recall compare distinct short substitution pairs against the reviewed reference, not individual occurrences. WER/CER use normalized word/grapheme edit distances; simulated WER/CER apply the first matching occurrence of each proposal to a temporary string. A zero denominator is shown as unavailable. User acceptance rate is not model accuracy.

## QA
Synthetic held-out contextual variant and domain tests, 5,102 rules / 10,103 populated context observations, learning beyond old caps, legacy byte preservation, database reopen and stale-writer protection, actual editor acceptance/reversal/redo and project-domain roundtrip, dark/light bilingual dashboard, compatibility regressions and system-library-only runtime signature checks. No representative real Persian speech accuracy or large-production latency claim is made.
