# frozen_string_literal: true

require "spec_helper"
require "suma/collection_manifest"
require "suma/collection_graph"
require "suma/corpus_graph"

RSpec.describe Suma::CollectionGraph::GraphDocument do
  let(:fixture_manifest) do
    File.expand_path("../../fixtures/collection_graph/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:graph) do
    corpus = Suma::CorpusGraph.from_manifest(fixture_manifest)
    Suma::CollectionGraph.build_collection(collection_manifest, corpus,
                                           urn: urn_base)
  end

  def collection_manifest
    entry = Suma::CollectionManifest.new(
      identifier: "schema-set", title: "Schemas", schemas_only: true,
      file: "schemas/collection.yml"
    )
    entry.schema_config = Expressir::SchemaManifest.new.tap do |config|
      config.schemas << Expressir::SchemaManifestEntry.new(
        id: "alpha_schema", path: "alpha_schema.exp",
      )
      config.schemas << Expressir::SchemaManifestEntry.new(
        id: "beta_schema", path: "beta_schema.exp",
      )
    end
    root = Suma::CollectionManifest.new(
      identifier: "library", title: "Library", type: "collection",
    )
    root.entry = [entry]
    root
  end

  def cyclic_graph
    collection = Suma::CollectionGraph
    nodes = %w[a b].map do |id|
      collection::Node.new(
        id: id, kind: "schema", title: id,
        identity: collection::Identity.new(canonical: id)
      )
    end
    collection::GraphDocument.new(
      nodes: nodes,
      relations: [
        collection::Relation.new(type: "contains", from: "a", to: "b",
                                 order: 1),
        collection::Relation.new(type: "contains", from: "b", to: "a",
                                 order: 1),
      ],
    )
  end

  describe "closure" do
    it "is closed for a valid schema corpus" do
      expect(graph.closed?).to be(true)
      expect(graph.closure_violations).to eq([])
    end

    it "reports unresolved relation endpoints as closure violations" do
      manifest = File.expand_path("../../fixtures/closure/schemas.yaml",
                                  __dir__)
      closure = Suma::CollectionGraph.from_manifest(manifest)

      expect(closure.closed?).to be(false)
      expect(closure.closure_violations.map(&:code))
        .to include("unresolved_relation_target")
    end
  end

  describe "change impact" do
    it "lists dependent schemas, derived layers and documents invalidated " \
       "by a schema change" do
      impact = graph.change_impact("alpha_schema")

      expect(impact["changed"]).to eq("alpha_schema")
      expect(impact["affected_schemas"]).to eq(["beta_schema"])
      expect(impact["affected_elements"]).to eq(["beta_schema.beta_widget"])
      expect(impact["affected_concepts"])
        .to eq(["beta_schema.beta_widget::concept"])
      expect(impact["affected_schema_docs"]).to eq(["beta_schema::schema-doc"])
      expect(impact["affected_documents"]).to eq(["schema-set"])
      expect(impact["invalidated_nodes"]).to include(
        "alpha_schema", "beta_schema", "beta_schema.beta_widget",
        "beta_schema.beta_widget::concept", "beta_schema::schema-doc",
        "schema-set"
      )
      expect(graph.invalidated_nodes("alpha_schema"))
        .to eq(impact["invalidated_nodes"])
    end

    it "includes the changed element and its derived concept" do
      impact = graph.change_impact("alpha_schema.widget")

      expect(impact["changed"]).to eq("alpha_schema.widget")
      expect(impact["affected_schemas"]).to eq(["beta_schema"])
      expect(impact["invalidated_nodes"]).to include(
        "alpha_schema.widget", "alpha_schema.widget::concept", "beta_schema"
      )
    end

    it "returns an empty impact for an unknown reference" do
      impact = graph.change_impact("does_not_exist")

      expect(impact["changed"]).to eq("does_not_exist")
      expect(impact["affected_schemas"]).to eq([])
      expect(impact["invalidated_nodes"]).to eq(["does_not_exist"])
    end
  end

  describe "diagnostics attached to contextual graph nodes" do
    def finding(subject)
      Suma::CollectionGraph::Diagnostic.new(
        code: "TEST_1", severity: "error", message: "bad declaration",
        subject: subject
      )
    end

    it "attaches a diagnostic to the node its subject resolves to" do
      diag = finding("alpha_schema.widget")
      graph.attach_diagnostic("alpha_schema.widget", diag)

      expect(graph.node_by_id("alpha_schema.widget").diagnostics)
        .to eq([diag])
      expect(graph.diagnostics_for("alpha_schema.widget")).to eq([diag])
      expect(graph.diagnostics).to eq([])
      expect(graph.all_diagnostics).to eq([diag])
    end

    it "keeps an unresolvable subject on the graph-level diagnostics" do
      diag = finding("ghost")
      graph.attach_diagnostic("ghost", diag)

      expect(graph.diagnostics).to eq([diag])
      expect(graph.diagnostics_for("ghost")).to eq([diag])
      expect(graph.all_diagnostics).to eq([diag])
    end

    it "is idempotent for an identical finding" do
      graph.attach_diagnostic("alpha_schema.widget",
                              finding("alpha_schema.widget"))
      graph.attach_diagnostic("alpha_schema.widget",
                              finding("alpha_schema.widget"))

      expect(graph.node_by_id("alpha_schema.widget").diagnostics.size).to eq(1)
    end

    it "attaches validation findings to the nodes they concern" do
      cycle = cyclic_graph
      cycle.validate(attach: true)

      expect(cycle.node_by_id("a").diagnostics.map(&:code))
        .to include("structural_cycle")
    end

    it "serializes node diagnostics through YAML" do
      graph.attach_diagnostic("alpha_schema", finding("alpha_schema"))
      reloaded = described_class.from_yaml(graph.to_yaml)

      expect(reloaded.node_by_id("alpha_schema").diagnostics.size).to eq(1)
      expect(reloaded.node_by_id("alpha_schema").diagnostics.first.code)
        .to eq("TEST_1")
    end
  end

  describe "lookup index invalidation" do
    def node(id, kind = "schema")
      Suma::CollectionGraph::Node.new(
        id: id, kind: kind, title: id,
        identity: Suma::CollectionGraph::Identity.new(
          canonical: "urn:test:tech:#{id}",
        )
      )
    end

    def relation(from, to)
      Suma::CollectionGraph::Relation.new(
        type: "schema-use", from: from, to: to, order: 1, role: "use",
      )
    end

    it "sees nodes added after a lookup has built the index" do
      doc = described_class.new
      doc.add_node(node("first"))
      expect(doc.resolve("first")).not_to be_nil

      doc.add_node(node("second"))
      expect(doc.resolve("second").id).to eq("second")
      expect(doc.nodes_of_kind("schema").map(&:id)).to include("second")
      expect(doc.node_by_id("second").id).to eq("second")
    end

    it "sees relations added after a relation lookup" do
      doc = described_class.new
      doc.add_node(node("a"))
      doc.add_node(node("b"))
      expect(doc.incoming_relations("b")).to be_empty
      expect(doc.outgoing_relations("a")).to be_empty

      doc.add_relation(relation("a", "b"))
      expect(doc.incoming_relations("b").map(&:from)).to eq(["a"])
      expect(doc.outgoing_relations("a").map(&:to)).to eq(["b"])
      expect(doc.contained_elements("a")).to be_empty
      expect(doc.interface_targets("a")).to eq(["b"])
      expect(doc.dependents_of("b")).to eq(["a"])
    end

    it "recomputes closure after interface relations are added" do
      doc = described_class.new
      %w[a b c].each { |id| doc.add_node(node(id)) }
      doc.add_relation(relation("b", "a"))
      expect(doc.dependents_of("a")).to eq(["b"])

      doc.add_relation(relation("c", "b"))
      expect(doc.dependents_of("a")).to eq(%w[b c])
      expect(doc.dependency_closure("c")).to eq(%w[b a])
    end
  end
end
