# frozen_string_literal: true

module RevisionTrace
  module_function

  # Expected history consists only of values. Cursor positions are one-based.
  def step(state, command, title)
    live, cursor, snapshots = state
    case command
    when :write
      return state if live == title

      [title, nil, cursor ? snapshots.take(cursor) : [*snapshots, live]]
    when :undo, :append
      return state if snapshots.empty? || cursor == 1

      tip = cursor ? snapshots : [*snapshots, live]
      previous = (cursor || tip.length) - 1
      restored = tip.fetch(previous - 1)
      return [restored, previous, tip] if command == :undo

      [restored, tip.length + 1, [*tip, restored]]
    when :redo
      return state unless cursor && cursor < snapshots.length

      [snapshots.fetch(cursor), cursor + 1, snapshots]
    else
      state
    end
  end

  def execute(post, command, title)
    case command
    when :write then post.update!(title: title)
    when :unchanged then post.update!(title: post.title)
    when :undo then post.undo!
    when :append then post.undo!(append: true)
    when :redo then post.redo!
    when :reload then post.reload
    when :rollback
      Post.transaction(requires_new: true) do
        post.undo!
        post.update!(title: title)
        raise ActiveRecord::Rollback
      end
      post.reload
    end
  end

  def observe(post)
    [Post.where(id: post.id).pick(:title), post.current_version, post.revisions.order(:version).pluck(:title)]
  end
end
