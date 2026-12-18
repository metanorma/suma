# frozen_string_literal: true

require "spec_helper"
require "suma/collection_manifest"
require "suma/collection_graph"
require "suma/corpus_graph"

RSpec.describe Suma::CollectionGraph::Linker do
  let(:fixture_manifest) do
    File.expand_path("../../fixtures/collection_graph/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:schema_document) do
    Suma::CollectionGraph.from_manifest(fixture_manifest, urn: urn_base)
  end

  let(:doc1) do
    Suma::CollectionManifest.new(
      identifier: "doc-1", title: "Doc 1", type: "document",
      file: "docs/doc-1.adoc"
    )
  end
  let(:document) { document_graph([doc1, schema_entry("alpha_schema")]) }

  def schema_entry(id)
    entry = Suma::CollectionManifest.new(
      identifier: "schema-set", title: "Schemas", schemas_only: true,
      file: "schemas/collection.yml"
    )
    entry.schema_config = Expressir::SchemaManifest.new.tap do |config|
      config.schemas << Expressir::SchemaManifestEntry.new(
        id: id, path: "schemas/#{id}.exp",
      )
    end
    entry
  end

  def document_graph(entries)
    root = Suma::CollectionManifest.new(
      identifier: "library", title: "Library", type: "collection",
    )
    root.entry = entries
    Suma::CollectionGraph::LegacyManifestAdapter.new(root).to_graph
  end

  it "merges schema nodes and links documents to schemas" do
    graph = described_class.new(document, schema_document).to_graph

    expect(graph.node_by_id("alpha_schema")).not_to be_nil
    expect(graph.node_by_id("alpha_schema.widget")).not_to be_nil
    relation = graph.relations.find do |candidate|
      candidate.type == "document-schema" && candidate.from == "schema-set"
    end
    expect(relation.to).to eq("alpha_schema")
    expect(relation.role).to eq("schema")
    expect(graph.referenced_entities("schema-set").map(&:id))
      .to include("alpha_schema.widget")
    expect(graph.validate).to be_valid
  end

  it "keeps one schema node for documents that reference the same schema" do
    doc2 = Suma::CollectionManifest.new(
      identifier: "doc-2", title: "Doc 2", type: "document",
      file: "docs/doc-2.adoc"
    )
    entry = schema_entry("alpha_schema")
    entry2 = Suma::CollectionManifest.new(
      identifier: "schema-set-2", title: "Schemas 2", schemas_only: true,
      file: "schemas/collection.yml"
    )
    entry2.schema_config = entry.schema_config
    graph = described_class.new(
      document_graph([doc1, doc2, entry, entry2]), schema_document
    ).to_graph

    expect(graph.nodes_of_kind("schema").count { |n| n.id == "alpha_schema" })
      .to eq(1)
    incoming = graph.incoming_relations("alpha_schema").select(&:document?)
      .map(&:from)
    expect(incoming).to contain_exactly("schema-set", "schema-set-2")
  end

  it "does not duplicate attachment entries when graphs merge" do
    att = Suma::CollectionManifest.new(
      identifier: "att-1", title: "Att", attachment: true,
      file: "schema_docs/widget.html"
    )
    first = document_graph([doc1, att])
    second_root = Suma::CollectionManifest.new(
      identifier: "other", title: "Other", type: "collection",
    )
    second_root.entry = [att]
    second = Suma::CollectionGraph::LegacyManifestAdapter.new(second_root)
      .to_graph

    merged = first.merge(second)
    expect(merged.nodes.count { |n| n.id == "att-1" }).to eq(1)
    expect(merged.incoming_relations("att-1").size).to eq(2)
    expect(merged.merge(second).nodes.size).to eq(merged.nodes.size)
    expect(merged.merge(second).relations.size).to eq(merged.relations.size)
  end
end
