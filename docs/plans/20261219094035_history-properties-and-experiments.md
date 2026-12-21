# Which history properties to test next

This extends docs/plans/20261219082823_executable-history-model.md and the checks recorded in docs/issues/20261219092519_history-traces-and-depth.md. The experiments use the working tree including local changes. No change to public behavior is proposed for adoption without review.

## Participants

Andrei Makarov (@amkisko)

## Two editors and distinguishable histories

The first priority is a model with two instances of one persisted record. Keep a shared ordered list of snapshot identities and values. Each editor has its own live value, observed source lock, cursor and view of the selected branch. Give every newly stored snapshot a fresh label in the model even when it reuses a version number. Rollback restores the committed list. Reload must follow the selected cursor policy.

Two histories can have equal (live value, cursor, maximum version) and require different treatment on the next edit. The six cases in [the editor experiment](../issues/20261219094035_revision-cursor-after-peer-edits.md) include a witness. Source locking checks for stale updates as described by [Rails](https://api.rubyonrails.org/classes/ActiveRecord/Locking/Optimistic.html). The question after reload is whether the earlier branch selection still authorizes a deletion.

Candidate safety property for review. Let S be the set of row identities in the redo suffix when selected and D the set deleted by an ordinary branch edit. Exclude explicit pruning and independent retention jobs. Require D to be a subset of S. This prevents deletion of intervening inserts but misses in-place replacement. Include the observed content in the labels if such updates are supported. Also check that a rejected edit leaves both histories and the source unchanged. Require successful uncontested edits to preserve normal undo behavior, so always rejecting edits cannot pass.

## Choosing commands by coverage

A [de Bruijn cycle](https://staff.dc.uba.ar/becher/papers/edb.pdf) gives each possible length-three word once cyclically. Use ordered pairs as vertices and triples as directed edges. An Euler circuit spells a word of length 345 after duplicating the first two symbols at the end. Split it every 15 windows with two commands of overlap. Each chunk starts from a new record with the usual three setup commands. This preserves all 343 triples in the bodies. It changes their starting states.

Count distinct triples and distinct pairs of pre-state class and triple within a trace, including setup windows. The class records whether the cursor is set, above one, has redo available and whether snapshots are empty. These flags discard most state. A blocked or ineffective command still counts. [NIST's work on ordered combinations](https://www.nist.gov/publications/ordered-t-way-combinations-testing-state-based-systems) motivates considering order and starting state. The contiguous window metric here is our own choice.

Run the example alone. It uses the existing first RSpec group and selects an in-memory SQLite connection before setup. Create tmp/math-research/evidence and save the following as coverage_spec.rb there.

```ruby
require "./spec/integration/revision_traces_spec"

def DatabaseHelper.establish_test_connection
  ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
end

RSpec.world.example_groups.first.it "compares contiguous triples" do
  actions = [:write, :unchanged, :undo, :redo, :append, :reload, :rollback]
  prefix = [:write, :write, :undo]
  edges = actions.repeated_permutation(3).group_by { |word| word.take(2) }
  stack = [[:write, :write]]
  path = []
  until stack.empty?
    edge = edges.fetch(stack.last).pop
    edge ? stack << edge.drop(1) : path << stack.pop
  end
  word = path.reverse.map(&:first) + [path.first.last]
  chunks = (0...(word.size - 2)).step(15).map { |i| prefix + word.slice(i, 17) }
  expect(chunks.flat_map { |trace| trace.drop(3).each_cons(3).to_a }.sort).to eq(actions.repeated_permutation(3).sort)

  count = lambda do |traces|
    windows = []
    traces.each do |trace|
      state = ["initial", nil, []]
      trace.each_with_index do |command, i|
        _, cursor, versions = state
        context = [!cursor.nil?, cursor.to_i > 1, cursor.to_i < versions.length && !cursor.nil?, versions.empty?]
        windows << [context, trace.slice(i, 3)] if i + 2 < trace.length
        state = step(state, command, "edit #{i}")
      end
    end
    [traces.size, traces.sum(&:length), windows.map(&:last).uniq.size, windows.uniq.size]
  end
  seeds = [1729, 1, 32, 64, 128, 256, 512, 1024, 4096].flat_map { |n| (n...n+8).to_a }
  seeded = seeds.map do |seed|
    random = Random.new(seed)
    prefix + Array.new(17) { [:write, *actions].sample(random: random) }
  end
  p [:default, *count.call(seeded.first(8))]
  p [:extended, *count.call(seeded)]
  [[:weighted, [:write, *actions]], [:uniform, actions]].each do |label, alphabet|
    samples = 10.times.map do |batch|
      traces = chunks.each_with_index.map do |chunk, i|
        random = Random.new(1729 + batch * chunks.size + i)
        prefix + Array.new(chunk.size - prefix.size) { alphabet.sample(random: random) }
      end
      count.call(traces)
    end
    p [label, *samples.transpose.map(&:minmax)]
  end
  p [:constructed, *count.call(chunks)]
  chunks.each { |trace| expect(mismatch(trace)).to be_nil }
end
```

```sh
POLYRUN_COVERAGE_DISABLE=1 bin/rspec tmp/math-research/evidence/coverage_spec.rb -e 'compares contiguous'
BUNDLE_GEMFILE=gemfiles/rails72.gemfile POLYRUN_COVERAGE_DISABLE=1 bundle exec rspec tmp/math-research/evidence/coverage_spec.rb -e 'compares contiguous'
```

Ruby 4.0.2 with Active Record 8.1.3 and 7.2.3.2 produced the following rows. Each run passed one example. Columns after the label give traces, steps, distinct triples and distinct class-triple pairs. Ranges give minima and maxima over ten seed blocks with matching trace lengths. The weighted sample doubles the chance of write relative to each other action.

```text
[:default, 8, 160, 103, 119]
[:extended, 72, 1440, 310, 645]
[:weighted, [23, 23], [458, 458], [193, 221], [283, 313]]
[:uniform, [23, 23], [458, 458], [222, 237], [304, 328]]
[:constructed, 23, 458, 343, 359]
```

Only the constructed cases exercised SQLite in this example. All 23 agreed with the single-editor oracle after every step. The other rows count model paths. The longer seeded run covered more class-triple pairs. No comparison of defect detection or runtime follows from these counts.

Keep the short randomized traces. Before adding another default check, repeat the comparison against the same broken variants with identical step budgets. Include the existing unchanged-save defect, a stale cursor and a rollback defect. Count distinct faults detected, database statements and elapsed time. Vary setup states to target missing feasible pairs. Keep any minimal new counterexample even if the generator adds no value.

## Further experiments in priority order

1. Replay after compaction. Apply [metamorphic testing](https://i.cs.hku.hk/~tse/Papers/2010s/hlmtCSUR.html) to all retained versions v for one complete identity, fixed projection and a successful create followed by updates. For a retention limit m, compare read(compact(H,m),v) with read(H,v) and independently with the input prefix projected at v. Compare incremental and final compaction under identical retention rules. Use associative right-biased map merge for normalized field assignments. Test missing keys, explicit nil, false and arrays. Reversing two updates to one field must be detectable. Exclude discarded versions, metadata and unsupported payload shapes.
2. Privacy across executions. Extend spec/integration/audit_projection_spec.rb using a restricted [trace comparison](https://www.cs.cornell.edu/fbs/publications/Hyperproperties.JCS.pdf). Fix public inputs, actions, changed fields and policy. Vary only valid secret values, including collection length. Require identical permitted observations after each write and compaction, including masked fields, mirror columns and replay. Check row count when the policy hides event existence. Specify metadata, errors and timing separately. This cannot certify every channel.
3. Writer ordering. For the cooperating writer API record unique test event labels, pre-write versions, transaction outcomes and confirmed waits. Check that committed rows match some allowed serial order with exactly the surviving inputs. For larger histories infer only justified dependencies, following [Elle's observability constraints](https://www.vldb.org/pvldb/vol14/p268-alvaro.pdf). A wait graph and a serialization graph answer different questions. Do not infer commit order from client timestamps. Restrict conclusions to this API under [PostgreSQL statement visibility](https://www.postgresql.org/docs/18/transaction-iso.html). Detached SQL remains a negative control.
4. Short-history performance. Repeat the unresolved gate in randomized pairs of old and new processes with identical fixtures on an idle host. [Blocking](https://www.itl.nist.gov/div898/handbook/pri/section3/pri332.htm) motivates matching nearby runs. Preselect the pair count and report raw paired log time ratios, their median and uncertainty across independent pairs. Keep absolute ceilings and object and query counts separate. A favorable relative change cannot clear a failed absolute gate.

Use the current Ruby test stack first. Reconsider a solver if a concrete failing schedule cannot be isolated with the bounded checks.
