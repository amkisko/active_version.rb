require "spec_helper"

RSpec.describe "Revision command traces", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  include RevisionTrace

  def mismatch(commands)
    failure = nil
    Post.transaction(requires_new: true) do
      post = Post.create!(title: "initial")
      state = ["initial", nil, []]
      commands.each_with_index do |command, index|
        title = "edit #{index}"
        state = step(state, command, title)
        execute(post, command, title)
        live, cursor, snapshots = state
        expected = [live, cursor || snapshots.size, snapshots]
        actual = observe(post)
        next if actual == expected

        failure = [commands.take(index + 1), expected, actual]
        break
      end
      raise ActiveRecord::Rollback
    end
    failure
  end

  # Keep deleting one command until every deletion makes the trace pass.
  def shrink(failure)
    loop do
      commands = failure.first
      smaller = commands.each_index.lazy.map { |i| mismatch(commands.dup.tap { |trace| trace.delete_at(i) }) }.find(&:itself)
      return failure unless smaller

      failure = smaller
    end
  end

  Integer(ENV.fetch("HISTORY_SEED", "1729")).step(by: 1).take(8).each do |seed|
    it "matches the branch after every step with seed #{seed}" do
      random = Random.new(seed)
      actions = [:write, :write, :unchanged, :undo, :redo, :append, :reload, :rollback]
      trace = [:write, :write, :undo] + Array.new(17) { actions.sample(random: random) }
      failure = mismatch(trace)
      expect(failure && shrink(failure)).to be_nil
    end
  end

  if ENV["HISTORY_TRIPLES"] == "1"
    it "replays every contiguous triple of revision commands" do
      previous = Post.partial_updates
      actions = [:write, :unchanged, :undo, :redo, :append, :reload, :rollback]
      triples = actions.repeated_permutation(3).to_a
      # An Euler circuit on pairs spells a de Bruijn word. Overlap chunks
      # by two commands so no edge disappears at a record boundary.
      edges = triples.group_by { |word| word.take(2) }
      stack = [[:write, :write]]
      path = []
      until stack.empty?
        edge = edges.fetch(stack.last).pop
        edge ? stack << edge.drop(1) : path << stack.pop
      end
      word = path.reverse.map(&:first) + [path.first.last]
      chunks = (0...triples.size).step(15).map { |i| word.slice(i, 17) }
      expect(chunks.flat_map { |trace| trace.each_cons(3).to_a }.sort).to eq(triples.sort)
      [true, false].each do |partial|
        Post.partial_updates = partial
        chunks.each do |trace|
          failure = mismatch([:write, :write, :undo, *trace])
          expect(failure).to be_nil, -> { "partial_updates=#{partial}: #{shrink(failure).inspect}" }
        end
      end
    ensure
      Post.partial_updates = previous
    end
  end
end
