# An executable model for ActiveVersion history

## Participants

Andrei Makarov (@amkisko)

## Recommendation

Start with a small independent Ruby model of observable history. Use ordinary RSpec examples to replay commands against real records. Keep models for audit events, workflow snapshots and locale copies separate. A model earns its maintenance cost if it detects incorrect outcomes that simpler regression examples miss.

The first experiment found ordered, unique version numbers alongside incorrect replay. It also exposed a read error and silent truncation after combining rows. See docs/issues/20261219082823_audit-replay-counterexamples.md for the runnable comparison and its limits. These findings justify a focused pilot. They do not establish a general advantage over careful example tests.

## State and observations

Let k identify one history by database or shard, destination, source type and the complete configured identity map. Use the same identity equality as the destination schema. Restrict the first model to single integer keys. Let H[k] be committed audit events in version order, S[k] the persisted source projection, and P a stack of pending events and source changes per transaction. Keep event order in a list. Model a missing field separately from a field set to nil.

For an ordinary create followed by successive single-writer updates from fresh source state, use a fixed list of tracked fields F. Require successful auditing with no skips, redaction, compaction, manual inserts, deletion or identity changes. Derive expected states from input commands independently of audit rows. For every accepted prefix ending at event j, after commit require

```text
expected[1] = project(F, create_input)
expected[j+1] = overwrite(expected[j], changed_fields[j+1])
read(k, version[j], F) = expected[j]
project(F, S[k]) = expected[last]
```

Here overwrite keeps absent keys and writes explicit nil values. Compare each stored update pair to the old and new projected values. A no-op assignment contributes no event in this fixture. A return to the initial value still has two transitions. Compare all prefixes because a correct final state can hide a wrong intermediate state.

For an accepted batch, let m be the largest visible version for k after acquiring the lock, or zero for an empty history. For r surviving events of that key require version[i] = m + i for 1 <= i <= r, in source event order. This is a local append rule. Existing history can have gaps. Uniqueness alone also permits a missing event or a failed writer.

For nested captures, the proposed rule is to append surviving inner events to the parent at the point of return. Rollback discards that frame. Only the outer commit makes writes durable. Decide how to handle an inner result, savepoint rollback and a different destination before accepting nested execution. If nesting is unsupported, require an explicit failure before executing the inner block. Keep detached SQL separate since preparing it reserves no versions.

## Implementation order

1. Reproduce both open findings as independent integration specs. First protect the latest readable state under compaction. Then settle nested order in RFC-0007 and test the agreed behavior. Keep the failing traces small. Compare actual field values, event pairs, exceptions and committed source state. Run both adapters before and after each fix.
2. Keep the bounded command comparison in test code only if it catches a failure beyond those direct examples or replaces duplicate checks. Start with the issue's input domain. Try a third update and two distinct keys. Enumerate shortest traces first. Preserve the smallest failing input and its observed output. Do not copy SQLBuilder, AuditCombiner or Active Record serialization into the expected results.
3. Extend with separate properties. For compaction compare the latest projected state before and after combining eligible history. Exclude discarded prefixes. Include untouched strings, nil, false, array values and an explicit clear. For privacy, vary just an excluded input and compare the allowed persisted payloads under a fixed policy, ignoring generated metadata. Test redaction and mirror columns independently. For identity, writing k must leave a different history unchanged, including keys sharing a component. An incomplete lookup must not broaden its scope.
4. Test writer schedules on PostgreSQL. Start with two connections, one existing source and empty or populated history. Record lock acquisition, fresh maximum read, assignment, insert, rollback and commit separately. For successful cooperating writers require a serial order compatible with completed commits and each writer's event order. Check that both expected writers succeed in the no-fault case. For rollback require no residual events. Use reversed overlapping lists and an unrelated row to distinguish ordering from global blocking. Confirm waits with the database. Keep a negative control where two unlocked previews choose the same version. Never equate version order with wall-clock order or require stale application objects to know a prior writer's values.
5. Expand only after review. RFC-0004 needs a separate model of the live value, stored pre-update snapshots, current pointer and redo branch. Test undo, redo, edit after undo, append, reload and rollback. Specify pointer lifetime first. For RFC-0003 use a partial map keyed by source identity and locale. Check independence with fallback disabled, then specify fallback and copy semantics separately.

## Scope and stopping rule

Keep the first pass deterministic, with Ruby, RSpec and the existing adapters. Record executed histories, smallest counterexamples, new distinct defects, elapsed suite time and database queries. Compare the direct examples and the model against the same broken and repaired versions. If the model only duplicates the direct tests, keep those tests and retire the generator.

Consider a bounded TLA+ model only if a remaining question concerns interleavings beyond the practical database schedules. Specify lock ownership, snapshots, wait and rollback explicitly. Start with two writers and two keys. Require the unsafe variant to yield a counterexample and replay it on PostgreSQL. Report the checked bounds. Deadlock freedom and eventual completion need separate assumptions on lock order, waiting and cancellation. A finite check cannot certify the Ruby implementation.

## Research basis

- The PropEr state machine documentation describes comparing actual command results with model postconditions and reducing failing sequences. Apply that approach in Ruby. https://proper.hexdocs.pm/proper_statem.html
- Ravi and Coblenz evaluated property tests using Python mutation testing. Section 3.4 limits transfer to other languages and leaves engineering cost open. Measure local value. https://cseweb.ucsd.edu/~mcoblenz/assets/pdf/OOPSLA_2025_PBT.pdf
- Newcombe and colleagues report finding an interleaving defect in a DynamoDB design while also testing production code. This is precedent for a later design check. https://www.cl.cam.ac.uk/teaching/2021/HLog%2BModC/How-Amazon-Web-Services-Uses-Formal-Methods.pdf
- Kuppe, Lamport and Ricketts distinguish finite TLC checks from deductive proof in The TLA+ Toolbox. https://lamport.azurewebsites.net/pubs/toolbox.pdf
- PostgreSQL 18 documents statement visibility at READ COMMITTED and row lock conflicts. The schedule above assumes the source and audit writes use the same connection per transaction, one stable source row per history and cooperating writers. https://www.postgresql.org/docs/18/transaction-iso.html and https://www.postgresql.org/docs/18/explicit-locking.html
