# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "stringio"
require "yaml"
require "fileutils"

# Unit coverage for the pure, no-compile logic of the staged builder: extracting
# document members from a (possibly nested) collection manifest in order,
# excluding attachments, and constructing the isolated single-member and
# reinflation manifests. The end-to-end staged compile is exercised separately
# (it requires the metanorma preserve/store/reinflate engine).
RSpec.describe Suma::StagedCollectionBuilder do
  def builder_for(manifest, **opts)
    dir = Dir.mktmpdir
    path = File.join(dir, "collection-output.yaml")
    File.write(path, manifest.to_yaml)
    described_class.new(collection_config_path: path,
                        output_directory: File.join(dir, "_site"), **opts)
  end

  subject(:builder) { builder_for(manifest) }

  let(:manifest) do
    {
      "directives" => ["documents-inline"],
      "bibdata" => { "title" => "Coll", "type" => "collection" },
      "manifest" => {
        "level" => "collection",
        "manifest" => [
          { "level" => "subcollection", "title" => "Standards",
            "docref" => [
              { "fileref" => "a.xml", "identifier" => "ISO 1", "sectionsplit" => true },
              { "fileref" => "b.xml", "identifier" => "ISO 2" },
            ] },
          { "level" => "subcollection", "title" => "Amendments",
            "docref" => { "fileref" => "c.xml", "identifier" => "ISO 3" } },
          { "level" => "attachments", "title" => "Attachments",
            "docref" => [
              { "fileref" => "logo.svg", "identifier" => "logo.svg", "attachment" => true },
            ] },
        ],
      },
    }
  end

  # The corpus layout: one directory per document, identical basenames.
  def path_manifest
    docrefs = {
      "ISO 1" => "documents/iso-1/document.xml",
      "ISO 2" => "documents/iso-2/document.xml",
      "ISO 3" => "documents/iso-3/document.xml",
      "ISO 104" => "documents/mega-104/document.xml",
    }.map do |identifier, fileref|
      { "identifier" => identifier, "fileref" => fileref }
    end
    {
      "directives" => ["documents-inline"],
      "bibdata" => { "title" => "Coll", "type" => "collection" },
      "manifest" => {
        "level" => "collection",
        "manifest" => [
          { "level" => "subcollection", "title" => "Standards",
            "docref" => docrefs },
        ],
      },
    }
  end

  describe "#collection_members" do
    let(:members) { builder.send(:collection_members) }

    it "extracts every document member in manifest order" do
      expect(members.map { |m| m["identifier"] }).to eq(["ISO 1", "ISO 2", "ISO 3"])
    end

    it "excludes attachments" do
      expect(members.map { |m| m["fileref"] }).not_to include("logo.svg")
    end

    it "carries the sectionsplit flag through" do
      expect(members.first["sectionsplit"]).to be true
      expect(members[1]).not_to have_key("sectionsplit")
    end

    it "handles both a docref array and a single docref hash" do
      expect(members.map { |m| m["fileref"] }).to eq(["a.xml", "b.xml", "c.xml"])
    end
  end

  describe "#single_member_manifest" do
    let(:one) { builder.send(:single_member_manifest, "fileref" => "a.xml", "identifier" => "ISO 1") }

    it "reuses the collection directives and bibdata" do
      expect(one["directives"]).to eq(["documents-inline"])
      expect(one["bibdata"]).to eq("title" => "Coll", "type" => "collection")
    end

    it "contains exactly the one member" do
      docrefs = one["manifest"]["manifest"].first["docref"]
      expect(docrefs).to eq([{ "fileref" => "a.xml", "identifier" => "ISO 1" }])
    end
  end

  describe "#slug" do
    it "matches the metanorma ArtifactStore filesystem-safe slug" do
      expect(builder.send(:slug, "ISO 17301-1:2016/Amd.1:2017"))
        .to eq("ISO-17301-1-2016-Amd.1-2017")
    end
  end

  describe "#shard_members" do
    let(:members) { builder.send(:collection_members) }

    def shard_ids(shard)
      picked = builder_for(manifest, shard: shard)
        .send(:shard_members, members)
      picked.map { |m| m["identifier"] }
    end

    it "keeps every member when no shard is given" do
      expect(builder.send(:shard_members, members)).to eq(members)
    end

    # Balanced sharding: heaviest source first, dealt onto the smallest
    # bin - so the mega-members spread and the phase wall is the mean,
    # not the worst cluster.
    it "selects balanced bins: disjoint, complete, in collection order" do
      picked = (0...3).flat_map do |i|
        builder_for(manifest, shard: [i, 3]).send(:shard_members, members)
      end
      expect(picked).to eq(members)
    end

    # Make "ISO 3" the mega-member (10x the others): under LPT it
    # lands in a bin without the next-heaviest member.
    def shards_with_mega_member
      Dir.mktmpdir do |dir|
        seed_mega_member_fixtures(dir)
        shards(dir)
      end
    end

    def seed_mega_member_fixtures(dir)
      File.write(File.join(dir, "a.xml"), "x")
      File.write(File.join(dir, "b.xml"), "xx")
      File.write(File.join(dir, "c.xml"), "x" * 10_000)
      File.write(File.join(dir, "collection-output.yaml"), manifest.to_yaml)
    end

    def shards(dir)
      (0...2).map do |i|
        builder = described_class.new(collection_config_path: File.join(dir, "collection-output.yaml"),
                                      output_directory: File.join(dir, "_site"),
                                      shard: [i, 2])
        builder.send(:shard_members, members).map { |m| m["identifier"] }
      end
    end

    it "splits the heaviest member away from the pile" do
      big, small = shards_with_mega_member
      expect(big).to include("ISO 3")
      expect(small).not_to include("ISO 3")
      expect(big | small).to contain_exactly("ISO 1", "ISO 2", "ISO 3")
    end

    it "keeps each shard's members in collection order" do
      ids = shard_ids([0, 2])
      positions = ids.map { |i| members.index { |m| m["identifier"] == i } }
      expect(positions).to eq(positions.sort)
    end

    it "stays deterministic across calls" do
      first = shard_ids([1, 4])
      expect(first).to eq(shard_ids([1, 4]))
    end
  end

  describe "#isolate_members" do
    let(:members) { builder.send(:collection_members) }

    it "stages exactly the member whose fileref contains the slug" do
      picked = builder_for(manifest, isolate: "b")
        .send(:isolate_members, members)
      expect(picked.map { |m| m["identifier"] }).to eq(["ISO 2"])
    end

    # Staged member filerefs are per-document paths whose basename
    # (document.xml) is identical across every member, so the slug has
    # to match against the path (the corpus isolates iso-10303-104).
    it "matches against the fileref path, not the basename" do
      builder = builder_for(path_manifest, isolate: "mega-104")
      picked = builder.send(:isolate_members,
                            builder.send(:collection_members))
      expect(picked.map { |m| m["identifier"] }).to eq(["ISO 104"])
    end

    it "raises on a slug that matches no member" do
      expect do
        builder_for(manifest, isolate: "nope").send(:isolate_members, members)
      end.to raise_error(ArgumentError, /matched no member/)
    end
  end

  describe "shard exclude (the isolate leg's counterpart)" do
    let(:path_members) { builder_for(path_manifest).send(:collection_members) }

    def excluded_shard_ids(index, total)
      builder_for(path_manifest, shard: [index, total], exclude: ["mega-104"])
        .send(:shard_members, path_members).map { |m| m["identifier"] }
    end

    # The mega-member (documents/mega-104/document.xml) is dropped from
    # every shard leg's bin and staged by the dedicated isolate leg: the
    # union of the shard legs plus the isolate leg is exactly the
    # collection, with nothing rendered twice.
    it "drops the excluded member from every shard and keeps the rest" do
      staged = (0...2).flat_map { |i| excluded_shard_ids(i, 2) }
      expect(staged).to contain_exactly("ISO 1", "ISO 2", "ISO 3")
    end

    # The end-to-end selection path (shard + exclude together): the
    # combination is legal and stages the bin minus the excluded member.
    # 0.5.60 raised here unconditionally - the refactor of the flag
    # validation dropped the shard guard - and every corpus shard leg
    # died on it (iso-10303#889's first run).
    def staged_bin_ids(index, total)
      builder_for(path_manifest, shard: [index, total], exclude: ["mega-104"])
        .send(:staged_selection, path_members).map { |m| m["identifier"] }
    end

    it "selects the shard bin minus the exclusion through staged_selection" do
      bin1 = staged_bin_ids(1, 2)
      bin0 = staged_bin_ids(0, 2)
      expect(bin1 | bin0).to contain_exactly("ISO 1", "ISO 2", "ISO 3")
      expect(bin1).not_to include("ISO 104")
    end

    it "stages the excluded member only via the isolate leg" do
      expect(excluded_shard_ids(0, 2)).not_to include("ISO 104")
      isolate_leg = builder_for(path_manifest, isolate: "mega-104")
        .send(:isolate_members, path_members).map { |m| m["identifier"] }
      expect(isolate_leg).to eq(["ISO 104"])
    end

    it "raises when combined with the isolate selection" do
      expect do
        builder_for(path_manifest, isolate: "mega-104",
                                   exclude: ["mega-104"])
          .send(:staged_selection, path_members)
      end.to raise_error(ArgumentError, /alternatives/)
    end

    it "raises on a shard-less leg, where the drop would silently no-op" do
      expect do
        builder_for(path_manifest, exclude: ["mega-104"])
          .send(:staged_selection, path_members)
      end.to raise_error(ArgumentError, /requires --staged-shard/)
    end

    it "reports the exclusion in the shard log" do
      log = builder_for(path_manifest, shard: [0, 2], exclude: ["mega-104"])
        .send(:shard_log, 2, 4)
      expect(log).to include('excluded ["mega-104"]')
    end
  end

  describe "#shard_log with isolate" do
    it "reports the isolate selection and the reinflate skip" do
      log = builder_for(manifest, isolate: "b").send(:shard_log, 1, 3)
      expect(log).to include('isolate "b": staging 1, skipping reinflate')
    end
  end

  describe "#reinflate_selection" do
    let(:members) { builder.send(:collection_members) }

    def reinflate_ids(shard)
      builder_for(manifest, reinflate_shard: shard)
        .send(:reinflate_selection, members).map { |m| m["identifier"] }
    end

    it "keeps every member when no reinflate shard is given" do
      expect(builder.send(:reinflate_selection, members)).to eq(members)
    end

    it "selects the members matching index % total, in order" do
      expect(reinflate_ids([0, 2])).to eq(["ISO 1", "ISO 3"])
      expect(reinflate_ids([1, 2])).to eq(["ISO 2"])
    end

    it "partitions the members across all reinflate shards of a total" do
      picked = (0...3).flat_map do |i|
        builder_for(manifest, reinflate_shard: [i, 3])
          .send(:reinflate_selection, members)
      end
      expect(picked).to eq(members)
    end
  end

  describe "#reinflate_render_options with a reinflate shard" do
    let(:members) { builder.send(:collection_members) }

    it "restricts the rendered members to the slice's identifiers" do
      slice = builder_for(manifest, reinflate_shard: [1, 2])
        .send(:reinflate_selection, members)
      opts = builder_for(manifest, reinflate_shard: [1, 2])
        .send(:reinflate_render_options, slice)
      expect(opts[:only_members]).to eq(["ISO 2"])
    end

    it "sets no render restriction without a reinflate shard" do
      expect(builder.send(:reinflate_render_options, members))
        .not_to have_key(:only_members)
    end

    # One shared dir: the outer manifest, the nested manifest it
    # references, the seeded store, and the reinflate workspace.
    def attachment_shard_builder(dir)
      write_attachment_fixtures(dir)
      store = File.join(dir, "store")
      FileUtils.mkdir_p(store)
      # Seed the store under the EXACT slug spelling: ubuntu's glob is
      # case-sensitive and Worker.slug preserves the identifier's case.
      FileUtils.touch(File.join(store, "ISO-1.abc.semantic.xml"))
      described_class.new(collection_config_path: File.join(dir, "collection-output.yaml"),
                          output_directory: File.join(dir, "_site"),
                          store_dir: store, reinflate_shard: [0, 2])
    end

    def write_attachment_fixtures(dir)
      FileUtils.mkdir_p(File.join(dir, "nested"))
      FileUtils.mkdir_p(File.join(dir, "reinf"))
      File.write(File.join(dir, "nested", "inner.yml"),
                 nested_manifest_with_attachments.to_yaml)
      File.write(File.join(dir, "collection-output.yaml"),
                 manifest_referencing_nested.to_yaml)
    end

    def nested_manifest_with_attachments
      { "directives" => ["documents-inline"],
        "manifest" => {
          "level" => "collection",
          "manifest" => [
            { "level" => "attachments", "title" => "Attachments",
              "docref" => [{ "fileref" => "x.exp",
                             "identifier" => "x.exp",
                             "attachment" => true }] },
          ],
        } }
    end

    def manifest_referencing_nested
      { "directives" => ["documents-inline"],
        "bibdata" => { "title" => "Coll", "type" => "collection" },
        "manifest" => {
          "level" => "collection",
          "manifest" => [
            { "level" => "subcollection", "title" => "Standards",
              "docref" => [
                { "fileref" => "nested/inner.yml",
                  "identifier" => "ISO 1", "sectionsplit" => true },
              ] },
          ],
        } }
    end

    # The attachment docrefs are shared site furniture: members shard,
    # but every part renders them (identical copies) or the unioned
    # site ships without plain_schemas/schema_docs — the #874 ship
    # verify counted 0 attachments against a floor of 100.
    def attachment_shard_probe
      Dir.mktmpdir do |dir|
        builder = attachment_shard_builder(dir)
        members = builder.send(:collection_members)
        slice = builder.send(:reinflate_selection, members)
        builder.send(:write_reinflate_manifest,
                     builder.send(:stored_docrefs,
                                  members, File.join(dir, "reinf")),
                     File.join(dir, "reinf"))
        [builder.send(:reinflate_render_options, slice)[:only_members]]
      end.first
    end

    it "renders the attachment docrefs in every part" do
      expect(attachment_shard_probe)
        .to contain_exactly("ISO 1", "x.exp")
    end
  end

  describe "#with_stubbed_members" do
    # Positional stub docrefs as stored_docrefs would emit them for the
    # members of the manifest above (ISO 1, ISO 2, ISO 3).
    let(:docrefs) do
      [0, 1, 2].map do |i|
        { "fileref" => "/tmp/reinf/member_#{i}.xml",
          "identifier" => "ISO #{i + 1}" }
      end
    end

    let(:stubbed_tree) do
      builder.send(:with_stubbed_members, builder.send(:manifest),
                   docrefs, [0], "/tmp/reinf")
    end

    it "preserves the tree and swaps only member entries" do
      subs = stubbed_tree.dig("manifest", "manifest")
      expect(subs[0]["docref"].map { |d| d["fileref"] }).to eq(
        %w[/tmp/reinf/member_0.xml /tmp/reinf/member_1.xml],
      )
    end

    it "swaps a single-docref hash entry" do
      subs = stubbed_tree.dig("manifest", "manifest")
      expect(subs[1]["docref"]).to eq(
        "fileref" => "/tmp/reinf/member_2.xml", "identifier" => "ISO 3",
      )
    end

    it "absolutizes attachment filerefs" do
      subs = stubbed_tree.dig("manifest", "manifest")
      expect(subs[2]["docref"][0]["fileref"]).to end_with("/logo.svg")
    end
  end

  describe "nested manifest attachment carryover (suma#169)" do
    let(:fixture_dir) { Dir.mktmpdir }

    let(:builder) do
      described_class.new(
        collection_config_path: File.join(fixture_dir,
                                          "collection-output.yaml"),
        output_directory: File.join(fixture_dir, "_site"),
      )
    end

    # Where write_reinflate_manifest writes the reinflate manifest: the
    # directory carried filerefs must resolve from.
    let(:reinf_dir) { File.join(fixture_dir, "_site", "_staged_reinflate") }
    let(:rebuilt) do
      builder.send(:with_stubbed_members,
                   builder.send(:manifest)["manifest"], stub_docrefs, [0],
                   reinf_dir)
    end

    # As stored_docrefs would emit them for the two members, in order.
    def stub_docrefs
      [{ "fileref" => "member_0.xml", "identifier" => "uuid-p41" },
       { "fileref" => "member_1.xml", "identifier" => "uuid-p42" }]
    end

    before { write_nested_fixture(fixture_dir) }

    # The node write_reinflate_manifest grafts as the entry after the
    # part 41 stub.
    def carried_node
      rebuilt["docref"][1]
    end

    def carried_entries
      carried_node["docref"]
    end

    # A collection manifest referencing two nested part manifests, as the
    # ISO 10303 corpus emits them: part 41 declares a direct .exp and
    # .html attachment and a grouping entry referencing a shared manifest
    # that declares a further .exp attachment; part 42 declares none.
    def write_nested_fixture(dir)
      write_fixture_sources(dir)
      write_fixture_manifests(dir)
    end

    def write_fixture_sources(dir)
      FileUtils.mkdir_p([
                          File.join(dir, "documents", "p41"),
                          File.join(dir, "documents", "p42"),
                          File.join(dir, "plain_schemas", "resources", "s1"),
                          File.join(dir, "plain_schemas", "resources", "s3"),
                          File.join(dir, "schema_docs", "s1"),
                          File.join(dir, "shared"),
                        ])
      { "plain_schemas/resources/s1/s1.exp" => "(* s1 *)",
        "plain_schemas/resources/s3/s3.exp" => "(* s3 *)",
        "schema_docs/s1/doc_s1.html" => "<html/>",
        "documents/p41/document.adoc" => "== Part 41" }.each do |rel, content|
        File.write(File.join(dir, rel), content)
      end
    end

    def write_fixture_manifests(dir)
      write_part_manifests(dir)
      File.write(File.join(dir, "collection-output.yaml"),
                 YAML.dump(top_manifest))
    end

    def write_part_manifests(dir)
      File.write(File.join(dir, "shared/schemas.yml"),
                 YAML.dump("manifest" => shared_manifest))
      File.write(File.join(dir, "documents/p41/collection.yml"),
                 YAML.dump(part_manifest))
      File.write(File.join(dir, "documents/p42/collection.yml"),
                 YAML.dump("manifest" => plain_part_manifest))
    end

    def shared_manifest
      {
        "level" => "attachments", "title" => "Shared",
        "docref" => [{ "fileref" => "../plain_schemas/resources/s3/s3.exp",
                       "identifier" => "s3.exp", "attachment" => true }]
      }
    end

    def plain_part_manifest
      {
        "level" => "collection", "title" => "ISO Collection",
        "docref" => [{ "level" => "document",
                       "docref" => [{ "fileref" => "document.adoc",
                                      "identifier" => "p42" }] }]
      }
    end

    def part_manifest
      {
        "directives" => ["documents-inline"],
        "manifest" => {
          "level" => "collection", "title" => "ISO Collection",
          "docref" => [
            { "level" => "document", "title" => "Document",
              "docref" => [{ "fileref" => "document.adoc",
                             "identifier" => "p41" }] },
            { "level" => "attachments", "title" => "Attachments",
              "docref" => [
                { "fileref" => "../../plain_schemas/resources/s1/s1.exp",
                  "identifier" => "s1.exp", "attachment" => true },
                { "fileref" => "../../schema_docs/s1/doc_s1.html",
                  "identifier" => "s1.html", "attachment" => true },
                { "file" => "../../shared/schemas.yml" },
              ] },
          ]
        },
      }
    end

    def top_manifest
      {
        "directives" => ["documents-inline"],
        "bibdata" => { "title" => "Coll", "type" => "collection" },
        "manifest" => {
          "level" => "collection", "title" => "SRL", "sectionsplit" => true,
          "docref" => [
            { "identifier" => "uuid-p41", "index" => true,
              "file" => "documents/p41/collection.yml" },
            { "identifier" => "uuid-p42", "index" => true,
              "file" => "documents/p42/collection.yml" },
          ]
        },
      }
    end

    it "keeps the member stub as the entry ahead of the carried node" do
      expect(rebuilt["docref"][0])
        .to eq("fileref" => "member_0.xml", "identifier" => "uuid-p41")
    end

    it "grafts an attachments grouping node carrying the part identity" do
      expect(carried_node.slice("level", "title", "identifier"))
        .to eq("level" => "attachments", "title" => "Attachments",
               "identifier" => "uuid-p41-attachments")
    end

    it "carries the declared attachments in order, marked as attachments" do
      expect(carried_entries.map { |d| d["identifier"] })
        .to eq(%w[s1.exp s1.html s3.exp])
      expect(carried_entries).to all(include("attachment" => true))
    end

    # s3.exp comes from the shared manifest the part's grouping entry
    # references; its fileref resolves through that manifest's own
    # directory, not the part's, and it carries at the grouping entry's
    # position (last in the part's declaration order).
    it "carries attachments of manifests referenced two levels deep" do
      expect(carried_entries[2])
        .to include("fileref" => "../../plain_schemas/resources/s3/s3.exp")
    end

    it "re-expresses carried filerefs relative to the reinflate manifest" do
      expect(carried_entries.map { |d| d["fileref"] }).to eq([
                                                               "../../plain_schemas/resources/s1/s1.exp",
                                                               "../../schema_docs/s1/doc_s1.html",
                                                               "../../plain_schemas/resources/s3/s3.exp",
                                                             ])
    end

    it "resolves every carried fileref from the reinflate manifest directory" do
      carried_entries.each do |att|
        expect(File.file?(File.expand_path(att["fileref"], reinf_dir)))
          .to be(true), "#{att['fileref']} does not resolve"
      end
    end

    # The renderer truncates the leading ../ climb of an attachment
    # fileref into the output directory; the carried paths must land
    # exactly where a plain (nested-manifest-expanded) build copies them.
    it "derives the plain build's destination paths from carried filerefs" do
      dests = carried_entries
        .map { |d| d["fileref"].sub(%r{\A(\./)?(\.\./)+}, "") }
      expect(dests).to eq(["plain_schemas/resources/s1/s1.exp",
                           "schema_docs/s1/doc_s1.html",
                           "plain_schemas/resources/s3/s3.exp"])
    end

    it "carries no attachment node for a nested manifest without attachments" do
      entries = rebuilt["docref"]
      expect(entries.size).to eq(3)
      expect(entries[2])
        .to eq("fileref" => "member_1.xml", "identifier" => "uuid-p42")
    end

    it "does not carry the nested manifest's document members" do
      expect(carried_entries.map { |d| d["identifier"] })
        .not_to include("p41")
    end

    # A build invoked from the collection root passes a RELATIVE output
    # directory; the carried filerefs must still resolve (suma#169).
    def relative_output_resolves?
      reinf = File.join("_site", "_staged_reinflate")
      builder = described_class.new(
        collection_config_path: File.join(fixture_dir,
                                          "collection-output.yaml"),
        output_directory: "_site",
      )
      tree = builder.send(:with_stubbed_members,
                          builder.send(:manifest)["manifest"],
                          stub_docrefs, [0], reinf)
      fileref = tree.dig("docref", 1, "docref", 0, "fileref")
      # The render resolves the fileref from the cwd-anchored reinflate
      # directory: the same anchoring the builder computed it against.
      File.file?(File.expand_path(fileref, File.expand_path(reinf)))
    end

    it "re-expresses carried filerefs under a relative output directory" do
      expect(relative_output_resolves?).to be(true)
    end
  end

  # The child processes run Suma::StagedCollectionBuilder::Worker — real
  # code in lib/, not generated script strings (the strings shipped dead
  # code once, suma#166, and could only be pinned as text). These specs
  # pin the aliasing BEHAVIOR: the store keys on the rendered document's
  # own docid slug while the parent reinflates and the warm-skip look up
  # by the docref identifier (suma#204).
  describe "worker artefact aliasing" do
    let(:store) { Dir.mktmpdir }
    let(:id_slug) { "iso-10303-104" }
    let(:worker) { Suma::StagedCollectionBuilder::Worker }
    let(:guid_manifest) do
      { "manifest" => { "manifest" =>
        [{ "docref" => [{ "identifier" => "ISO 1" }] }] } }
    end

    after { FileUtils.rm_rf(store) }

    def bank_entry(entry_slug)
      path = File.join(store, "#{entry_slug}.abc123.semantic.xml")
      File.write(path, "<semantic/>")
      path
    end

    def collection_with(bibdatas = {}, aliases = {})
      manifest = Struct.new(:identifier_aliases).new(aliases)
      Struct.new(:bibdatas, :manifest).new(bibdatas, manifest)
    end

    def expect_stored_alias(identifier)
      expect(File).to exist(File.join(store, "#{identifier}.abc123.semantic.xml"))
    end

    def alias_both_sources
      bank_entry("Guid-marker-doc")
      bank_entry("resolved-doc")
      collection = collection_with({ "Guid marker doc" => nil },
                                   { "ISO 10303-104" => "resolved doc" })
      Suma::StagedCollectionBuilder::Worker
        .alias_artifacts(collection, id_slug, store)
    end

    it "digs the docref identifier through the single-member manifest shape" do
      expect(worker.member_identifier(guid_manifest)).to eq("ISO 1")
    end

    it "aliases bibdatas docid entries under the docref identifier" do
      bank_entry("Guid-marker-doc")
      worker.alias_from_bibdatas(collection_with("Guid marker doc" => nil),
                                 id_slug, store)
      expect_stored_alias(id_slug)
    end

    it "does not alias the identifier's own slug onto itself" do
      path = bank_entry(id_slug)
      worker.alias_from_bibdatas(collection_with(id_slug => nil),
                                 id_slug, store)
      expect(Dir[File.join(store, "#{id_slug}.*.semantic.xml")]).to eq([path])
    end

    # bibdatas is empty for corpus manifests (no bibdata entries,
    # suma#181): metanorma records identifier -> docid on the child's own
    # post-render manifest, and that map drives the aliasing too.
    it "aliases identifier_aliases resolved docids under the raw identifier" do
      bank_entry("resolved-doc")
      aliases = { "ISO 10303-104" => "resolved doc" }
      worker.alias_from_identifier_aliases(aliases, store)
      expect_stored_alias("ISO-10303-104")
    end

    it "runs both alias sources through alias_artifacts" do
      alias_both_sources
      expect_stored_alias(id_slug)
      expect_stored_alias("ISO-10303-104")
    end

    # The \A/\z anchors are load-bearing: they trim leading and trailing
    # dashes only. Losing them in generated text was the suma#166 defect
    # (the alias matcher matched nothing and reinflate died with "no
    # stored artefact") — pin the behavior, not the text.
    it "slugs with anchored trims" do
      expect(Suma::StagedCollectionBuilder::Worker.slug("-a--b-")).to eq("a-b")
      expect(Suma::StagedCollectionBuilder::Worker.slug("a b!c")).to eq("a-b-c")
      expect(Suma::StagedCollectionBuilder::Worker.slug("--")).to be_empty
    end
  end

  # The warm-skip identity of one staged-store entry: the digest of the
  # rendering toolchain that produced it, banked beside the semantic XML
  # (metanorma/suma#203).
  describe Suma::StagedCollectionBuilder::StoreEntry do
    let(:stored) do
      path = File.join(dir, "doc.abc123.semantic.xml")
      File.write(path, "<semantic/>")
      path
    end
    let(:dir) { Dir.mktmpdir }

    after { FileUtils.rm_rf(dir) }

    it "reads a legacy entry as having no toolchain identity" do
      expect(described_class.toolchain_digest(stored)).to be_nil
      expect(described_class.current?(stored, "a" * 64)).to be(false)
      expect(described_class.short_digest(stored)).to eq("unknown")
    end

    it "banks the producing digest and validates entries against it" do
      described_class.bank(stored, "a" * 64)

      expect(described_class.toolchain_digest(stored)).to eq("a" * 64)
      expect(described_class.current?(stored, "a" * 64)).to be(true)
      expect(described_class.current?(stored, "b" * 64)).to be(false)
      expect(described_class.short_digest(stored)).to eq("a" * 8)
    end

    it "banks beside the entry, outside the semantic-XML glob" do
      described_class.bank(stored, "a" * 64)

      expect(Dir[File.join(dir, "*.semantic.xml")]).to eq([stored])
    end
  end

  # The durable warm-skip guarantee (metanorma/suma#203): a restored
  # store entry is trusted only when the toolchain that produced it is
  # the current one, so a store carried across a toolchain change by a
  # workflow cache re-renders instead of silently reusing stale renders
  # (TRThurman, iso-10303#858).
  describe "toolchain-validated warm-skip" do
    let(:current_digest) { Suma::Provenance.render_toolchain_digest }

    # Slugs chosen so the store filename is the identifier verbatim.
    let(:members) do
      [{ "fileref" => "a.xml", "identifier" => "ISO-1" },
       { "fileref" => "b.xml", "identifier" => "ISO-2" }]
    end
    let(:store) { Dir.mktmpdir }
    # [members left to render, the builder's provenance log for them]
    let(:unstaged_and_log) do
      with_quiet_utils_log do
        builder_with_store(store).unstaged_members(members)
      end
    end

    after { FileUtils.rm_rf(store) }

    def builder_with_store(store)
      dir = Dir.mktmpdir
      path = File.join(dir, "collection-output.yaml")
      File.write(path, "{}")
      described_class.new(collection_config_path: path,
                          output_directory: File.join(dir, "_site"),
                          store_dir: store)
    end

    # A stored semantic XML entry for +identifier+, named as the
    # metanorma ArtifactStore names them
    # (<docid-slug>.<content-hash>.semantic.xml), optionally banked with
    # a toolchain sidecar.
    def bank_entry(store, identifier, digest: nil)
      stored = File.join(store, "#{identifier}.abc123.semantic.xml")
      File.write(stored, "<semantic/>")
      described_class::StoreEntry.bank(stored, digest) if digest
      stored
    end

    def with_quiet_utils_log
      buffer = StringIO.new
      original = Suma::Utils.output
      Suma::Utils.output = buffer
      [yield, buffer.string]
    ensure
      Suma::Utils.output = original
    end

    def restored_line(identifier)
      "[staged] #{identifier}: restored from store " \
        "(toolchain #{current_digest[0, 8]})"
    end

    it "skips an entry banked under the current toolchain" do
      bank_entry(store, "ISO-1", digest: current_digest)

      expect(unstaged_and_log.first.map { |m| m["identifier"] })
        .to eq(%w[ISO-2])
      expect(unstaged_and_log.last).to include(restored_line("ISO-1"))
    end

    it "re-renders an entry banked under a different toolchain" do
      bank_entry(store, "ISO-1", digest: "0" * 64)

      expect(unstaged_and_log.first.map { |m| m["identifier"] })
        .to eq(%w[ISO-1 ISO-2])
      expect(unstaged_and_log.last).to include("[staged] ISO-1: rendering")
    end

    it "logs that a member with no entry renders" do
      expect(unstaged_and_log.first.map { |m| m["identifier"] })
        .to eq(%w[ISO-1 ISO-2])
      expect(unstaged_and_log.last).to include("[staged] ISO-1: rendering",
                                               "[staged] ISO-2: rendering")
    end

    it "re-renders a legacy entry without a banked digest" do
      stored = bank_entry(store, "ISO-1")

      expect(unstaged_and_log.first.map { |m| m["identifier"] })
        .to eq(%w[ISO-1 ISO-2])
      expect(described_class::StoreEntry.toolchain_digest(stored)).to be_nil
    end

    # The migration: banking after the re-render records the producing
    # toolchain, so the next warm-skip takes the entry (at most one extra
    # render per legacy entry, once, then the store is current).
    it "re-banks a re-rendered legacy entry with the current digest" do
      stored = bank_entry(store, "ISO-1")
      builder = builder_with_store(store)

      builder.bank_toolchains(builder.unstaged_members(members))
      expect(described_class::StoreEntry.toolchain_digest(stored)).to eq(current_digest)
    end

    it "takes a re-banked entry on the next warm-skip" do
      bank_entry(store, "ISO-1")
      builder = builder_with_store(store)
      builder.bank_toolchains(builder.unstaged_members(members))

      expect(builder.unstaged_members(members).map { |m| m["identifier"] }).to eq(%w[ISO-2])
    end

    # The worker option channel crosses the process boundary as JSON, not
    # Marshal (CodeQL rb/unsafe-deserialization): round-trip the exact
    # render-option shape.
    describe "worker option channel" do
      def render_opts
        { format: %i[xml html], output_folder: "/tmp/out",
          preserve_unresolved: true, artifact_store_dir: "/store",
          compile: { install_fonts: false, novalid: true },
          only_members: ["ISO 1"], reinflate: true, bare: true }
      end

      it "round-trips render options through JSON without Marshal" do
        worker = Suma::StagedCollectionBuilder::Worker
        expect(worker.load_options(worker.dump_options(render_opts)))
          .to eq(render_opts)
      end
    end

    # One batch per child: a long-lived child ratchets its heap across
    # members (~2x the single-member peak, measured on the iso-10303 srl
    # shards); the one-batch contract is what lets the parent's respawn
    # keep the concurrent peak at workers x one batch.
    describe "Worker.batch (one batch per child)" do
      def worker
        Suma::StagedCollectionBuilder::Worker
      end

      def write_batches(dir, count)
        count.times do |idx|
          File.write(File.join(dir, "._suma_batch_#{idx}.bin"), "[]")
        end
      end

      def claim_file(dir, idx)
        File.join(dir, "._suma_batch_#{idx}.claim")
      end

      def claim_count(dir, count)
        (0...count).count { |idx| File.exist?(claim_file(dir, idx)) }
      end

      def write_claimed_batches(dir, count)
        write_batches(dir, count)
        (0...count).each { |idx| FileUtils.touch(claim_file(dir, idx)) }
      end

      def run_batch(dir, count)
        worker.batch(dir, count, File.join(dir, "store"),
                     File.join(dir, "out"), "0")
      end

      def run_batch_expect_render_once(dir)
        expect(worker).to receive(:render_batch).once
        run_batch(dir, 2)
      end

      it "claims and renders exactly one batch" do
        Dir.mktmpdir do |dir|
          write_batches(dir, 2)
          run_batch_expect_render_once(dir)
          expect(claim_count(dir, 2)).to eq(1)
        end
      end

      it "renders nothing when another child claimed every batch" do
        Dir.mktmpdir do |dir|
          write_claimed_batches(dir, 2)
          expect(worker).not_to receive(:render_batch)
          run_batch(dir, 2)
        end
      end
    end
  end

  # The deferred cleanup of the plugin's staged figure copies
  # (metanorma-plugin-lutaml#473): compiling children record the copies
  # they write instead of removing them at exit, and the builder consumes
  # the manifest when the build ends — however it ends.
  describe "staged figure copies" do
    let(:manifest_env) do
      Metanorma::Plugin::Lutaml::ExpressRemarkFigures::
        STAGED_FIGURES_MANIFEST_ENV
    end

    def expect_manifest_in_command(builder)
      command = builder.staged_child_command("batch", "c", "1", "s", "o", "0")
      expect(command.shift)
        .to include(manifest_env => builder.staged_figures_manifest)
      expect(command)
        .to eq([RbConfig.ruby, "-e", Suma::StagedCollectionBuilder::CHILD_BOOT,
                "batch", "c", "1", "s", "o", "0"])
    end

    def stage_recorded_copy(manifest_path)
      dest_dir = File.join(Dir.mktmpdir, "images")
      figure = File.join(Dir.mktmpdir, "fig-src.svg")
      File.write(figure, "<svg/>")
      FileUtils.mkdir_p(File.dirname(manifest_path))
      ENV[manifest_env] = manifest_path
      Metanorma::Plugin::Lutaml::ExpressRemarkFigures
        .stage(figure, File.join(dest_dir, "fig.svg"))
      [figure, File.join(dest_dir, "fig.svg"), dest_dir]
    ensure
      ENV.delete(manifest_env)
    end

    def stage_and_consume(builder)
      staged = stage_recorded_copy(builder.staged_figures_manifest)
      builder.remove_staged_figure_copies
      staged
    end

    def expect_copy_gone(dest, dest_dir)
      expect(File.file?(dest)).to be(false)
      expect(File.directory?(dest_dir)).to be(false)
    end

    def expect_manifest_consumed(builder, figure)
      expect(File).not_to exist(builder.staged_figures_manifest)
      expect(File).to exist(figure)
    end

    def plant_manifest(store)
      path = File.join(store,
                       Suma::StagedCollectionBuilder::STAGED_FIGURES_MANIFEST)
      File.write(path, '{ "file": "/nonexistent/fig.svg", "directories": [] }')
      path
    end

    def builder_with_store(store)
      described_class.new(
        collection_config_path: File.join(store, "missing.yaml"),
        output_directory: File.join(store, "_site"), store_dir: store
      )
    end

    it "hands the plugin manifest to every compiling child command" do
      expect_manifest_in_command(builder_for(manifest))
    end

    it "removes the recorded copies, their empty folders and the manifest" do
      builder = builder_for(manifest)
      figure, dest, dest_dir = stage_and_consume(builder)
      expect_copy_gone(dest, dest_dir)
      expect_manifest_consumed(builder, figure)
    end

    it "consumes the manifest even when the build fails" do
      store = Dir.mktmpdir
      manifest_path = plant_manifest(store)
      expect { builder_with_store(store).build }.to raise_error(StandardError)
      expect(File.file?(manifest_path)).to be(false)
    end
  end
end
