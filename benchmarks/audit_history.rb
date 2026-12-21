# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(writes, replays)
  [writes, replays].map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

if ARGV.first == "--self-test"
  stages = percentiles((1..20).to_a.reverse, (101..120).to_a)
  abort "incorrect stage p95" unless stages == [19, 119]
  puts JSON.generate(stages)
  exit
end

if ARGV.first == "--check"
  # Use a fresh process for each sample. Absolute resource limits are host-specific.
  limits = JSON.parse(ENV.fetch("HISTORY_LIMITS", "{}"))
  keys = %w[sources reads objects cpu_ms wall_ms write_p95_ms replay_p95_ms sqlite_bytes]
  abort "unknown metric" unless (limits.keys - keys.drop(1)).empty?
  samples = [1, 4, 4, 1, 1, 4, 4, 4].map do |load|
    output = IO.popen([RbConfig.ruby, __FILE__, load.to_s], &:read)
    abort "probe failed" unless $?.success?
    row = JSON.parse(output)
    abort "invalid sample" unless row.size == keys.size && row.first == load
    abort "read budget exceeded" unless row[1].between?(1, 80 * load)
    row
  end
  samples.group_by(&:first).each do |load, group|
    medians = keys.zip(group.transpose.map { |values| values.sort.fetch(values.size / 2) }).to_h
    puts JSON.generate(samples: group, medians: medians)
    next unless load == 4

    limits.each do |metric, limit|
      abort "#{metric} exceeds #{limit}" if medians.fetch(metric) > limit
    end
  end
  exit
end

size = Integer(ARGV.fetch(0))
abort "expected positive source count" unless size.positive?
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Schema.verbose = false
DatabaseHelper.define_schema

class HistoryPost < ApplicationRecord
  self.table_name = "posts"
  include ActiveVersion::Audits::HasAudits

  has_audits as: PostAudit, max_audits: 3
end

def round_trip(posts, version)
  title = "title #{version}"
  start = milliseconds
  posts.each { |post| post.update!(title: title) }
  written = milliseconds
  posts.each do |post|
    revision = post.audit_revision(version: version)
    abort "wrong replay at #{version}" unless revision.title == title && revision.body == "unchanged" && revision.status.nil?
  end
  [written - start, milliseconds - written]
end

connection = PostAudit.connection
writes = []
replays = []
reads = 0
listener = ->(*args) { reads += 1 if args.last.fetch(:sql).start_with?("SELECT") }

connection.transaction do
  posts = Array.new(size) { HistoryPost.create!(title: "A", body: "unchanged", status: nil) }
  (2..5).each { |version| round_trip(posts, version) }
  GC.start
  objects = GC.stat(:total_allocated_objects)
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
  wall = milliseconds
  ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
    (6..25).each do |version|
      write, replay = round_trip(posts, version)
      writes << write
      replays << replay
    end
  end
  wall = milliseconds - wall
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
  objects = GC.stat(:total_allocated_objects) - objects
  posts.each do |post|
    abort "wrong retention" unless post.active_audits.map(&:version).sort == [23, 24, 25]
  end
  bytes = connection.select_value("PRAGMA page_size") * connection.select_value("PRAGMA page_count")
  puts JSON.generate([size, reads, objects, cpu.round(3), wall.round(3), *percentiles(writes, replays), bytes])
  raise ActiveRecord::Rollback
end
