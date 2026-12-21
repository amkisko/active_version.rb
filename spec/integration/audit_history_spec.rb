require "spec_helper"

RSpec.describe "Audit history laws", type: :integration do
  before(:all) { DatabaseHelper.setup }
  after(:all) { DatabaseHelper.teardown }

  before do
    cleanup_test_data
    reset_active_version_context
  end

  # The oracle knows only the input commands, not the audit representation.
  def check_trace(mode, titles)
    post = Post.create!(title: "A", body: "old", status: "draft")
    writes = lambda do
      post.update!(title: titles.first)
      case mode
      when :nested
        PostAudit.batch_insert { post.update!(title: titles.last) }
      when :rollback
        Post.transaction(requires_new: true) do
          PostAudit.batch_insert { post.update!(title: titles.last) }
          raise ActiveRecord::Rollback
        end
      else
        post.update!(title: titles.last)
      end
    end
    (mode == :normal) ? writes.call : PostAudit.batch_insert { writes.call }
    check_history(post, mode, titles)
  end

  def check_history(post, mode, titles)
    committed = (mode == :rollback) ? titles.take(1) : titles
    states = ["A", *committed].chunk_while { |a, b| a == b }.map(&:first)
    rows = post.reload.audits.order(:version).to_a
    aggregate_failures("#{mode} #{titles.inspect}") do
      expect(post.title).to eq(states.last)
      expect(rows.map(&:version)).to eq((1..states.size).to_a)
      expect(rows.drop(1).map { |row| row.audited_changes["title"] }).to eq(states.each_cons(2).to_a)
      expect(rows.map { |row| post.audit_revision(version: row.version).title }).to eq(states)
    end
  end

  [:normal, :flat, :nested, :rollback].each do |mode|
    %w[A B C].repeated_permutation(2) do |titles|
      it "replays every committed prefix of A #{titles.join(" ")} in #{mode} mode" do
        check_trace(mode, titles)
      end
    end
  end

  [1, 2].each do |limit|
    [{title: "B"}, {body: "new"}, {status: nil}].permutation.each do |commands|
      it "retains #{limit} states after changing #{commands.flat_map(&:keys).join(", ")}" do
        initial = {title: "A", body: "old", status: "draft"}
        post = Post.create!(initial)
        states = [initial]
        Post.with_audited_options(max_audits: limit) do
          commands.each do |change|
            states << states.last.merge(change)
            post.update!(change)
            expect(post.reload).to have_attributes(states.last)
            versions = post.active_audits.map(&:version).sort
            expect(versions).to eq((1..states.size).to_a.last(limit))
            versions.each do |version|
              expect(post.audit_revision(version: version)).to have_attributes(states.fetch(version - 1))
            end
          end
        end
      end
    end
  end

  it "keeps inner and outer changes in source order without mixing records or contexts" do
    first = Post.create!(title: "A")
    second = Post.create!(title: "A")
    PostAudit.batch_insert(context: {scope: "outer"}) do
      first.update!(title: "B")
      PostAudit.batch_insert(context: {scope: "inner"}) do
        second.update!(title: "X")
        first.update!(title: "C")
      end
      first.update!(title: "A")
    end
    rows = first.audits.updates.ascending
    expect(rows.map { |row| row.new_attributes["title"] }).to eq(%w[B C A])
    expect(rows.map { |row| row.audited_context["scope"] }).to eq(%w[outer inner outer])
    expect(second.audits.ascending.map { |row| row.new_attributes["title"] }).to eq(%w[A X])
  end

  it "projects the same allowed fields when only private inputs differ" do
    payloads = %w[first second].map do |private_value|
      Post.with_audited_options(except: :body, redacted: :status) do
        post = Post.create!(title: "A", body: private_value, status: private_value)
        PostAudit.batch_insert do
          post.update!(title: "B", body: private_value.upcase, status: private_value.upcase)
        end
        post.audits.ascending.map(&:audited_changes)
      end
    end
    expect(payloads.first).to eq(payloads.last)
    expect(payloads.first.map(&:keys)).to all(contain_exactly("title", "status"))
  end
end
