# frozen_string_literal: true

require "spec_helper"
require "suma/collection_manifest"
require "suma/collection_graph"

RSpec.describe Suma::CollectionGraph::LegacyManifestAdapter do
  let(:root_entry) do
    Suma::CollectionManifest.new(
      identifier: "library",
      title: "Library",
      type: "collection",
      level: "collection",
    )
  end
  let(:document_entry) do
    Suma::CollectionManifest.new(
      identifier: "doc-1",
      title: "Document 1",
      type: "document",
      file: "docs/doc-1.adoc",
    )
  end
  let(:attachment_entry) do
    Suma::CollectionManifest.new(
      identifier: "att-1",
      title: "Schema doc",
      attachment: true,
      file: "schema_docs/widget.html",
    )
  end
  let(:schema_entry) do
    entry = Suma::CollectionManifest.new(
      identifier: "schema-set",
      title: "Schemas",
      schemas_only: true,
      file: "schemas/collection.yml",
    )
    entry.schema_config = Expressir::SchemaManifest.new.tap do |config|
      config.schemas << Expressir::SchemaManifestEntry.new(
        id: "alpha_schema", path: "schemas/alpha_schema.exp",
      )
    end
    entry
  end
  let(:manifest) do
    root_entry.entry = [document_entry, attachment_entry, schema_entry]
    root_entry
  end
  let(:document) do
    described_class.new(manifest, root: "/repo").to_graph
  end

  it "lowers manifest entries into typed nodes with metadata" do
    library = document.node_by_id("library")
    doc = document.node_by_id("doc-1")
    attachment = document.node_by_id("att-1")
    schema_set = document.node_by_id("schema-set")

    expect(library.kind).to eq("publication")
    expect(doc.kind).to eq("document")
    expect(attachment.kind).to eq("attachment")
    expect(doc.identity.canonical).to eq("doc-1")
    expect(doc.metadata["type"]).to eq("document")
    expect(doc.metadata["file"]).to eq("docs/doc-1.adoc")
    expect(attachment.metadata["attachment"]).to be(true)
    expect(schema_set.metadata["schemas_only"]).to be(true)
    expect(schema_set.metadata["schema_ids"]).to eq(["alpha_schema"])
    expect(doc.source_bindings.first.adapter).to eq("collection-manifest")
    expect(doc.source_bindings.first.path).to eq("docs/doc-1.adoc")
    expect(doc.payload.family).to eq("metanorma-document")
  end

  it "emits ordered containment and attachment-of relations" do
    expect(document.relations.map do |relation|
      [relation.type, relation.from, relation.to, relation.order, relation.role]
    end).to eq([
                 ["contains", "library", "doc-1", 1, "member"],
                 ["contains", "library", "att-1", 2, "attachment"],
                 ["attachment-of", "att-1", "library", nil, "attachment"],
                 ["contains", "library", "schema-set", 3, "member"],
               ])
  end

  it "produces a valid and serializable graph document" do
    expect(document.validate).to be_valid
    reloaded = Suma::CollectionGraph::GraphDocument.from_yaml(document.to_yaml)

    expect(reloaded.to_yaml).to eq(document.to_yaml)
    expect(reloaded.resolve("att-1").kind).to eq("attachment")
  end

  it "derives an id from the title when the identifier is missing" do
    entry = Suma::CollectionManifest.new(title: "My Document", identifier: "")
    graph = described_class.new(entry).to_graph
    node = graph.node_by_id("my-document")

    expect(node).not_to be_nil
    expect(node.title).to eq("My Document")
    expect(node.identity.canonical).to eq("my-document")
    expect(graph.validate).to be_valid
  end
end
