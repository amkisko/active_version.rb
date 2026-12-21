require "spec_helper"
require "support/database"
require "support/models"
require "support/integration_helpers"

RSpec.describe "ActiveVersion Translations Integration", type: :integration do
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

  describe "basic translation functionality" do
    it "leaves an unloaded translated field alone on a partial select" do
      post = Post.create!(title: "A", body: "stored")
      post.translations.first.update!(body: "translation")
      copy = Post.select(:id, :title).find(post.id)
      copy.update!(title: "B")
      expect(copy.has_attribute?(:body)).to be(false)
      expect(post.reload.attributes.values_at("title", "body")).to eq(%w[B stored])
      expect(post.revisions.last.body).to eq("stored")
      expect(post.audits.ascending.last.audited_changes).to eq("title" => %w[A B])
    end

    it "creates default translation on post creation" do
      post = Post.create!(title: "Hello", body: "World")
      expect(post.translations.count).to eq(1)
      default_translation = post.translations.first
      expect(default_translation.locale).to eq("en")
      expect(default_translation.title).to eq("Hello")
    end

    it "allows creating additional translations" do
      post = Post.create!(title: "Hello")
      post.translations.create!(locale: "fi", title: "Hei", body: "Maailma")

      expect(post.translations.count).to eq(2)
      fi_translation = post.translations.find_by(locale: "fi")
      expect(fi_translation.title).to eq("Hei")
      expect(fi_translation.body).to eq("Maailma")
    end

    it "looks up independent copies by source and locale with fallback disabled" do
      sources = %w[A B].map { |title| Post.create!(title: title) }
      sources.first.translations.create!(locale: "fi", title: "X")
      expected = {[0, "en"] => "A", [1, "en"] => "B", [0, "fi"] => "X"}
      sources.each_with_index do |post, index|
        [:en, "en", :fi, "fi"].each do |locale|
          expect(post.translate(:title, locale: locale, fallback: false)).to eq(expected[[index, locale.to_s]])
        end
      end
    end

    it "uses the default copy before an earlier unrelated locale" do
      post = Post.new
      post.translations.build(locale: "fi", title: "X")
      post.translations.build(locale: "en", title: "A")
      expect(post.translate(:title, locale: :sv)).to eq("A")
    end

    it "finds a pending copy by symbol without saving the source" do
      post = Post.new
      copy = post.translations.build(locale: "fi", title: "X")
      expect(post.translation(locale: :fi)).to equal(copy)
    end

    it "translates attributes by locale" do
      post = Post.create!(title: "Hello")
      post.translations.create!(locale: "fi", title: "Hei")

      expect(post.translate(:title, locale: "en")).to eq("Hello")
      expect(post.translate(:title, locale: "fi")).to eq("Hei")
      expect(post.translate(:title, locale: "sv")).to eq("Hello") # Fallback to default
    end

    it "returns translation record" do
      post = Post.create!(title: "Hello")
      post.translations.create!(locale: "fi", title: "Hei")

      translation = post.translation(locale: "fi")
      expect(translation).to be_a(PostTranslation)
      expect(translation.locale).to eq("fi")
      expect(translation.title).to eq("Hei")
    end
  end

  describe "locale boundaries" do
    it "does not interpret a collection as a set of allowed locales" do
      post = Post.create!(title: "default")
      post.translations.create!(locale: "fi", title: "other")
      expect(post.translation(locale: [:fi, :en])).to be_nil
      expect(post.translate(:title, locale: [:fi, :en])).to be_nil
      expect(Post.for_translated_title("other", locale: [:fi, :en])).to be_empty
      expect(ActiveVersion::Query.translations(post, locale: [:fi, :en])).to be_empty
    end

    it "reads attributes without dispatching model commands" do
      post = Post.create!(title: "default")
      expect(post.translate(:destroy, locale: :en)).to be_nil
      expect(post.translations.count).to eq(1)
      expect(Post.new.translate(:valid?)).to be_nil
    end

    it "skips blank copies before falling back to the source" do
      post = Post.create!(title: "source")
      post.translations.first.update!(title: nil)
      copy = post.translations.create!(locale: "fi", title: "other")
      expect(post.translate(:title, locale: :sv)).to eq("other")
      copy.update!(title: " ")
      expect(post.translate(:title, locale: :sv)).to eq("source")
      expect(post.translate(:title, locale: :sv, fallback: false)).to be_nil
    end

    it "does not resurrect a removed translation through the association cache" do
      post = Post.create!(title: "source")
      post.translations.create!(locale: "fi", title: "old")
      post.translations.load
      PostTranslation.where(post_id: post.id, locale: "fi").delete_all
      expect(post.translation(locale: :fi)).to be_nil
      expect(post.translate(:title, locale: :fi, fallback: false)).to be_nil
    end

    it "does not read a pending copy reassigned to another owner" do
      post = Post.create!(title: "source")
      peer = Post.create!(title: "peer")
      post.translations.build(locale: "fi", title: "other").post_id = peer.id
      expect(post.translate(:title, locale: :fi, fallback: false)).to be_nil
    end

    it "respects a pending removal of a loaded translation" do
      post = Post.create!(title: "source")
      copy = post.translations.create!(locale: "fi", title: "other")
      copy.mark_for_destruction
      expect(post.translation(locale: :fi)).to be_nil
      expect(post.translate(:title, locale: :fi)).to eq("source")
    end

    it "does not replace existing locale restrictions on a joined relation" do
      post = Post.create!(title: "source")
      post.translations.create!(locale: "fi", title: "other")
      expect(Post.for_translated_title("other", locale: :en)).to be_empty
      english = Post.joins(:translations).where(post_translations: {locale: "en"})
      expect(english.for_translated_title("other", locale: :fi)).to be_empty
    end

    it "loads at most one row per exact lookup with many locales" do
      post = Post.create!(title: "source")
      PostTranslation.insert_all!(40.times.map { |i| {post_id: post.id, locale: "lang#{i}", title: i.to_s} })
      count = 0
      listener = lambda do |*args|
        event = args.last
        count += event[:record_count] if event[:class_name] == "PostTranslation"
      end
      ActiveSupport::Notifications.subscribed(listener, "instantiation.active_record") do
        expect(post.translate(:title, locale: "lang39", fallback: false)).to eq("39")
        expect(post.translation(locale: "lang38").title).to eq("38")
      end
      expect(count).to be <= 2
    end
  end

  describe "translated scopes" do
    it "finds posts by translated title" do
      post1 = Post.create!(title: "Hello")
      post1.translations.create!(locale: "fi", title: "Hei")

      post2 = Post.create!(title: "World")
      post2.translations.create!(locale: "fi", title: "Maailma")

      results = Post.for_translated_title("Hei", locale: "fi")
      expect(results).to include(post1)
      expect(results).not_to include(post2)
    end
  end

  describe "translated copies" do
    it "respects an explicit clear and records the later default copy separately" do
      post = Post.create!(body: "old")
      Post.with_audited_options(max_audits: 2) do
        post.update!(body: nil)
        expect(post.reload.body).to be_nil
        post.update!(status: "new")
      end
      expect(post.reload.body).to eq("old")
      expect(post.audit_revision(version: 2).body).to be_nil
      expect(post.audit_revision(version: 3).body).to eq("old")
    end

    it "copies translated values to source when blank" do
      post = Post.create!(title: nil, body: nil)
      # Use find_or_create to avoid unique constraint violation
      translation = post.translations.find_or_initialize_by(locale: "en")
      translation.title = "Hello"
      translation.body = "World"
      translation.save!
      post.reload
      post.valid? # Trigger before_validation callback

      expect(post.title).to eq("Hello")
      expect(post.body).to eq("World")
    end
  end
end
