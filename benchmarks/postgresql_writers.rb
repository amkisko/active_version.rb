# frozen_string_literal: true

require_relative "pressure_probe"
require_relative "../spec/support/database"
require_relative "../spec/support/models"
require "timeout"

BODY_BYTES = Integer(ENV.fetch("BODY_BYTES", 4))
DELAY_MS = Float(ENV.fetch("SQL_DELAY_MS", 0))
SKIP_SNAPSHOTS = ARGV.include?("--conditional-skip")
abort "expected 1 to 262144 body bytes" unless (1..262144).cover?(BODY_BYTES)
abort "expected 0 to 10 milliseconds" unless (0..10).cover?(DELAY_MS)
BODY = Random.new(1729).bytes((BODY_BYTES + 1) / 2).unpack1("H*").byteslice(0, BODY_BYTES).freeze

def milliseconds(clock = Process::CLOCK_MONOTONIC)
  Process.clock_gettime(clock, :float_millisecond)
end

def percentiles(stages)
  stages.transpose.map { |values| values.sort.fetch((values.size * 0.95).ceil - 1).round(3) }
end

def backend_sample(pids)
  lines = IO.popen(["ps", "-p", pids.join(","), "-o", "time=,rss="], &:readlines)
  abort "missing backend" unless lines.size == pids.size
  lines.map do |line|
    cpu, rss = line.split
    seconds = cpu.split(":").reduce(0) { |sum, part| sum * 60 + Float(part) }
    [(seconds * 1000).round, Integer(rss) * 1024]
  end.transpose.map(&:sum)
end

def verify(posts, writers)
  errors = [0, 0]
  posts.each_with_index do |post, index|
    labels = (0...writers).select { |i| i % posts.size == index }
    events = post.audits.order(:version).map { |row| [row.version, row.audited_changes] }
    snapshots = verify_snapshots(post, labels.size * 20)
    expected = labels.flat_map { |i| Array.new(20) { |round| "#{round}-#{i}" } }
    abort "wrong audit versions" unless events.map(&:first) == (1..expected.size + 1).to_a
    pairs = events.drop(1).map { |_, changes| changes.fetch("title") }
    abort "lost assignment" unless pairs.map(&:last).sort == expected.sort
    verify_chain(post, events.first.last.fetch("title"), pairs, snapshots, errors)
  end
  errors
end

def verify_snapshots(post, count)
  versions = post.revisions.order(:version)
  if SKIP_SNAPSHOTS
    abort "unexpected snapshot" if versions.exists?
    return
  end
  rows = versions.pluck(:version, :title, :body)
  abort "wrong revision versions" unless rows.map(&:first) == (1..count).to_a
  abort "wrong revision body" unless rows.all? { |row| row.last == BODY }
  rows
end

def verify_chain(post, previous, pairs, snapshots, errors)
  pairs.each_with_index do |(old, value), i|
    errors[0] += 1 unless old == previous
    errors[1] += 1 if snapshots && snapshots[i][1] != previous
    previous = value
  end
  abort "wrong final value" unless post.reload.title == previous && post.body == BODY
end

def writer(inbox, replies)
  # The test needs distinct concurrent sessions, each with a dedicated connection.
  Thread.new do # rubocop:disable ThreadSafety/NewThread
    Post.connection_pool.with_connection do |connection|
      Post.create!(title: "warm", body: BODY).update!(title: "ready")
      replies << connection.raw_connection.backend_pid
      while (job = inbox.pop)
        post, title = job
        Thread.current[:timings] = timing = [milliseconds]
        post.update!(title: title)
        Thread.current[:timings] = nil
        start, requested, acquired, commit = timing
        replies << [acquired - requested, commit - acquired, milliseconds - start]
      end
    end
  rescue => error
    replies << error
  end
end

def receive(replies)
  result = replies.pop
  raise result if result.is_a?(Exception)
  result
end

# Optional Active Record 8.1 probe. Count field bytes before type conversion.
def result_bytes(result)
  result.ntuples.times.sum { |row| result.nfields.times.sum { |column| result.getlength(row, column) } }
end

def monitor_transfer(connection, totals)
  connection.raw_connection.exec("SELECT 'abc', NULL UNION ALL SELECT 'd', 'ef'") do |result|
    abort "incorrect payload size" unless result_bytes(result) == 6
  end
  totals.push(0, 0)
  trace = TracePoint.new(:return) do |event|
    next unless Thread.current[:timings]

    result = event.return_value
    totals[0] += result.ntuples
    totals[1] += result_bytes(result)
  end
  trace.enable(target: connection.method(:perform_query))
  trace
end

def monitor_reads
  reads = 0
  listener = lambda do |_, start, finish, _, data|
    timing = Thread.current[:timings]
    next unless timing

    sleep(DELAY_MS / 1000) if DELAY_MS.positive? && !data[:cached]
    sql = data.fetch(:sql)
    reads += 1 if sql.start_with?("SELECT")
    timing.push(start * 1000, finish * 1000) if sql.include?("FOR NO KEY UPDATE") && timing.one?
    timing << start * 1000 if sql == "COMMIT"
  end
  token = ActiveSupport::Notifications.monotonic_subscribe("sql.active_record", listener)
  [token, -> { reads }]
end

def workload(connection, posts, inboxes, replies, pids, observe)
  writers = inboxes.size
  waits = []
  stages = []
  20.times do |round|
    copies = Array.new(writers) { |i| Post.find(posts[i % posts.size].id) }
    inboxes.each_with_index { |inbox, i| inbox << [copies[i], "#{round}-#{i}"] }
    if observe
      sleep 0.001
      waits.concat(connection.select_values(<<~SQL))
        SELECT EXTRACT(epoch FROM clock_timestamp() - waitstart) * 1000 FROM pg_locks
        WHERE NOT granted AND waitstart IS NOT NULL AND pid IN (#{pids.join(",")})
      SQL
    end
    writers.times { stages << receive(replies) }
  end
  [stages, waits]
end

def measure(pids)
  server_cpu, rss = backend_sample(pids)
  GC.start
  objects = GC.stat(:total_allocated_objects)
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID)
  wall = milliseconds
  stages, waits = yield
  wall = milliseconds - wall
  cpu = milliseconds(Process::CLOCK_PROCESS_CPUTIME_ID) - cpu
  objects = GC.stat(:total_allocated_objects) - objects
  finish_cpu, finish_rss = backend_sample(pids)
  [objects, cpu.round(3), wall.round(3), *percentiles(stages), finish_cpu - server_cpu, rss, finish_rss, waits]
end

def verify_transfer(transfer, writers)
  abort "missing query results" if transfer.first < writers * 20
  abort "oversized audit-only result" if SKIP_SNAPSHOTS && transfer.last > writers * 20 * 64
end

def run(connection, posts, writers, observe)
  replies = Queue.new
  inboxes = Array.new(writers) { Queue.new }
  threads = inboxes.map { |inbox| writer(inbox, replies) }
  pids = Array.new(writers) { receive(replies) }
  transfer = []
  trace = monitor_transfer(connection, transfer) if ARGV.include?("--transfer")
  token, reads = monitor_reads
  *sample, waits = measure(pids) { workload(connection, posts, inboxes, replies, pids, observe) }
  bytes = connection.select_value("SELECT sum(pg_total_relation_size(oid)) FROM pg_class WHERE relnamespace = current_schema()::regnamespace AND relkind = 'r'")
  errors = verify(posts, writers)
  verify_transfer(transfer, writers) if trace
  puts JSON.generate([writers, posts.size, *errors, reads.call, *sample, bytes.to_i, waits.size, waits.max&.to_f&.round(3), *transfer])
  abort "discontinuous history" unless errors.sum.zero? || ARGV.include?("--diagnose")
ensure
  trace&.disable
  ActiveSupport::Notifications.unsubscribe(token) if token
  inboxes.each(&:close)
  threads&.each(&:join)
end

if ARGV.first == "--self-test"
  sample = percentiles((1..20).map { |i| [21 - i, i + 100, i + 200] })
  abort "incorrect stage p95" unless sample == [19, 119, 219]
  puts JSON.generate(sample)
  exit
end

writers = Integer(ARGV.fetch(0))
abort "expected 1 to 8 writers" unless (1..8).cover?(writers)
abort "set a local PGHOST socket and TEST_DB_NAME" unless ENV["PGHOST"]&.start_with?("/") && ENV["TEST_DB_NAME"].to_s.present? && !ENV["DATABASE_URL"]
schema = "av_writers_#{SecureRandom.hex(6)}"
ActiveRecord::Base.establish_connection(DatabaseHelper.postgresql_connection_config.merge(pool: writers + 1, schema_search_path: schema))
DatabaseHelper.assert_polyrun_database!
connection = Post.connection
connection.execute("CREATE SCHEMA #{schema}")
begin
  ActiveRecord::Schema.verbose = false
  DatabaseHelper.define_schema
  Post.has_revisions(as: PostRevision, if: ->(_) { false }) if SKIP_SNAPSHOTS
  posts = Array.new(ARGV.include?("--independent") ? writers : 1) { Post.create!(title: "initial", body: BODY) }
  Timeout.timeout(60) { run(connection, posts, writers, ARGV.include?("--observe")) }
ensure
  connection.execute("DROP SCHEMA #{schema} CASCADE")
end
