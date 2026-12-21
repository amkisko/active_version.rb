# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(undo_times, redo_times)
  [undo_times, redo_times].map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

if ARGV.first == "--self-test"
  stages = percentiles((1..20).to_a.reverse, (101..120).to_a)
  abort "incorrect stage p95" unless stages == [19, 119]
  puts JSON.generate(stages)
  exit
end

depth = Integer(ARGV.fetch(0))
abort "expected at least 20 snapshots" if depth < 20
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Schema.verbose = false
DatabaseHelper.define_schema
connection = Post.connection
post = Post.create!(title: "live", body: "fixed")
PostRevision.insert_all!((1..depth).map { |version| {post_id: post.id, version: version, title: version.to_s, body: "fixed"} })

def traverse(post, depth)
  [:undo!, :redo!].map do |step|
    Array.new(depth) do |index|
      start = milliseconds
      moved = post.public_send(step)
      elapsed = milliseconds - start
      version = (step == :undo!) ? depth - index : index + 2
      expected = (version == depth + 1) ? "live" : version.to_s
      abort "wrong move at #{version}" unless moved && post.title == expected && post.current_version == version
      elapsed
    end
  end
end

reads = 0
listener = ->(*args) { reads += 1 if args.last.fetch(:sql).start_with?("SELECT") }
Post.without_auditing do
  connection.transaction do
    traverse(Post.find(post.id), depth)
    raise ActiveRecord::Rollback
  end
  connection.transaction do
    GC.start
    objects = GC.stat(:total_allocated_objects)
    cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
    wall = milliseconds
    stages = ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { traverse(post, depth) }
    wall = milliseconds - wall
    cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
    objects = GC.stat(:total_allocated_objects) - objects
    abort "wrong history" unless PostRevision.count == depth + 1 && post.reload.title == "live"
    bytes = connection.select_value("PRAGMA page_size") * connection.select_value("PRAGMA page_count")
    puts JSON.generate([depth, reads, objects, cpu.round(3), wall.round(3), *percentiles(*stages), bytes])
    raise ActiveRecord::Rollback
  end
end
