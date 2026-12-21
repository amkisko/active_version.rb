# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(build, insert)
  [build, insert].map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

if ARGV.first == "--self-test"
  stages = percentiles((1..20).to_a.reverse, (101..120).to_a)
  abort "incorrect stage p95" unless stages == [19, 119]
  puts JSON.generate(stages)
  exit
end

revisions = ARGV.delete("--revisions")
capture = ARGV.delete("--capture")
associated = ARGV.delete("--associated")
abort "choose one batch mode" if [revisions, capture, associated].compact.size > 1
size = Integer(ARGV.fetch(0))
abort "expected a positive batch size" unless size.positive?
ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Schema.verbose = false
DatabaseHelper.define_schema
if capture
  class CapturePost < ApplicationRecord
    self.table_name = "posts"
    include ActiveVersion::Audits::HasAudits

    has_audits as: PostAudit
  end
end
connection = PostAudit.connection
posts = if associated
  connection.add_reference :post_audits, :associated, polymorphic: true
  PostAudit.reset_column_information
  class BatchTranslation < ApplicationRecord
    self.table_name = "post_translations"
    belongs_to :post
    include ActiveVersion::Audits::HasAudits

    has_audits as: PostAudit, associated_with: :post
  end
  Post.insert_all!(Array.new(size) { |i| {title: "post #{i}"} })
  Post.ids.map { |id| BatchTranslation.create!(post_id: id, locale: "fi", body: "old") }
else
  Array.new(capture ? 0 : size) { |i| Post.create!(title: "post #{i}", body: "old") }
end
posts.each { |post| post.body = "new" }
build = []
insert = []
reads = 0
listener = ->(*args) { reads += 1 if args.last.fetch(:sql).start_with?("SELECT") }

def batch(connection, posts, size, version)
  start = milliseconds
  sql = if version
    PostRevision.batch_insert_sql(posts, version: version)
  elsif posts.empty?
    PostAudit.batch_insert_sql(context: {action: "bench"}) do
      size.times { |i| CapturePost.create!(title: "post #{i}", body: "new") }
    end
  else
    PostAudit.batch_insert_sql(posts, context: {action: "bench"})
  end
  built = milliseconds
  connection.execute(sql)
  [built - start, milliseconds - built]
end

connection.transaction do
  2.times { |i| batch(connection, posts, size, revisions && i + 1) }
  if ARGV.include?("--profile")
    require "objspace"
    GC.start
    disabled = GC.disable
    begin
      ObjectSpace.trace_object_allocations do
        batch(connection, posts, size, revisions && 3)
      end
      counts = Hash.new(0)
      ObjectSpace.each_object do |object|
        file = ObjectSpace.allocation_sourcefile(object)
        next unless file&.include?("/lib/active_version/")

        source = file.split("/lib/").last
        counts["#{source}:#{ObjectSpace.allocation_sourceline(object)}"] += 1
      end
      abort "no library allocations observed" if counts.empty?
      puts JSON.generate(counts.sort_by { |location, count| [-count, location] }.first(18).to_h)
    ensure
      GC.enable unless disabled
    end
    raise ActiveRecord::Rollback
  end
  GC.start
  objects = GC.stat(:total_allocated_objects)
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
  wall = milliseconds
  ActiveSupport::Notifications.subscribed(listener, "sql.active_record") do
    20.times do |i|
      build_ms, insert_ms = batch(connection, posts, size, revisions && i + 3)
      build << build_ms
      insert << insert_ms
    end
  end
  wall = milliseconds - wall
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
  objects = GC.stat(:total_allocated_objects) - objects
  if revisions
    expected = posts.map { |post| [post.id, post.title, "new"] }
    abort "wrong revisions" unless PostRevision.count == size * 22 && PostRevision.where(version: 22).order(:post_id).pluck(:post_id, :title, :body) == expected
  elsif capture
    abort "wrong history" unless CapturePost.count == size * 22 && PostAudit.count == size * 22 && PostAudit.where(version: 1).distinct.count(:auditable_id) == size * 22
  else
    abort "wrong history" unless PostAudit.count == size * 23 && PostAudit.where(version: 23).count == size
    if associated
      expected = posts.map { |post| [post.id, post.post_id, "Post"] }
      actual = PostAudit.distinct.order(:auditable_id).pluck(:auditable_id, :associated_id, :associated_type)
      abort "wrong parents" unless actual == expected
    end
  end
  bytes = connection.select_value("PRAGMA page_size") * connection.select_value("PRAGMA page_count")
  puts JSON.generate([size, reads, objects, cpu.round(3), wall.round(3), *percentiles(build, insert), bytes])
  raise ActiveRecord::Rollback
end
