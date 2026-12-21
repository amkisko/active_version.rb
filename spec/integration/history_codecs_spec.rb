require "spec_helper"

RSpec.describe "History column codecs", type: :integration do
  before(:all) do
    DatabaseHelper.setup
    connection = Post.connection
    [:codec_posts, :codec_post_audits, :codec_post_revisions].each do |name|
      connection.create_table name do |table|
        table.text :items
        table.text :label
        table.integer :stage
        table.date :starts_on
        table.json :details
        table.string :tags, array: true if DatabaseHelper.postgres_adapter?
        if name == :codec_post_audits
          table.references :auditable, polymorphic: true
          table.string :action
          table.integer :version
        elsif name == :codec_post_revisions
          table.references :codec_post
          table.integer :version
          table.index [:codec_post_id, :version], unique: true
        end
        table.timestamps
      end
    end
  end

  after(:all) do
    [:codec_post_revisions, :codec_post_audits, :codec_posts].each do |name|
      Post.connection.drop_table(name, if_exists: true)
    end
    DatabaseHelper.teardown
  end

  before do
    reset_active_version_context
    key = ActiveRecord::Encryption::Key.new(SecureRandom.random_bytes(32))
    provider = ActiveRecord::Encryption::KeyProvider.new(key)
    %w[CodecPost CodecPostAudit CodecPostRevision].each do |name|
      model = stub_const(name, Class.new(ApplicationRecord))
      model.serialize :items, coder: JSON
      model.enum :stage, {open: 2, closed: 5}, prefix: true
      model.encrypts :label, key_provider: provider unless name == "CodecPost"
      model.delete_all
    end
    CodecPostAudit.include(ActiveVersion::Audits::AuditRecord)
    CodecPostRevision.include(ActiveVersion::Revisions::RevisionRecord)
    CodecPost.include(ActiveVersion::Revisions::HasRevisions)
    CodecPost.include(ActiveVersion::Audits::HasAudits)
    CodecPost.has_audits(as: CodecPostAudit)
    CodecPost.has_revisions(as: CodecPostRevision)
  end

  def fields(items)
    attrs = {items: items, label: "private sample", stage: "open", starts_on: Date.new(2024, 2, 29),
             details: {"a" => [false, nil, "O'Brien"]}}
    attrs[:tags] = ["a,b", "quoted\"tag", "NULL"] if DatabaseHelper.postgres_adapter?
    attrs.stringify_keys
  end

  def check_row(destination, expected)
    connection = destination.connection
    label = connection.select_value("SELECT label FROM #{connection.quote_table_name(destination.table_name)} ORDER BY id DESC LIMIT 1")
    expect(label).not_to include(expected.fetch("label"))
    expect(destination.last.attributes.slice(*expected.keys)).to eq(expected)
  end

  [:callback, :single, :combined, :separate, :captured].each do |path|
    it "preserves typed revision fields and destination encryption via #{path}" do
      expected = fields(["first", {"last" => true}])
      post = CodecPost.create!(expected)
      case path
      when :callback then post.create_snapshot!
      when :single then CodecPostRevision.connection.execute(post.revision_sql)
      when :captured then CodecPostRevision.batch_insert { post.update!(items: []) }
      else CodecPostRevision.batch_insert([post], force: true, combine: path == :combined)
      end
      check_row(CodecPostRevision, expected)
      post.switch_to!(1)
      expect(post.reload.attributes.slice(*expected.keys)).to eq(expected)
    end

    it "preserves mirror values and destination encryption via #{path}" do
      expected = fields([])
      post = CodecPost.new(expected.merge("id" => 40))
      case path
      when :callback then post.save!
      when :single then CodecPostAudit.connection.execute(post.audit_sql)
      when :captured then CodecPostAudit.batch_insert { post.save! }
      else CodecPostAudit.batch_insert([post], combine: path == :combined)
      end
      check_row(CodecPostAudit, expected)
    end
  end

  it "protects a text-only batch on both destinations" do
    post = CodecPost.create!(label: "initial")
    post.label = "sensitive label"
    [CodecPostAudit, CodecPostRevision].each do |destination|
      destination.batch_insert([post])
      check_row(destination, "label" => post.label)
    end
  end

  it "keeps captured collections at their write-time values" do
    post = CodecPost.create!(items: ["old"])
    CodecPostRevision.batch_insert do
      CodecPostAudit.batch_insert do
        post.update!(items: ["saved", ["inner"]])
        post.create_snapshot!
        post.items.last << "pending"
      end
    end
    expected = ["saved", ["inner"]]
    expect(post.reload.items).to eq(expected)
    expect(CodecPostAudit.last.items).to eq(expected)
    expect(CodecPostRevision.last.items).to eq(expected)
  end

  it "matches source values across nulls, scalars and nested JSON in one combined batch" do
    values = [nil, false, 0, "null", "O'Brien", [], [1, 2], {}, {"items" => [nil, false]}]
    posts = values.product(values).map do |items, details|
      CodecPost.create!(items: items, details: details)
    end
    expected = CodecPost.order(:id).map { |post| [post.items, post.details] }
    CodecPostAudit.batch_insert(posts, force: true)
    CodecPostRevision.batch_insert(posts, force: true)
    audits = CodecPostAudit.where(version: 2).order(:auditable_id)
    expect(audits.map { |row| [row.items, row.details] }).to eq(expected)
    expect(CodecPostRevision.order(:codec_post_id).map { |row| [row.items, row.details] }).to eq(expected)
  end

  it "distinguishes stored arrays from update pairs at every lifecycle event" do
    [[], [nil], %w[a b], ["a", %w[b c], false]].each do |items|
      post = CodecPost.create!(items: items)
      post.update!(items: ["next", items])
      post.destroy!
      rows = CodecPostAudit.where(auditable_id: post.id).order(:version)
      expect(rows.map(&:items)).to eq([items, ["next", items], ["next", items]])
    end
  end
end
