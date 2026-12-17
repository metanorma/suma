# frozen_string_literal: true

require "spec_helper"
require "suma/collection_graph"
require "suma/corpus_graph"

RSpec.describe Suma::CollectionGraph::CorpusGraphAdapter do
  let(:fixture_manifest) do
    File.expand_path("../../fixtures/collection_graph/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:fixture_corpus) { Suma::CorpusGraph.from_manifest(fixture_manifest) }
  let(:document) do
    described_class.new(
      fixture_corpus,
      urn: urn_base,
      manifest_file: fixture_manifest,
    ).to_graph
  end

  describe "module entry points" do
    it "builds a graph document from a manifest" do
      graph = Suma::CollectionGraph.from_manifest(fixture_manifest)

      expect(graph).to be_a(Suma::CollectionGraph::GraphDocument)
      expect(graph.node_by_id("alpha_schema").kind).to eq("schema")
    end

    it "builds a graph document from an existing CorpusGraph" do
      graph = Suma::CollectionGraph.from_corpus_graph(fixture_corpus,
                                                      urn: urn_base)

      expect(graph.resolve("alpha_schema").identity.canonical)
        .to eq("#{urn_base}:tech:alpha_schema")
    end
  end

  describe "schema nodes and declared elements" do
    it "builds schema nodes with stable identity, metadata and provenance" do
      schema = document.node_by_id("alpha_schema")

      expect(schema.kind).to eq("schema")
      expect(schema.title).to eq("alpha_schema")
      expect(schema.identity.canonical)
        .to eq("#{urn_base}:tech:alpha_schema")
      expect(schema.identity.content_hash).to start_with("sha256:")
      expect(schema.metadata["declared_element_count"]).to eq(5)
      expect(schema.source_bindings.first.adapter).to eq("corpus-graph")
      expect(schema.source_bindings.first.path).to eq("alpha_schema.exp")
      expect(schema.source_bindings.first.root)
        .to eq(File.dirname(fixture_manifest))
      expect(schema.payload.family).to eq("expressir")
      expect(document.metadata["domain"]).to eq("iso-10303-schema")
      expect(document.metadata["schema_count"]).to eq(2)
      expect(document.metadata["element_count"]).to eq(6)
    end

    it "emits entity, type, function, rule and constant nodes" do
      kinds = document.nodes.reject { |node| node.kind == "schema" }
        .map(&:kind)

      expect(kinds).to contain_exactly(
        "schema-constant", "schema-type", "schema-entity",
        "schema-function", "schema-rule", "schema-entity"
      )
      widget = document.resolve("alpha_schema.widget")
      expect(widget.kind).to eq("schema-entity")
      expect(widget.title).to eq("widget")
      expect(widget.identity.canonical)
        .to eq("#{urn_base}:tech:alpha_schema.widget")
      expect(widget.metadata["element_kind"]).to eq("entity")
      expect(widget.metadata["schema_id"]).to eq("alpha_schema")
      expect(widget.metadata["order"]).to eq(3)
      expect(widget.payload.family).to eq("expressir")
    end

    it "orders containment relations by declaration order" do
      relations = document.relations.select do |relation|
        relation.type == "contains" && relation.from == "alpha_schema"
      end

      expect(relations.map do |relation|
        [relation.to, relation.order, relation.role]
      end).to eq([
                   ["alpha_schema.max_count", 1, "declaration"],
                   ["alpha_schema.label", 2, "declaration"],
                   ["alpha_schema.widget", 3, "declaration"],
                   ["alpha_schema.measure", 4, "declaration"],
                   ["alpha_schema.widget_rule", 5, "declaration"],
                 ])
      expect(document.contained_elements("alpha_schema").map(&:id)).to eq(
        %w[alpha_schema.max_count alpha_schema.label alpha_schema.widget
           alpha_schema.measure alpha_schema.widget_rule],
      )
    end
  end

  describe "interface relations" do
    it "emits USE and REFERENCE relations with items and order" do
      relations = document.relations.select do |relation|
        relation.from == "beta_schema" && relation.interface?
      end

      expect(relations.map do |relation|
        [relation.type, relation.to, relation.order, relation.role,
         relation.metadata]
      end).to eq([
                   ["schema-use", "alpha_schema", 1, "use",
                    { "interface_kind" => "USE", "items" => ["widget"] }],
                   ["schema-reference", "alpha_schema", 2, "reference",
                    { "interface_kind" => "REFERENCE", "items" => ["label"] }],
                 ])
    end

    it "preserves USE rename metadata from the corpus" do
      cascade_manifest = File.expand_path(
        "../../fixtures/closure/interface_cascade/schemas.yaml", __dir__
      )
      cascade = described_class.from_manifest(cascade_manifest)
      relation = cascade.relations.find do |candidate|
        candidate.from == "g_schema" && candidate.type == "schema-use"
      end

      expect(relation.to).to eq("a_schema")
      expect(relation.metadata).to eq(
        "interface_kind" => "USE",
        "items" => ["renamed_thing"],
        "renames" => { "renamed_thing" => "thing" },
      )
    end
  end

  describe "identity and closure parity with Suma::CorpusGraph" do
    let(:fixtures) do
      [
        File.expand_path("../../fixtures/closure/schemas.yaml", __dir__),
        File.expand_path(
          "../../fixtures/closure/interface_cascade/schemas.yaml", __dir__
        ),
      ]
    end

    it "matches interface targets, closures and dependents" do
      fixtures.each do |manifest|
        corpus = Suma::CorpusGraph.from_manifest(manifest)
        graph = described_class.new(corpus, manifest_file: manifest).to_graph

        corpus.schema_ids.each do |schema_id|
          expect(graph.interface_targets(schema_id))
            .to eq(corpus.interface_targets(schema_id))
          expect(graph.dependency_closure(schema_id))
            .to eq(corpus.dependency_closure(schema_id))
          expect(graph.dependents_of(schema_id))
            .to eq(corpus.dependents_of(schema_id))
        end
      end
    end

    it "matches declared elements and kinds for every schema" do
      fixtures.each do |manifest|
        corpus = Suma::CorpusGraph.from_manifest(manifest)
        graph = described_class.new(corpus, manifest_file: manifest).to_graph

        corpus.schema_ids.each do |schema_id|
          expected = corpus.schema_elements(schema_id).map do |element|
            ["#{schema_id}.#{element.id.downcase}", element.id, element.kind]
          end
          actual = graph.contained_elements(schema_id).map do |node|
            [node.id, node.title, node.metadata["element_kind"]]
          end
          expect(actual).to eq(expected)
        end
      end
    end

    it "uses declared casing for canonical identity and resolves aliases" do
      manifest = File.expand_path(
        "../../fixtures/extract_terms/schemas-chain.yml", __dir__
      )
      corpus = Suma::CorpusGraph.from_manifest(manifest)
      graph = described_class.new(corpus, urn: urn_base).to_graph
      schema = graph.node_by_id("middle_arm")

      expect(schema.title).to eq("Middle_arm")
      expect(schema.identity.canonical)
        .to eq("#{urn_base}:tech:Middle_arm")
      expect(graph.resolve("Middle_arm")).to be(schema)

      element = graph.resolve("middle_arm.middle_kind")
      expect(element.title).to eq("middle_kind")
      expect(element.identity.canonical)
        .to eq("#{urn_base}:tech:Middle_arm.middle_kind")
      expect(graph.resolve_all("#{urn_base}:tech:Middle_arm.middle_kind"))
        .to eq([element])
    end
  end

  describe "graph document validity" do
    it "returns a valid document for a closed schema corpus" do
      manifest = File.expand_path(
        "../../fixtures/ap_publication/schemas.yaml", __dir__
      )
      graph = described_class.from_manifest(manifest)

      expect(graph.validate).to be_valid
      expect(graph.validate.diagnostics).to be_empty
      expect(graph.valid?).to be(true)
    end

    it "reports unresolved interface targets" do
      manifest = File.expand_path(
        "../../fixtures/closure/schemas.yaml", __dir__
      )
      graph = described_class.from_manifest(manifest)
      validation = graph.validate

      expect(validation).not_to be_valid
      finding = validation.diagnostics.find do |diagnostic|
        diagnostic.code == "unresolved_relation_target"
      end
      expect(finding).not_to be_nil
      expect(finding.details["reference"]).to eq("missing_interface")
      expect(finding.details["endpoint"]).to eq("to")
    end

    it "reports structural cycles in the graph model" do
      collection = Suma::CollectionGraph
      nodes = %w[a b].map do |id|
        collection::Node.new(
          id: id, kind: "schema", title: id,
          identity: collection::Identity.new(canonical: id)
        )
      end
      graph = collection::GraphDocument.new(
        nodes: nodes,
        relations: [
          collection::Relation.new(type: "contains", from: "a", to: "b",
                                   order: 1),
          collection::Relation.new(type: "contains", from: "b", to: "a",
                                   order: 1),
        ],
      )

      expect(graph.validate.error_codes).to include("structural_cycle")
    end

    it "reports duplicate node identities" do
      collection = Suma::CollectionGraph
      nodes = %w[a b].map do |id|
        collection::Node.new(
          id: id, kind: "schema", title: id,
          identity: collection::Identity.new(canonical: "urn:shared")
        )
      end
      graph = collection::GraphDocument.new(nodes: nodes)

      expect(graph.validate.error_codes).to include("duplicate_identity")
    end
  end

  describe "serialization round-trip" do
    it "round-trips the graph document through YAML" do
      yaml = document.to_yaml
      reloaded = Suma::CollectionGraph::GraphDocument.from_yaml(yaml)

      expect(reloaded.schema_version).to eq("1")
      expect(reloaded.to_yaml).to eq(yaml)
      expect(reloaded.nodes.map(&:id)).to eq(document.nodes.map(&:id))
      expect(reloaded.metadata).to eq(document.metadata)
      interface = reloaded.relations.find do |relation|
        relation.type == "schema-use"
      end
      expect(interface.metadata).to eq(
        "interface_kind" => "USE",
        "items" => ["widget"],
      )
    end

    it "round-trips the graph document through JSON" do
      json = document.to_json
      reloaded = Suma::CollectionGraph::GraphDocument.from_json(json)

      expect(reloaded.to_json).to eq(json)
      expect(reloaded.resolve("alpha_schema.widget").kind)
        .to eq("schema-entity")
      expect(reloaded.dependency_closure("beta_schema"))
        .to eq(["alpha_schema"])
    end
  end

  describe "derivation relations" do
    it "adds a derived node and its derived-from relation" do
      collection = Suma::CollectionGraph
      source = document.resolve("alpha_schema.widget")
      concept = collection::Node.new(
        id: "concept.widget",
        kind: "concept",
        title: "Widget concept",
        identity: collection::Identity.new(
          canonical: "urn:example:concept:widget",
        ),
      )
      document.add_derived_node(concept, from: source.canonical_id,
                                         role: "concept")
      relation = document.relations.find do |candidate|
        candidate.type == "derived-from" && candidate.from == "concept.widget"
      end

      expect(relation.to).to eq(source.canonical_id)
      expect(relation.role).to eq("concept")
      expect(document.resolve("urn:example:concept:widget")).to be(concept)
      expect(document.validate).to be_valid
    end
  end
end
