# frozen_string_literal: true

require "spec_helper"
require "json"
require "suma/json_schema_projection"

# Projection documents are asserted both structurally (mapping rules) and
# byte-for-byte against checked-in golden fixtures.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers

RSpec.describe Suma::JsonSchemaProjection do
  let(:fixtures_root) do
    File.expand_path("../fixtures/jsonschema", __dir__)
  end
  let(:ap_manifest) do
    File.expand_path("../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:owl_manifest) do
    File.expand_path("../fixtures/owl/schemas.yaml", __dir__)
  end
  let(:ifc_manifest) do
    File.expand_path("../fixtures/ifc/schemas.yaml", __dir__)
  end
  let(:rich_manifest) { File.join(fixtures_root, "schemas.yaml") }
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  def projection(manifest, urn = urn_base)
    described_class.new(manifest, urn: urn)
  end

  def golden(*parts)
    File.read(File.join(fixtures_root, *parts))
  end

  def deep_copy(value)
    JSON.parse(JSON.generate(value))
  end

  describe "per-schema documents" do
    subject(:ap) { projection(ap_manifest) }

    it "roots the document at dialect, schema URN, title, and $defs" do
      document = ap.document("gizmo_arm")

      expect(document).to include(
        "$schema" => Suma::JsonSchemaProjection::SCHEMA_DIALECT,
        "$id" => "#{urn_base}:tech:gizmo_arm",
        "title" => "gizmo_arm",
      )
      expect(document["$defs"].keys).to eq(
        %w[calibrated_gizmo gizmo gizmo_state],
      )
    end

    it "defaults the URN base to urn:suma" do
      defaulted = described_class.new(ap_manifest)

      expect(defaulted.document("gizmo_arm")["$id"])
        .to eq("urn:suma:tech:gizmo_arm")
    end

    it "references supertypes and attributes across schema $ids" do
      document = ap.document("ap_gizmo_mim")
      mapping = document.fetch("$defs").fetch("ap_gizmo_mapping")

      expect(mapping["allOf"]).to eq(
        [
          {
            "$ref" => "#{urn_base}:tech:ap_gizmo_arm#/$defs/ap_gizmo",
          },
        ],
      )
      expect(mapping.dig("properties", "mapped")).to eq(
        "$ref" => "#{urn_base}:tech:gizmo_arm#/$defs/calibrated_gizmo",
      )
      expect(mapping["required"]).to eq(["mapped"])
      expect(mapping["unevaluatedProperties"]).to be(false)
    end

    it "keeps entities extended by SUBTYPE OF open" do
      ap_gizmo = ap.document("ap_gizmo_arm").fetch("$defs")
        .fetch("ap_gizmo")

      expect(ap_gizmo).not_to have_key("additionalProperties")
      expect(ap_gizmo).not_to have_key("unevaluatedProperties")
      expect(ap_gizmo["properties"].keys).to eq(%w[base state])
      expect(ap_gizmo["required"]).to eq(%w[base state])
    end

    it "closes isolated entities with additionalProperties" do
      widget = ap.document("widget_schema").fetch("$defs").fetch("widget")

      expect(widget["additionalProperties"]).to be(false)
      expect(widget).not_to have_key("unevaluatedProperties")
      expect(widget.dig("properties", "label")).to eq(
        "$ref" => "#/$defs/widget_name",
      )
    end

    it "matches the checked-in ap_publication goldens byte-for-byte" do
      ap.schema_ids.each do |schema_id|
        expect(Suma::CanonicalJson.dump(ap.document(schema_id)))
          .to eq(golden("ap_publication",
                        "#{schema_id}.jsonschema.json"))
      end
      expect(Suma::CanonicalJson.dump(ap.corpus_document))
        .to eq(golden("ap_publication", "corpus.jsonschema.json"))
    end

    it "is byte-stable across independent runs" do
      first = Suma::CanonicalJson.dump(ap.document("ap_gizmo_mim"))
      second = Suma::CanonicalJson.dump(
        projection(ap_manifest).document("ap_gizmo_mim"),
      )

      expect(first).to eq(second)
    end
  end

  describe "combined corpus document" do
    subject(:ap) { projection(ap_manifest) }

    it "embeds every schema as a resource under its $id" do
      corpus = ap.corpus_document

      expect(corpus).to include(
        "$schema" => Suma::JsonSchemaProjection::SCHEMA_DIALECT,
        "$id" => "#{urn_base}:tech",
        "title" => "EXPRESS corpus",
      )
      expect(corpus["$defs"].keys)
        .to eq(%w[ap_gizmo_arm ap_gizmo_mim gizmo_arm widget_schema])
      resource = corpus["$defs"].fetch("ap_gizmo_mim")
      expect(resource["$id"]).to eq("#{urn_base}:tech:ap_gizmo_mim")
      expect(resource["$defs"].keys).to eq(["ap_gizmo_mapping"])
      expect(resource.dig("$defs", "ap_gizmo_mapping", "allOf"))
        .to eq(
          [
            {
              "$ref" =>
                "#{urn_base}:tech:ap_gizmo_arm#/$defs/ap_gizmo",
            },
          ],
        )
    end

    it "has no structural problems across all schemas" do
      expect(ap.validate).to eq([])
    end
  end

  describe "type and aggregate mapping" do
    subject(:rich) do
      projection(rich_manifest, "urn:example:rich")
    end

    it "maps SELECT, ENUMERATION, aliases, and string bounds" do
      defs = rich.document("rich_schema").fetch("$defs")

      expect(defs["shape_select"]["oneOf"]).to eq(
        [
          { "$ref" => "#/$defs/code_alias" },
          { "$ref" => "#/$defs/item" },
        ],
      )
      expect(defs["code_alias"]).to eq("$ref" => "#/$defs/code")
      expect(defs["code"]).to eq("type" => "string", "maxLength" => 8)
      expect(defs["fixed_code"]).to eq(
        "type" => "string", "minLength" => 4, "maxLength" => 4,
      )
      expect(defs["score"]).to eq(
        "type" => "number",
        "description" => "WHERE non_negative: SELF >= 0.0;",
      )
    end

    it "maps aggregate bounds and uniqueness" do
      defs = rich.document("rich_schema").fetch("$defs")

      expect(defs["code_list"]).to eq(
        {
          "type" => "array",
          "items" => { "$ref" => "#/$defs/code" },
          "minItems" => 1,
          "maxItems" => 5,
        },
      )
      expect(defs["tag_set"]).to eq(
        {
          "type" => "array",
          "items" => { "type" => "string" },
          "minItems" => 0,
          "uniqueItems" => true,
        },
      )
      expect(defs["unique_list"]).to include("uniqueItems" => true)
      expect(defs.dig("box", "properties", "dims")).to eq(
        {
          "type" => "array",
          "items" => { "$ref" => "#/$defs/score" },
          "minItems" => 3,
          "maxItems" => 3,
        },
      )
    end

    it "excludes OPTIONAL attributes from required" do
      item = rich.document("rich_schema").dig("$defs", "item")

      expect(item["properties"].keys)
        .to eq(%w[code_value labels score_value tags])
      expect(item["required"]).to eq(%w[code_value labels tags])
    end

    it "matches the checked-in rich golden" do
      expect(Suma::CanonicalJson.dump(rich.document("rich_schema")))
        .to eq(golden("rich", "rich_schema.jsonschema.json"))
    end
  end

  describe "OWL fixture projection" do
    subject(:owl) do
      projection(owl_manifest, "urn:example:owl:example:ed-1:en")
    end

    it "maps inheritance, optionality, and skips derived/inverse attributes" do
      defs = owl.document("example_schema").fetch("$defs")
      part = defs.fetch("part")

      expect(part["properties"].keys)
        .to eq(%w[name note sides status_value tags weight])
      expect(part["required"]).to eq(%w[name sides status_value tags weight])
      expect(part).not_to have_key("additionalProperties")
      expect(part["description"])
        .to include("WHERE positive_weight: weight > 0.0;")
      expect(part.dig("properties", "note")).to eq("type" => "string")

      bolt = defs.fetch("bolt")
      expect(bolt["allOf"]).to eq([{ "$ref" => "#/$defs/part" }])
      expect(bolt["unevaluatedProperties"]).to be(false)
      expect(bolt.dig("properties", "diameter")).to eq("type" => "number")
    end

    it "maps ENUMERATION, SELECT, and aggregates with bounds" do
      defs = owl.document("example_schema").fetch("$defs")

      expect(defs["status"]).to eq(
        "type" => "string", "enum" => %w[active inactive],
      )
      expect(defs["item_select"]["oneOf"]).to eq(
        [
          { "$ref" => "#/$defs/assembly" },
          { "$ref" => "#/$defs/part" },
        ],
      )
      expect(defs.dig("part", "properties", "tags")).to eq(
        {
          "type" => "array",
          "items" => { "type" => "string" },
          "minItems" => 0,
        },
      )
      expect(defs.dig("part", "properties", "sides")).to eq(
        {
          "type" => "array",
          "items" => { "type" => "number" },
          "minItems" => 5,
          "maxItems" => 5,
        },
      )
      expect(defs.dig("assembly", "properties", "components")).to eq(
        {
          "type" => "array",
          "items" => { "$ref" => "#/$defs/part" },
          "minItems" => 1,
          "uniqueItems" => true,
        },
      )
    end

    it "matches the checked-in OWL fixture golden" do
      expect(Suma::CanonicalJson.dump(owl.document("example_schema")))
        .to eq(golden("owl", "example_schema.jsonschema.json"))
    end
  end

  describe "IFC fixture projection" do
    subject(:ifc) { projection(ifc_manifest, "urn:example:ifc") }

    it "covers optional inherited attributes and enumerations" do
      defs = ifc.document("ifc4").fetch("$defs")

      expect(defs.dig("IfcRoot", "properties").keys)
        .to eq(%w[Description GlobalId Name])
      expect(defs.dig("IfcRoot", "required")).to eq(["GlobalId"])
      expect(defs.dig("IfcWall", "allOf"))
        .to eq([{ "$ref" => "#/$defs/IfcRoot" }])
      expect(defs.dig("IfcWall", "required")).to eq(["PredefinedType"])
      expect(defs["IfcWallTypeEnum"]).to eq(
        "type" => "string", "enum" => %w[solid partitioned],
      )
    end

    it "matches the checked-in IFC golden" do
      expect(Suma::CanonicalJson.dump(ifc.document("ifc4")))
        .to eq(golden("ifc", "ifc4.jsonschema.json"))
    end
  end

  describe "structural validation" do
    subject(:ap) { projection(ap_manifest) }

    it "reports an unresolved local $ref" do
      document = deep_copy(ap.document("gizmo_arm"))
      document["$defs"]["gizmo"]["properties"]["ghost"] = {
        "$ref" => "#/$defs/missing_type",
      }

      expected = "unresolved $ref #/$defs/missing_type: " \
                 "no local definition missing_type"
      expect(ap.validate_document(document, schema_id: "gizmo_arm"))
        .to include(expected)
    end

    it "reports a missing entity definition" do
      document = deep_copy(ap.document("gizmo_arm"))
      document["$defs"].delete("gizmo")

      expect(ap.validate_document(document, schema_id: "gizmo_arm"))
        .to include("gizmo_arm: missing entity definition: gizmo")
    end

    it "reports a dangling definition" do
      document = deep_copy(ap.document("gizmo_arm"))
      document["$defs"]["ghost"] = {}

      expect(ap.validate_document(document, schema_id: "gizmo_arm"))
        .to include("gizmo_arm: dangling definition: ghost")
    end

    it "reports an external ref with an unknown schema $id" do
      document = deep_copy(ap.document("ap_gizmo_mim"))
      document["$defs"]["ap_gizmo_mapping"]["properties"]["mapped"] = {
        "$ref" => "urn:nowhere:tech:other#/$defs/thing",
      }

      expect(ap.validate_document(document, schema_id: "ap_gizmo_mim"))
        .to include(
          "unresolved $ref urn:nowhere:tech:other#/$defs/thing: " \
          "unknown schema $id urn:nowhere:tech:other",
        )
    end

    it "reports an external ref with a missing target definition" do
      document = deep_copy(ap.document("ap_gizmo_mim"))
      document["$defs"]["ap_gizmo_mapping"]["properties"]["mapped"] = {
        "$ref" => "#{urn_base}:tech:gizmo_arm#/$defs/ghost",
      }

      expect(ap.validate_document(document, schema_id: "ap_gizmo_mim"))
        .to include(
          "unresolved $ref #{urn_base}:tech:gizmo_arm#/$defs/ghost: " \
          "no definition ghost in #{urn_base}:tech:gizmo_arm",
        )
    end

    it "reports header drift" do
      document = deep_copy(ap.document("gizmo_arm"))
      document["$id"] = "urn:wrong"
      document["$schema"] = "https://json-schema.org/draft/07/schema"

      problems = ap.validate_document(document, schema_id: "gizmo_arm")
      expect(problems).to include(
        "$schema must be #{Suma::JsonSchemaProjection::SCHEMA_DIALECT}",
        "$id must be #{urn_base}:tech:gizmo_arm, got \"urn:wrong\"",
      )
    end

    it "reports corpus coverage and resource problems" do
      corpus = deep_copy(ap.corpus_document)
      corpus["$defs"].delete("widget_schema")
      corpus["$defs"]["ghost_schema"] = { "$id" => "urn:x" }
      corpus["$defs"]["gizmo_arm"]["$id"] = "urn:wrong"
      corpus["$defs"]["gizmo_arm"]["$defs"].delete("gizmo")

      problems = ap.validate_document(corpus)
      expect(problems).to include(
        "missing schema definition: widget_schema",
        "dangling schema definition: ghost_schema",
        "$id must be #{urn_base}:tech:gizmo_arm, got \"urn:wrong\"",
        "gizmo_arm: missing entity definition: gizmo",
      )
    end

    it "rejects a non-object document" do
      expect(ap.validate_document([])).to eq(["document must be an object"])
    end

    it "accepts every generated document across fixture corpora" do
      [
        [ap_manifest, urn_base],
        [owl_manifest, "urn:example:owl:example:ed-1:en"],
        [ifc_manifest, "urn:example:ifc"],
        [rich_manifest, "urn:example:rich"],
      ].each do |manifest, urn|
        expect(projection(manifest, urn).validate).to eq([])
      end
    end
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers
