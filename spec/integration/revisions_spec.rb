require "spec_helper"
require "support/database"
require "support/models"
require "support/integration_helpers"

RSpec.describe "ActiveVersion Revisions Integration", type: :integration do
  before(:all) do
    DatabaseHelper.setup
  end

  after(:all) do
    DatabaseHelper.teardown
  end

  before do
    cleanup_test_data
    reset_active_version_context
  end

  describe "basic revision functionality" do
    it "creates a revision on update" do
      post = Post.create!(title: "v1", body: "First version")
      expect(post.revisions.count).to eq(0)
      expect(post.current_version).to eq(0)

      post.title = "v2"
      post.body = "Second version"
      post.save!
      expect(post.revisions.count).to eq(1)
      expect(post.current_version).to eq(1)

      revision = post.revisions.first
      expect(revision.version).to eq(1)
      expect(revision.title).to eq("v1") # Old value
    end

    it "retrieves revision at specific version" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      revision = post.revision(version: 1)
      expect(revision).to be_present
      expect(revision.title).to eq("v1")

      revision = post.revision(version: 2)
      expect(revision).to be_present
      expect(revision.title).to eq("v2")
    end

    it "creates snapshot manually" do
      post = Post.create!(title: "v1", body: "First")
      post.title = "v2"
      post.body = "Second"
      post.save!

      snapshot = post.create_snapshot!
      expect(snapshot.version).to eq(2)
      expect(snapshot.title).to eq("v2")
      expect(post.current_version).to eq(2)
    end

    it "reverts to specific version" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      result = post.revert_to(version: 1)
      expect(result).to be true
      expect(post.title).to eq("v1")
      expect(post.revisions.count).to eq(3) # Original + revert creates new revision
    end

    it "enumerates versions as revision instances" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      versions = post.versions.to_a
      expect(versions.length).to eq(2) # v1 and v2 (not including current)
      expect(versions.first).to be_a(Post)
      expect(versions.first.title).to eq("v1")
      expect(versions.last.title).to eq("v2")
    end

    it "supports include_self option" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!

      versions = post.versions(include_self: true).to_a
      expect(versions.length).to eq(2) # v1 and current
      expect(versions.last.title).to eq("v2") # Current version
    end

    it "supports reverse order" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      versions = post.versions(reverse: true).to_a
      expect(versions.first.title).to eq("v2")
      expect(versions.last.title).to eq("v1")
    end
  end

  describe "revision scopes" do
    it "finds latest revision" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      latest = post.revisions.latest.first
      expect(latest.version).to eq(2)
      expect(latest.title).to eq("v2")
    end

    it "finds revision at specific version" do
      post = Post.create!(title: "v1")
      post.title = "v2"
      post.save!
      post.title = "v3"
      post.save!

      revision = post.revisions.at_version(1).first
      expect(revision).to be_present
      expect(revision.title).to eq("v1")
    end
  end

  describe "revision branch history" do
    def source_with_history
      post = Post.create!(title: "A")
      %w[B C].each { |title| post.update!(title: title) }
      post
    end

    def check_branch(post, live, pointer, snapshots)
      expect(post.reload.title).to eq(live)
      expect(post.current_version).to eq(pointer)
      expect(post.revisions.order(:version).pluck(:version, :title)).to eq(
        snapshots.each_with_index.map { |title, index| [index + 1, title] }
      )
    end

    it "appends at the tip and keeps the previous branch through the next edit" do
      post = source_with_history
      post.undo!(append: true)
      check_branch(post, "B", 4, %w[A B C B])
      post.update!(title: "D")
      expect(post.revisions.order(:version).pluck(:title)).to eq(%w[A B C B])
      expect(post.redo!).to be(false)
    end

    it "appends above the redo branch even after a previous undo" do
      post = source_with_history
      post.undo!
      post.undo!(append: true)
      check_branch(post, "A", 4, %w[A B C A])
    end

    it "keeps the cursor local to the object and drops only the redo branch on edit" do
      post = source_with_history
      post.undo!
      check_branch(post, "B", 2, %w[A B C])
      expect(Post.find(post.id).current_version).to eq(3)
      post.update!(title: "D")
      check_branch(post, "D", 2, %w[A B])
      expect(post.redo!).to be(false)
    end

    it "restores the original cursor when a sequence of moves rolls back" do
      post = source_with_history
      Post.transaction do
        2.times { post.undo! }
        raise ActiveRecord::Rollback
      end
      check_branch(post, "C", 2, %w[A B])
      expect(post.undo!).to be(true)
      check_branch(post, "B", 2, %w[A B C])
    end

    it "leaves no extra snapshots when restoring the source fails" do
      post = source_with_history
      post.singleton_class.validate { errors.add(:title, "cannot restore") if title == "B" }
      expect { post.undo!(append: true) }.to raise_error(ActiveRecord::RecordInvalid)
      check_branch(post, "C", 2, %w[A B])
    end

    it "refuses undo when a suppressed write error prevents the redo snapshot" do
      post = source_with_history
      original = ActiveVersion.config.revision_error_behavior
      ActiveVersion.config.revision_error_behavior = :silent
      allow(post.revisions).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(PostRevision.new))
      expect(post.undo!).to be(false)
      check_branch(post, "C", 2, %w[A B])
    ensure
      ActiveVersion.config.revision_error_behavior = original
    end

    it "keeps redo available when the source is saved without changes" do
      post = source_with_history
      post.undo!
      post.update!(title: "B")
      expect(post.redo!).to be(true)
      check_branch(post, "C", 3, %w[A B C])
    end

    it "restores redo after an edit rolls back to a savepoint" do
      post = source_with_history
      Post.transaction do
        post.undo!
        Post.transaction(requires_new: true) do
          post.update!(title: "D")
          raise ActiveRecord::Rollback
        end
        check_branch(post, "B", 2, %w[A B C])
        expect(post.redo!).to be(true)
      end
      check_branch(post, "C", 3, %w[A B C])
    end
  end

  describe "complex undo/redo lifecycle flow" do
    it "handles create/update/undo/redo/destroy sequence deterministically" do
      post = Post.create!(title: "v1")
      post.update!(title: "v2")
      post.update!(title: "v3")

      expect(post.undo!).to be true
      expect(post.title).to eq("v2")

      expect(post.undo!).to be true
      expect(post.title).to eq("v1")

      post.update!(title: "v4")
      expect(post.undo!).to be true
      expect(post.title).to eq("v1")

      expect(post.undo!).to be false
      expect(post.title).to eq("v1")

      expect(post.redo!).to be true
      expect(post.title).to eq("v4")

      post.update!(title: "v5")
      post.destroy!

      expect(post.undo!).to be false
    end
  end

  describe "unique version collision" do
    it "creates the next revision when undo leaves a taken version inside a transaction" do
      post = Post.create!(title: "v1", body: "First")
      post.update!(title: "v2")
      post.update!(title: "v3")
      post.undo!

      snapshot = Post.transaction { post.create_snapshot! }

      expect(snapshot.version).to eq(4)
      expect(PostRevision.where(post_id: post.id).order(:version).pluck(:version)).to eq([1, 2, 3, 4])
    end

    it "creates the next revision when a unique index collision happens inside a transaction" do
      uniqueness_validators = []
      skip "PostgreSQL required" unless ActiveRecord::Base.connection.adapter_name == "PostgreSQL"

      uniqueness_validators = PostRevision.validators_on(:version).select { |validator| validator.kind == :uniqueness }
      uniqueness_validators.each { |validator| PostRevision.skip_callback(:validate, :before, validator) }

      post = Post.create!(title: "v1", body: "First")
      post.update!(title: "v2")
      planted_version = 2

      snapshot = ActiveRecord::Base.connection.cache do
        expect(post.current_version).to eq(1)

        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            PostRevision.insert!(
              {
                "post_id" => post.id,
                "version" => planted_version,
                "title" => "planted",
                "created_at" => Time.current,
                "updated_at" => Time.current
              }
            )
          end
        end.join

        Post.transaction { post.create_snapshot! }
      end

      expect(snapshot.version).to eq(3)
      expect(PostRevision.where(post_id: post.id).order(:version).pluck(:version)).to include(1, planted_version, 3)
    ensure
      uniqueness_validators&.each { |validator| PostRevision.set_callback(:validate, :before, validator) }
    end
  end
end
