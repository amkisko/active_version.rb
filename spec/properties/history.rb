# frozen_string_literal: true

require "polyrun/property"
require "active_version"
require_relative "../support/database"
require_relative "../support/models"
require_relative "../support/revision_trace"

ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Migration.verbose = false
DatabaseHelper.define_schema

class HistoryPostAudit < ApplicationRecord
  self.table_name = "post_audits"
  include ActiveVersion::Audits::AuditRecord
end

class HistoryPost < ApplicationRecord
  self.table_name = "posts"
  serialize :body, coder: JSON
  include ActiveVersion::Audits::HasAudits

  has_audits as: HistoryPostAudit
end

property = Polyrun::Property
body = property.elements([nil, false, true, "", "a", "b", [], [nil], [false, nil], ["a", "b"], {"nested" => ["x", nil]}])
history = property.record("limit" => property.integer(min: 1, max: 4),
  "values" => property.array(of: body, min: 2, max: 8))

property.check(:audit_replay, input: history,
  examples: [{"limit" => 2, "values" => [[false, nil], nil, ["a", "b"], false]}]) do |input, check|
  limit = input.fetch("limit")
  values = input.fetch("values")
  HistoryPost.with_audited_options(max_audits: limit) do
    post = HistoryPost.new
    values.each_with_index do |payload, index|
      post.update!(title: "edit #{index}", body: payload)
      rows = post.active_audits.sort_by(&:version)
      check.assert(:retained_versions, rows.map(&:version) == (1..index + 1).to_a.last(limit))
      current = rows.last.new_attributes
      check.assert(:new_title, current.is_a?(Hash) && current["title"] == post.title)
      if index.positive?
        previous = rows.last.old_attributes
        check.assert(:previous_title, previous.is_a?(Hash) && previous["title"] == "edit #{index - 1}")
      end
      rows.each do |row|
        replay = post.audit_revision(version: row.version)
        check.assert(:title, replay.title == "edit #{row.version - 1}")
        check.assert(:body, replay.body == values.fetch(row.version - 1))
      end
    end
  end
ensure
  DatabaseHelper.empty_test_tables
end

property.machine(:revision_branch,
  initial: -> { ["initial", nil, []] },
  subject: -> { Post.create!(title: "initial") },
  observe: ->(post) { [*RevisionTrace.observe(post), post.title] },
  cleanup: ->(_) { DatabaseHelper.empty_test_tables }) do |machine|
  title_input = property.text(alphabet: "abc", min: 1, max: 5)
  machine.command(:write, weight: 3, args: title_input,
    predict: ->(state, title) { [RevisionTrace.step(state, :write, title), true] },
    apply: ->(post, title) { post.update!(title: title) })

  machine.command(:unchanged, args: property.constant(nil),
    predict: ->(state, _) { [state, true] },
    apply: ->(post, _) { RevisionTrace.execute(post, :unchanged, nil) })

  machine.command(:rollback, args: title_input,
    predict: ->(state, _) { [state, state.first] },
    apply: ->(post, title) { RevisionTrace.execute(post, :rollback, title).title })

  machine.command(:read,
    args: ->((_, _, snapshots)) { property.integer(min: 1, max: snapshots.size + 1) },
    predict: lambda { |state, version|
      title = state.last[version - 1]
      [state, title && [title, true]]
    },
    apply: lambda { |post, version|
      revision = post.at_version(version)
      revision.is_a?(Post) ? [revision.title, revision.readonly?] : revision
    })

  [:undo, :redo, :append].each do |action|
    available = lambda do |(_, cursor, snapshots)|
      if action == :redo
        !cursor.nil? && cursor < snapshots.length
      else
        snapshots.any? && cursor != 1
      end
    end
    perform = ->(post, _) { RevisionTrace.execute(post, action, nil) }
    machine.command(action, args: property.constant(nil), guard: available,
      predict: ->(state, _) { [RevisionTrace.step(state, action, nil), true] }, apply: perform)
    machine.command("reject_#{action}", args: property.constant(nil), reject: true,
      guard: ->(state) { !available.call(state) },
      predict: ->(state, _) { [state, false] }, apply: perform)
  end

  machine.invariant(:source) { |(live, _, _), seen| live == seen.first }
  machine.invariant(:cursor) { |(_, cursor, snapshots), seen| (cursor || snapshots.size) == seen[1] }
  machine.invariant(:snapshots) { |(_, _, snapshots), seen| snapshots == seen[2] }
  machine.invariant(:loaded_title) { |(live, _, _), seen| live == seen.last }
end
