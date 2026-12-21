require "spec_helper"
require "support/database"
require "support/models"
require "support/integration_helpers"

RSpec.describe "ActiveVersion AuditCombiner Integration", type: :integration do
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

  describe "combine_audits_if_needed" do
    it "does not combine audits when under max_audits limit" do
      # Create a model with max_audits set to 10
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: 10, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      5.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should have 6 audits (1 create + 5 updates)
      expect(post.audits.count).to eq(6)
      expect(post.audits.pluck(:version)).to eq([1, 2, 3, 4, 5, 6])
    end

    it "combines audits when exceeding max_audits limit" do
      # Create a model with max_audits set to 3
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: 3, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      5.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should have combined oldest audits, keeping only 3 most recent
      # 1 create + 5 updates = versions 1..6; keep 3 most recent = 4, 5, 6
      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(3)

      versions = active_audits.map(&:version)
      expect(versions).to eq([4, 5, 6])
    end

    [nil, "draft"].each do |status|
      it "preserves untouched fields including #{status.inspect} after combining" do
        post = Post.create!(title: "A", body: "old", status: status)
        Post.with_audited_options(max_audits: 1) { post.update!(title: "B") }
        expect(post.audit_revision(version: 2)).to have_attributes(title: "B", body: "old", status: status)
      end
    end

    it "preserves each retained state and the latest context per key across repeated merges" do
      post = ActiveVersion.with_context({origin: "create"}) { Post.create!(title: "A", status: "draft") }
      Post.with_audited_options(max_audits: 2) do
        %w[B C D].each do |title|
          post.audit_context = {step: title}
          post.update!(title: title, status: nil)
        end
      end
      expect(post.active_audits.map(&:version).sort).to eq([3, 4])
      expect(post.audit_revision(version: 3)).to have_attributes(title: "C", status: nil)
      expect(post.audit_revision(version: 4)).to have_attributes(title: "D", status: nil)
      expect(post.audits.find_by!(version: 3).audited_context).to eq("origin" => "create", "step" => "C")
    end

    it "distinguishes scalar and array snapshots from update pairs" do
      post = Post.without_auditing { Post.create!(title: "A") }
      PostAudit.create!(auditable_type: "Post", auditable_id: post.id, action: "create", version: 1,
        audited_changes: {"body" => %w[left right], "status" => false, "title" => "A"})
      Post.with_audited_options(max_audits: 1) { post.update!(title: "B") }
      retained = post.audits.find_by!(version: 2)
      expect(retained.new_attributes).to eq("body" => %w[left right], "status" => false, "title" => "B")
      expect(retained.old_attributes).to include("body" => nil, "status" => nil)
    end

    it "reads scalar fields already present in legacy combined updates" do
      post = Post.create!(title: "A")
      row = PostAudit.create!(auditable_type: "Post", auditable_id: post.id, action: "update", version: 2,
        audited_changes: {"body" => "long", "status" => false, "title" => ["A", "B"]})
      expect(row.reload.new_attributes).to eq("body" => "long", "status" => false, "title" => "B")
      expect(row.old_attributes).to eq("body" => nil, "status" => nil, "title" => "A")
    end

    it "leaves unreadable history intact when enforcing retention" do
      post = Post.create!(title: "A")
      post.audits.update_all(audited_changes: "{invalid")
      Post.with_audited_options(max_audits: 1) { post.update!(title: "B") }
      expect(post.audits.ascending.map(&:audited_changes)).to eq(["{invalid", {"title" => ["A", "B"]}])
    end

    it "applies current exclusions and redaction to fields carried forward" do
      post = Post.create!(title: "A", body: "old", status: "secret")
      Post.with_audited_options(max_audits: 1, except: :body, redacted: :status) { post.update!(title: "B") }
      retained = post.audits.last.new_attributes
      expect(retained.keys).to contain_exactly("title", "status")
      expect(retained["status"]).to eq("[REDACTED]")
    end

    it "selects the merge prefix with one history read in addition to version allocation" do
      post = Post.create!(title: "A")
      post.update!(title: "B")
      reads = 0
      listener = lambda do |*args|
        sql = args.last.fetch(:sql)
        reads += 1 if sql.start_with?("SELECT") && sql.include?(PostAudit.table_name)
      end
      Post.with_audited_options(max_audits: 1) do
        ActiveSupport::Notifications.subscribed(listener, "sql.active_record") { post.update!(title: "C") }
      end
      expect(reads).to be <= 2
      expect(post.active_audits.map(&:version)).to eq([3])
    end

    it "respects max_audits from configuration" do
      original_max = ActiveVersion.config.max_audits
      ActiveVersion.config.max_audits = 2

      post = Post.create!(title: "v1")
      4.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should have combined to keep only 2 most recent (1 create + 4 updates = 1..5; keep 4, 5)
      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(2)
      versions = active_audits.map(&:version)
      expect(versions).to eq([4, 5])

      ActiveVersion.config.max_audits = original_max
    end

    it "evaluates max_audits from proc" do
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: -> { 3 }, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      5.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should keep 3 most recent (1 create + 5 updates = 1..6; keep 4, 5, 6)
      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(3)
      versions = active_audits.map(&:version)
      expect(versions).to eq([4, 5, 6])
    end

    it "evaluates max_audits from symbol method" do
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: :calculate_max_audits, class_name: "Post"

        def self.calculate_max_audits
          2
        end
      end

      post = post_class.create!(title: "v1")
      4.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should keep 2 most recent (1 create + 4 updates = 1..5; keep 4, 5)
      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(2)
      versions = active_audits.map(&:version)
      expect(versions).to eq([4, 5])
    end

    it "handles zero max_audits (no combining)" do
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: 0, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      3.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should not combine (max_audits is 0 or negative)
      expect(post.audits.count).to eq(4)
    end

    it "preserves most recent audits when combining" do
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: 3, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      7.times { |i|
        post.title = "v#{i + 2}"
        post.save!
      }

      # Should keep versions 6, 7, 8 (most recent 3)
      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(3)
      versions = active_audits.map(&:version)
      expect(versions).to eq([6, 7, 8])

      # Verify the kept audits have correct data
      active_audits.each do |audit|
        expect(audit.action).to be_present
        expect(audit.version).to be >= 6
      end
    end

    it "keeps active audit count at max_audits after many updates" do
      post_class = Class.new(Post) do
        has_audits as: PostAudit, max_audits: 3, class_name: "Post"
      end

      post = post_class.create!(title: "v1")
      20.times { |index|
        post.title = "v#{index + 2}"
        post.save!
      }

      active_audits = post.active_audits.sort_by(&:version)
      expect(active_audits.length).to eq(3)
      expect(active_audits.map(&:version)).to eq([19, 20, 21])
    end
  end
end
