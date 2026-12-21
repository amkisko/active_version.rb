# frozen_string_literal: true

require "json"

# Two histories start at versions 1 and 0. Each step takes one source lock,
# reads the maxima, stages the writer's rows, or ends the transaction.
class AuditSchedules
  WRITES = [[0, 1, 0], [1, 0], [0]].freeze
  START = [1, 0].freeze

  def initialize(count, mode, rollback)
    @writers = WRITES.take(count)
    @rollback = rollback
    @commands = @writers.map do |keys|
      locks = (mode == :unlocked) ? [] : keys.uniq
      locks.sort! if mode == :ordered
      [*locks, :read, :stage, :finish]
    end
    @seen = {}
    @outcomes = Hash.new(0)
    @witnesses = {}
  end

  def run
    empty = Array.new(@writers.size)
    visit(Array.new(@writers.size, 0), empty, empty, [], [])
    {states: @seen.size, outcomes: @outcomes, witnesses: @witnesses}
  end

  private

  def available?(key, positions)
    return true unless key.is_a?(Integer)

    @commands.each_with_index.none? do |steps, index|
      positions[index] < steps.length && steps.take(positions[index]).include?(key)
    end
  end

  def allocate(keys, maxima)
    next_numbers = maxima.dup
    keys.map { |key| [key, next_numbers[key] += 1] }
  end

  def contiguous?(rows)
    rows.group_by(&:first).all? do |key, events|
      events.map(&:last) == (1..events.size).map { |offset| START[key] + offset }
    end
  end

  def terminal(outcome, trace)
    @outcomes[outcome] += 1
    @witnesses[outcome] ||= trace unless outcome == :complete
  end

  def visit(positions, reads, pending, commits, trace)
    state = [positions, reads, pending, commits]
    return if @seen.key?(state)

    @seen[state] = true
    moves = @commands.each_index.select do |index|
      command = @commands[index][positions[index]]
      command && available?(command, positions)
    end
    if moves.empty?
      return terminal(:deadlock, trace) unless positions == @commands.map(&:length)

      survivors = @writers.each_index.select { |index| @rollback[index].zero? }
      return terminal((commits.sort == survivors) ? :complete : :wrong_writers, trace)
    end

    moves.each do |index|
      next_positions = positions.dup
      command = @commands[index][positions[index]]
      next_positions[index] += 1
      next_reads, next_pending, next_commits = reads.dup, pending.dup, commits.dup
      path = [*trace, [index, command]]
      case command
      when :read
        next_reads[index] = START.each_index.map do |key|
          START[key] + commits.sum { |writer| @writers[writer].count(key) }
        end
      when :stage
        next_pending[index] = allocate(@writers[index], reads[index])
      when :finish
        unless @rollback[index] == 1
          next_commits << index
          # Compare the committed effects with a serial run, independently of reads.
          actual = next_commits.flat_map { |writer| pending[writer] }
          keys = next_commits.flat_map { |writer| @writers[writer] }
          if actual.map(&:first) != keys || !contiguous?(actual)
            terminal(:collision, path)
            next
          end
        end
        next_reads[index] = nil
        next_pending[index] = nil if @rollback[index] == 1
      end
      visit(next_positions, next_reads, next_pending, next_commits, path)
    end
  end
end

[2, 3].each do |count|
  [:ordered, :unordered, :unlocked].each do |mode|
    runs = Array.new(2**count) { |mask| AuditSchedules.new(count, mode, mask).run }
    outcomes = runs.flat_map { |run| run[:outcomes].keys }.uniq.sort
    expected = {ordered: [:complete], unordered: [:complete, :deadlock], unlocked: [:collision, :complete]}
    abort "unexpected results for #{mode}" unless outcomes == expected.fetch(mode) && runs.all? { |run| run[:outcomes][:complete].positive? }
    puts JSON.generate(writers: count, mode: mode, masks: runs.size, states: runs.sum { |run| run[:states] },
      outcomes: outcomes, witness: runs.first[:witnesses])
  end
end
