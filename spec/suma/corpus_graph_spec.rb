# frozen_string_literal: true

require "spec_helper"
require "suma/corpus_graph"

RSpec.describe Suma::CorpusGraph do
  subject(:graph) { described_class.from_manifest(manifest) }

  let(:manifest) do
    File.expand_path("../fixtures/closure/schemas.yaml", __dir__)
  end

  describe ".from_manifest" do
    it "indexes every schema by normalized id" do
      expect(graph.schema_ids).to contain_exactly(
        "ap_gizmo_arm", "ap_gizmo_mim", "gizmo_arm", "widget_schema",
        "broken_schema"
      )
    end
  end

  describe "interface visibility (ISO 10303-11 13.3)" do
    let(:cascade_manifest) do
      File.expand_path("../fixtures/closure/interface_cascade/schemas.yaml",
                       __dir__)
    end
    let(:cascade_graph) { described_class.from_manifest(cascade_manifest) }

    it "cascades visibility through unrestricted USE chains" do
      expect(cascade_graph.element_visible?("c_schema", "thing")).to be(true)
      expect(cascade_graph.element_visible?("c_schema", "other_thing"))
        .to be(true)
    end

    it "limits a named USE to the named items" do
      expect(cascade_graph.element_visible?("d_schema", "thing")).to be(true)
      expect(cascade_graph.element_visible?("d_schema", "other_thing"))
        .to be(false)
    end

    it "applies USE renames to the visible name" do
      expect(cascade_graph.element_visible?("g_schema", "renamed_thing"))
        .to be(true)
      expect(cascade_graph.element_visible?("g_schema", "thing")).to be(false)
    end

    it "cascades across circular USE interfaces" do
      expect(cascade_graph.element_visible?("x_schema", "y_thing")).to be(true)
      expect(cascade_graph.element_visible?("y_schema", "thing")).to be(true)
    end

    it "resolves chains that pass through the cycle" do
      expect(cascade_graph.element_visible?("w_schema", "thing")).to be(true)
      expect(cascade_graph.element_visible?("w_schema", "y_thing")).to be(true)
    end

    it "exposes declarations through an unnamed REFERENCE without cascade" do
      expect(cascade_graph.element_visible?("e_schema", "thing")).to be(true)
      expect(cascade_graph.element_visible?("e_schema", "other_thing"))
        .to be(true)
    end
  end

  describe "#schema_exists?" do
    it "is case-insensitive" do
      expect(graph.schema_exists?("GIZMO_ARM")).to be(true)
      expect(graph.schema_exists?("no_such_schema")).to be(false)
    end
  end

  describe "#element_visible?" do
    it "sees elements declared in the same schema" do
      expect(graph.element_visible?("gizmo_arm", "gizmo")).to be(true)
      expect(graph.element_visible?("gizmo_arm", "gizmo_state")).to be(true)
    end

    it "sees elements of schemas reached through USE FROM" do
      # ap_gizmo_arm USE FROM widget_schema + gizmo_arm
      expect(graph.element_visible?("ap_gizmo_arm", "widget")).to be(true)
      expect(graph.element_visible?("ap_gizmo_arm", "calibrated_gizmo"))
        .to be(true)
    end

    it "does not see elements outside the schema and its interfaces" do
      expect(graph.element_visible?("widget_schema", "gizmo")).to be(false)
    end

    it "is false for unknown schemas" do
      expect(graph.element_visible?("nope", "widget")).to be(false)
    end
  end

  describe "#interface_targets" do
    it "lists normalized USE/REFERENCE targets" do
      expect(graph.interface_targets("ap_gizmo_mim"))
        .to contain_exactly("ap_gizmo_arm", "gizmo_arm")
    end

    it "is empty for schemas without interfaces" do
      expect(graph.interface_targets("widget_schema")).to eq([])
    end
  end

  describe "#dependency_closure" do
    it "returns the transitive interface closure" do
      expect(graph.dependency_closure("ap_gizmo_mim"))
        .to contain_exactly("ap_gizmo_arm", "gizmo_arm", "widget_schema")
    end

    it "is empty for a schema with no interfaces" do
      expect(graph.dependency_closure("widget_schema")).to eq([])
    end
  end

  describe "#dependents_of" do
    it "finds the reverse transitive closure" do
      expect(graph.dependents_of("widget_schema"))
        .to contain_exactly("ap_gizmo_arm", "ap_gizmo_mim")
    end

    it "is empty when nothing depends on the schema" do
      expect(graph.dependents_of("broken_schema")).to eq([])
    end
  end

  describe "declaration and interface metadata" do
    it "exposes declared elements in declaration order with kinds" do
      elements = graph.schema_elements("ap_gizmo_arm")

      expect(elements.map { |element| [element.id, element.kind] })
        .to eq([["ap_gizmo", "entity"]])
      record = graph.schema_record("ap_gizmo_arm")
      expect(record.id).to eq("ap_gizmo_arm")
      expect(record.normalized_id).to eq("ap_gizmo_arm")
      expect(graph.schema_source_path("ap_gizmo_arm")).to end_with(
        "ap_publication/schemas/applications/ap_gizmo/ap_gizmo_arm.exp",
      )
    end

    it "exposes interface edges with items and renames" do
      manifest = File.expand_path(
        "../fixtures/closure/interface_cascade/schemas.yaml", __dir__
      )
      cascade = described_class.from_manifest(manifest)
      edge = cascade.interface_edges("g_schema").first

      expect([edge.kind, edge.target, edge.items]).to eq(
        ["USE", "a_schema", ["renamed_thing"]],
      )
      expect(edge.renames).to eq("renamed_thing" => "thing")
    end
  end
end
