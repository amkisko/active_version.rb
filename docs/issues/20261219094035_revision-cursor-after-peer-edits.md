# Revision cursor after a second editor changes history

## Participants

Andrei Makarov (@amkisko)

## Decisions

Research finding only. No new restore policy has been adopted. The README explicitly keeps the undo cursor across reload on the same object. It also permits truncating the redo branch on an edit. RFC-0004 does not settle whether that permission survives another editor replacing the history suffix.

## Effects

On the working tree at 0e5e5a5, one instance can remove snapshots created by another instance even after reloading the current source, with optimistic locking enabled. High confidence for the fixture. The operations are sequential, with no overlapping database transactions. This finding concerns revision rows. The audit trail retained D in every case where the peer committed it. With no peer edit or with a peer rollback, the final snapshots and audit titles matched each other across runs.

The first instance edits A to B to C and undoes back to B, selecting revision 2. A fresh instance then writes D. Without reload a stale write is rejected. After reload the first instance sees D but retains cursor 2. Its next edit to E deletes rows beyond 2. A fresh instance making the same edit preserves those rows. This difference is consistent with the documented object-local cursor. The risk is using that cursor as authority to delete a suffix the editor has never observed.

The reused case is stronger. The second editor replaces C with D in slot 3 and returns the live value to B. The old and new histories have the same maximum, selected version and live title. The original object reloads and then removes D. Comparing only the maximum, title or cursor cannot distinguish the two histories. The lock_version values differ before and after reload.

## Reproduction

Save as tmp/math-research/evidence/editors.rb under the repository root. The fixture creates tables only in SQLite memory. It uses no application data.

```ruby
require "./benchmarks/pressure_probe"
require "./spec/support/database"
require "./spec/support/models"
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Schema.verbose = false
DatabaseHelper.define_schema
Post.connection.add_column(:posts, :lock_version, :integer, default: 0, null: false)
Post.reset_column_information

def state(post)
  [post.title, post.current_version, post.lock_version, post.revisions.order(:version).pluck(:title)]
end

[:same, :rollback, :stale, :reload, :fresh, :reused].each do |mode|
  post = Post.create!(title: "A")
  %w[B C].each { |value| post.update!(title: value) }
  post.undo!
  start = state(post)
  peer = Post.find(post.id)
  2.times { peer.undo! } if mode == :reused
  Post.transaction(requires_new: true) do
    peer.update!(title: "D") unless mode == :same
    raise ActiveRecord::Rollback if mode == :rollback
  end
  peer.update!(title: "B") if mode == :reused
  editor = case mode
  when :fresh then Post.find(post.id)
  when :stale then post
  else post.reload
  end
  before = state(editor)
  outcome = begin
    editor.update!(title: "E")
  rescue ActiveRecord::StaleObjectError
    :rejected
  end
  p [mode, start, before, outcome, state(Post.find(post.id)), editor.audits.ascending.map { |row| row.new_attributes["title"] }]
end
```

```sh
bundle exec ruby tmp/math-research/evidence/editors.rb
BUNDLE_GEMFILE=gemfiles/rails72.gemfile bundle exec ruby tmp/math-research/evidence/editors.rb
```

Both runs produced identical output on Ruby 4.0.2 with Active Record 8.1.3 and 7.2.3.2. Each line contains the mode, original state, state before writing E, write result final state from a fresh lookup and ordered audit titles. Each state contains title, current_version, lock_version and stored snapshot titles.

```text
[:same, ["B", 2, 6, ["A", "B", "C"]], ["B", 2, 6, ["A", "B", "C"]], true, ["E", 2, 7, ["A", "B"]], ["A", "B", "C", "B", "E"]]
[:rollback, ["B", 2, 6, ["A", "B", "C"]], ["B", 2, 6, ["A", "B", "C"]], true, ["E", 2, 7, ["A", "B"]], ["A", "B", "C", "B", "E"]]
[:stale, ["B", 2, 6, ["A", "B", "C"]], ["B", 2, 6, ["A", "B", "C", "B"]], :rejected, ["D", 4, 8, ["A", "B", "C", "B"]], ["A", "B", "C", "B", "D"]]
[:reload, ["B", 2, 6, ["A", "B", "C"]], ["D", 2, 8, ["A", "B", "C", "B"]], true, ["E", 3, 10, ["A", "B", "D"]], ["A", "B", "C", "B", "D", "E"]]
[:fresh, ["B", 2, 6, ["A", "B", "C"]], ["D", 4, 8, ["A", "B", "C", "B"]], true, ["E", 5, 10, ["A", "B", "C", "B", "D"]], ["A", "B", "C", "B", "D", "E"]]
[:reused, ["B", 2, 6, ["A", "B", "C"]], ["B", 2, 12, ["A", "B", "D"]], true, ["E", 2, 13, ["A", "B"]], ["A", "B", "C", "B", "C", "B", "D", "B", "E"]]
```

## Next

1. Preserve all six traces as controls. Check row identity as well as payload and audit history. Reproduce on PostgreSQL before making adapter claims.
2. Decide whether an intervening committed branch change should invalidate the cursor, reject the edit or allow truncation. Prefer rejecting an ambiguous destructive edit before changing any rows. Define whether independent metadata changes should count. Review the user-visible contract under the RFC process before implementation.
3. If protection is required, bind the cursor to evidence of the branch it selected. Validate and truncate within the same serialization boundary. Test races between checking and writing, including replacement at the same version. A fresh optimistic lock on the source alone did not catch the reload case.

## Source

- README.md, Revisions
- rfcs/0004-revisions.md
- lib/active_version/revisions/has_revisions.rb, create_revision_before_update
- lib/active_version/revisions/has_revisions/revision_queries.rb, current_version
- lib/active_version/revisions/has_revisions/revision_manipulation.rb, move_revision_pointer
- https://api.rubyonrails.org/classes/ActiveRecord/Locking/Optimistic.html
- docs/plans/20261219094035_history-properties-and-experiments.md

## Follow-up

The working implementation now rejects conflicting branch edits under draft RFC-0008. The earlier output above describes the pre-change behavior. See docs/issues/20261219100221_revision-branch-and-writer-pressure.md for the regression evidence and remaining limits.
