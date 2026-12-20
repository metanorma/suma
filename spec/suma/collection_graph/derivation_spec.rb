# frozen_string_literal: true

require "spec_helper"
require "suma/collection_graph"
require "suma/corpus_graph"

RSpec.describe Suma::CollectionGraph::Derivation do
  let(:fixture_manifest) do
    File.expand_path("../../fixtures/collection_graph/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:document) do
    Suma::CollectionGraph.from_manifest(fixture_manifest, urn: urn_base)
  end
  let(:derived) { described_class.new(document, urn: urn_base).to_graph }

  it "derives one schema-doc node per schema node, linked derived-from" do
    doc = derived.node_by_id("alpha_schema::schema-doc")

    expect(doc).not_to be_nil
    expect(doc.kind).to eq("schema-doc")
    expect(doc.identity.canonical).to eq("#{urn_base}:tech:alpha_schema/doc")
    expect(doc.payload.family).to eq("metanorma-document")
    expect(doc.payload.ref).to eq("doc_alpha_schema.xml")
    expect(doc.metadata["schema_id"]).to eq("alpha_schema")
    expect(doc.source_bindings.first.path).to eq("alpha_schema.exp")

    relation = derived.relations.find do |candidate|
      candidate.type == "derived-from" && candidate.from == doc.id
    end
    expect(relation.to).to eq("#{urn_base}:tech:alpha_schema")
    expect(relation.role).to eq("schema-doc")
    expect(derived.derived_nodes_of("alpha_schema", role: "schema-doc"))
      .to eq([doc])
  end

  it "derives one concept node per schema entity, linked derived-from" do
    concept = derived.node_by_id("alpha_schema.widget::concept")

    expect(concept).not_to be_nil
    expect(concept.kind).to eq("concept")
    expect(concept.title).to eq("widget")
    expect(concept.identity.canonical)
      .to eq("#{urn_base}:term:alpha_schema.widget")
    expect(concept.metadata["schema_id"]).to eq("alpha_schema")
    expect(concept.metadata["element"]).to eq("widget")
    expect(concept.metadata["concept_id"]).to eq("alpha_schema.widget")
    expect(concept.payload.family).to eq("glossarist")

    expect(derived.derived_nodes_of("alpha_schema.widget", role: "concept"))
      .to eq([concept])
  end

  it "derives concepts only for entity declarations" do
    concepts = derived.nodes_of_kind("concept")

    expect(concepts.map(&:id)).to contain_exactly(
      "alpha_schema.widget::concept",
      "beta_schema.beta_widget::concept",
    )
  end

  it "keeps the derived graph valid and serializable" do
    expect(derived.validate).to be_valid
    expect(derived.validate.diagnostics).to be_empty

    reloaded = Suma::CollectionGraph::GraphDocument.from_yaml(derived.to_yaml)
    expect(reloaded.to_yaml).to eq(derived.to_yaml)
    expect(reloaded.node_by_id("alpha_schema.widget::concept")
      .metadata["concept_id"]).to eq("alpha_schema.widget")
  end

  it "works without a URN base" do
    plain = described_class.new(
      Suma::CollectionGraph.from_manifest(fixture_manifest),
    ).to_graph

    expect(plain.node_by_id("alpha_schema::schema-doc").identity.canonical)
      .to eq("alpha_schema/doc")
    expect(plain.node_by_id("alpha_schema.widget::concept")
      .identity.canonical).to eq("alpha_schema.widget#concept")
  end

  it "skips the concept layer when concepts is false" do
    graph = described_class.new(document, urn: urn_base, concepts: false)
      .to_graph

    expect(graph.nodes_of_kind("concept")).to be_empty
    expect(graph.nodes_of_kind("schema-doc").size).to eq(2)
  end
end
