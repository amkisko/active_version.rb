require "spec_helper"
require "tmpdir"

RSpec.describe "Generated PostgreSQL history", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    skip "PostgreSQL required" unless DatabaseHelper.postgres_adapter?
    require "generators/active_version/triggers/triggers_generator"
    cleanup_test_data
    reset_active_version_context
  end

  def generated_migration(type)
    Dir.mktmpdir do |root|
      ActiveVersion::Generators::TriggersGenerator.start(["Post", "--type=#{type}", "--quiet"], destination_root: root)
      file = Dir[File.join(root, "db/migrate/*.rb")].fetch(0)
      namespace = Module.new
      namespace.module_eval(File.read(file), file)
      namespace.const_get("Add#{type.capitalize}TriggerToPosts").new
    end
  end

  def apply_updates(post)
    post.update!(title: nil)
    post.update!(title: "B", body: "next")
    post.update!(title: "B")
  end

  [:audit, :revision].each do |type|
    it "migrates #{type} up and down and matches Ruby history on shared fields" do
      Post.transaction(requires_new: true) do
        ruby_post = Post.create!(title: "A", body: "initial")
        apply_updates(ruby_post)
        migration = generated_migration(type)
        migration.up
        Post.without_auditing do
          Post.without_revisions do
            triggered = Post.create!(title: "A", body: "initial")
            apply_updates(triggered)
            if type == :audit
              expect(events(triggered)).to eq(events(ruby_post))
            else
              expect(snapshots(triggered)).to eq(snapshots(ruby_post))
            end
            history = (type == :audit) ? triggered.audits : triggered.revisions
            count = history.count
            migration.down
            triggered.update!(title: "after")
            expect(history.count).to eq(count)
          end
        end
        raise ActiveRecord::Rollback
      end
    end
  end

  def events(post)
    post.audits.order(:version).map { |row| [row.version, row.action, row.audited_changes.slice("title", "body")] }
  end

  def snapshots(post)
    post.revisions.order(:version).pluck(:version, :title, :body)
  end
end
