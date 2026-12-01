# frozen_string_literal: true

require "suma"
require "json"
require "tmpdir"

RSpec.describe Suma::SiteBuild do
  let(:root) { Dir.mktmpdir("suma_site_build") }
  let(:output) { File.join(root, "_site") }

  before do
    FileUtils.mkdir_p(output)
    FileUtils.mkdir_p(File.join(root, "documents"))
    File.write(File.join(root, "collection.yml"), "manifest: {}\n")
    File.write(File.join(root, "documents", "document.adoc"), "= Doc\n")
    File.write(File.join(output, "index.html"), "<html></html>")
  end

  after { FileUtils.rm_rf(root) }

  def site
    described_class.new(root: root, output_directory: output)
  end

  it "is stale until it records a build" do
    expect(site.current?).to be false

    site.record
    expect(site.current?).to be true
  end

  it "is stale when a source changes" do
    site.record
    File.write(File.join(root, "collection.yml"),
               "manifest: {changed: true}\n")

    expect(site.current?).to be false
  end

  it "is stale when a recorded output is missing" do
    site.record
    FileUtils.rm_f(File.join(output, "index.html"))

    expect(site.current?).to be false
  end

  it "ignores render artifacts and emitted manifests beside the sources" do
    site.record
    File.write(File.join(root, "documents", "document.xml"), "<x/>")
    File.write(File.join(root, "documents", "dummy_index.html"), "<html/>")
    File.write(File.join(root, "documents", "document.asciidoc.log.txt"),
               "log")
    File.write(File.join(root, "collection-output.yaml"), "manifest: {}\n")
    File.write(File.join(root, "schemas.yml"), "schemas: {}\n")

    expect(site.current?).to be true
  end

  it "keeps the key stable when the render emits files into the tree" do
    # The render runs after the freshness scan: files it writes beside the
    # documents (extracted images) must not make the next build stale.
    site.current?
    File.write(File.join(root, "documents", "armexpg1.svg"), "<svg/>")
    site.record

    expect(described_class.new(root: root, output_directory: output).current?)
      .to be true
  end

  it "counts an image that existed before the build as a source" do
    image = File.join(root, "documents", "figure1.svg")
    File.write(image, "<svg/>")
    site.record
    File.write(image, "<svg changed/>")

    expect(described_class.new(root: root, output_directory: output).current?)
      .to be false
  end

  it "does not count the bundler install directory as a source" do
    site.record
    gem_yaml = File.join(root, "vendor", "bundle", "ruby", "3.3.0",
                         "gems", "some-gem", "data.yml")
    FileUtils.mkdir_p(File.dirname(gem_yaml))
    File.write(gem_yaml, "locale: tr\n")

    expect(described_class.new(root: root, output_directory: output).key)
      .to eq(site.key)
  end

  it "keeps its own state out of the recorded outputs" do
    state = site.record
    entries = JSON.parse(File.read(state.state_path))["outputs"]

    expect(entries).to contain_exactly("index.html")
  end

  it "derives its key from source content" do
    key = site.key
    File.write(File.join(root, "collection.yml"),
               "manifest: {changed: true}\n")
    changed = described_class.new(root: root, output_directory: output).key

    expect(changed).not_to eq(key)
    expect(key).to match(/\A[0-9a-f]{64}\z/)
  end

  # The fast path replaces per-file Pathname allocations that dominated
  # the build's allocation profile; results must stay byte-identical
  # with the Pathname computation for the shapes the callers pass.
  describe ".relative_to" do
    let(:builder) do
      described_class.new(root: "/site", output_directory: "/site/_site")
    end

    it "resolves files under the root without the prefix" do
      expect(builder.relative_to("/site/documents/x/y.adoc", "/site"))
        .to eq("documents/x/y.adoc")
    end

    it "resolves files under the output directory" do
      expect(builder.relative_to("/site/_site/a/b.html", "/site/_site"))
        .to eq("a/b.html")
    end

    it "keeps the Pathname semantics for paths outside the base" do
      expect(builder.relative_to("/elsewhere/f.adoc", "/site/_site"))
        .to eq(Pathname.new("/elsewhere/f.adoc")
          .relative_path_from(Pathname.new("/site/_site")).to_s)
    end
  end
end
