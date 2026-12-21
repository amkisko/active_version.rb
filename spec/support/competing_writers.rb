require "timeout"

module CompetingWriters
  def competing_write
    Thread.new do
      PostAudit.connection_pool.with_connection { |connection| yield connection }
    end
  end

  def wait_for_lock(waiters: [], &write)
    ready = Queue.new
    worker = competing_write do |connection|
      ready << connection.raw_connection.backend_pid
      write.call
    end
    Timeout.timeout(5) do
      pid = ready.pop
      # A later waiter may be queued behind the previous waiter.
      blockers = [PostAudit.connection.raw_connection.backend_pid, *waiters]
      until PostAudit.connection.select_value("SELECT ARRAY[#{blockers.join(",")}] && pg_blocking_pids(#{pid})")
        worker.value unless worker.alive?
        sleep 0.01
      end
      waiters << pid
    end
    worker
  end
end
