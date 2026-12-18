# frozen_string_literal: true

require "spec_helper"
require "suma/collection_graph"
require "suma/corpus_graph"

RSpec.describe Suma::CollectionGraph::Views do
  let(:fixture_manifest) do
    File.expand_path("../../fixtures/collection_graph/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:graph) do
    Suma::CollectionGraph.derive(
      Suma::CollectionGraph.from_manifest(fixture_manifest, urn: urn_base),
      urn: urn_base,
    )
  end

  describe Suma::CollectionGraph::Views::UrnIndex do
    subject(:index) { described_class.new(graph) }

    it "resolves URNs to nodes" do
      expect(index.resolve("#{urn_base}:tech:alpha_schema").id)
        .to eq("alpha_schema")
      expect(index.resolve("#{urn_base}:term:alpha_schema.widget").id)
        .to eq("alpha_schema.widget::concept")
      expect(index.include?("#{urn_base}:tech:missing")).to be(false)
    end

    it "lists the URN-addressed artifacts of the graph" do
      artifacts = index.artifacts

      expect(artifacts.keys).to include(
        "#{urn_base}:tech:alpha_schema",
        "#{urn_base}:tech:alpha_schema.widget",
        "#{urn_base}:term:alpha_schema.widget",
        "#{urn_base}:tech:alpha_schema/doc",
      )
      expect(artifacts["#{urn_base}:term:alpha_schema.widget"]).to eq(
        "urn" => "#{urn_base}:term:alpha_schema.widget",
        "node_id" => "alpha_schema.widget::concept",
        "kind" => "concept",
        "title" => "widget",
      )
    end
  end

  describe Suma::CollectionGraph::Views::Vocabulary do
    subject(:vocabulary) { described_class.new(graph) }

    it "lists concept entries derived from schema entities" do
      expect(vocabulary.entries).to contain_exactly(
        {
          "urn" => "#{urn_base}:term:alpha_schema.widget",
          "id" => "alpha_schema.widget",
          "label" => "widget",
          "schema" => "alpha_schema",
          "entity" => "widget",
        },
        {
          "urn" => "#{urn_base}:term:beta_schema.beta_widget",
          "id" => "beta_schema.beta_widget",
          "label" => "beta_widget",
          "schema" => "beta_schema",
          "entity" => "beta_widget",
        },
      )
    end

    it "finds the concept for a schema entity" do
      expect(vocabulary.concept_for("alpha_schema.widget").id)
        .to eq("alpha_schema.widget::concept")
    end
  end

  describe Suma::CollectionGraph::Views::Register do
    subject(:register) { described_class.new(document) }

    let(:collection) { Suma::CollectionGraph }
    let(:document) do
      collection::GraphDocument.new(nodes: [
                                      schema_node("topology",
                                                  "r/resources/topology.exp"),
                                      schema_node("activity_arm", "x.exp"),
                                      schema_node("core",
                                                  "r/core_model/core.exp"),
                                      schema_node("misc", "misc.exp"),
                                    ])
    end

    def schema_node(id, path)
      collection::Node.new(
        id: id, kind: "schema", title: id,
        identity: collection::Identity.new(canonical: id),
        source_bindings: [collection::SourceBinding.new(path: path)],
        metadata: { "schema_id" => id }
      )
    end

    it "groups schemas into ordered profile categories" do
      sections = register.sections

      expect(sections.map { |s| s["id"] }).to eq(
        %w[resources modules core_model other],
      )
      expect(sections.first["schemas"].map { |s| s["id"] }).to eq(["topology"])
      expect(sections.find { |s| s["id"] == "modules" }["schemas"]
        .map { |s| s["id"] }).to eq(["activity_arm"])
    end
  end
end
