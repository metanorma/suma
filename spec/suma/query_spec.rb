# frozen_string_literal: true

require "spec_helper"
require "suma/query"

# Each example pairs a full payload shape with its identity fields; the
# multi-assertion checks are the contract of the query surface.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Query do
  subject(:query) { described_class.new(manifest_file: manifest) }

  let(:manifest) do
    File.expand_path("../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:owl_manifest) do
    File.expand_path("../fixtures/owl/schemas.yaml", __dir__)
  end
  let(:query_manifest) do
    File.expand_path("../fixtures/query/schemas.yaml", __dir__)
  end

  describe "#schema_ids and #elements" do
    it "lists schema ids and filtered elements deterministically" do
      expect(query.schema_ids).to eq(
        %w[ap_gizmo_arm ap_gizmo_mim gizmo_arm widget_schema],
      )
      entities = query.elements(kind: "entity")
      expect(entities.map { |e| [e["schema"], e["element"]] }).to eq(
        [
          ["ap_gizmo_arm", "ap_gizmo"],
          ["ap_gizmo_mim", "ap_gizmo_mapping"],
          ["gizmo_arm", "calibrated_gizmo"],
          ["gizmo_arm", "gizmo"],
          ["widget_schema", "widget"],
        ],
      )
      expect(query.elements.length).to be > entities.length
      expect(entities.first).to include(
        "kind" => "entity", "schema" => "ap_gizmo_arm",
      )
      expect { query.elements(kind: "bogus") }
        .to raise_error(described_class::UsageError, /unknown kind/)
    end
  end

  describe "#entity" do
    it "returns supertypes, attributes, where rules, and source" do
      payload = query.entity("gizmo_arm.calibrated_gizmo")

      expect(payload).to include(
        "kind" => "entity",
        "schema" => "gizmo_arm",
        "id" => "calibrated_gizmo",
        "abstract" => false,
        "source" => "schemas/modules/gizmo/arm.exp",
        "supertypes" => {
          "direct" => ["gizmo"], "transitive" => ["gizmo"]
        },
        "subtypes" => [],
        "interfaces" => [],
      )
      expect(payload["attributes"]).to eq(
        [
          {
            "id" => "calibration_factor",
            "attribute_kind" => "EXPLICIT",
            "optional" => false,
            "type" => "REAL",
          },
        ],
      )
      expect(payload["where_rules"]).to eq(
        [
          {
            "id" => "sane_factor",
            "expression" => "calibration_factor > 0.0",
          },
        ],
      )
      expect(payload).not_to have_key("urn")
    end

    it "resolves cross-schema subtypes and interface edges" do
      payload = query.entity("ap_gizmo_arm.ap_gizmo")

      expect(payload["subtypes"]).to eq(["ap_gizmo_mim.ap_gizmo_mapping"])
      expect(payload["attributes"].map { |a| [a["id"], a["type"]] })
        .to eq([["base", "widget"], ["state", "gizmo_state"]])
      expect(payload["interfaces"]).to eq(
        [
          { "kind" => "USE", "target" => "gizmo_arm", "items" => [] },
          { "kind" => "USE", "target" => "widget_schema", "items" => [] },
        ],
      )
    end

    it "accepts a tech URN when a URN base is supplied" do
      urn_query = described_class.new(manifest_file: manifest, urn: urn_base)
      payload = urn_query.entity("#{urn_base}:tech:gizmo_arm.calibrated_gizmo")

      expect(payload["id"]).to eq("calibrated_gizmo")
      expect(payload["urn"])
        .to eq("#{urn_base}:tech:gizmo_arm.calibrated_gizmo")
    end

    it "marks optional, derived, and inverse attributes" do
      owl_query = described_class.new(manifest_file: owl_manifest)
      payload = owl_query.entity("example_schema.part")

      expect(payload["abstract"]).to be(true)
      expect(payload["subtypes"]).to eq(
        ["example_schema.bolt", "example_schema.nut"],
      )
      attributes = payload["attributes"].to_h { |a| [a["id"], a] }
      expect(attributes["note"]).to include(
        "optional" => true, "attribute_kind" => "EXPLICIT", "type" => "STRING",
      )
      expect(attributes["tag_count"]).to include(
        "attribute_kind" => "DERIVED", "type" => "INTEGER",
        "expression" => "SIZEOF(tags)"
      )
      expect(attributes["assemblies"]).to include(
        "attribute_kind" => "INVERSE",
        "type" => "SET [0:?] OF assembly",
        "expression" => "components",
      )
      expect(attributes["sides"]["type"]).to eq("ARRAY [2:6] OF REAL")
      expect(payload["where_rules"]).to eq(
        [{ "id" => "positive_weight", "expression" => "weight > 0.0" }],
      )
    end

    it "walks transitive supertypes across multiple levels" do
      fixture_query = described_class.new(manifest_file: query_manifest)
      payload = fixture_query.entity("base_schema.sub_sub_shape")

      expect(payload["supertypes"]).to eq(
        {
          "direct" => ["sub_shape"],
          "transitive" => ["sub_shape", "super_shape"],
        },
      )
    end

    it "rejects an unknown schema" do
      expect { query.entity("nope.thing") }
        .to raise_error(described_class::NotFoundError,
                        /schema not found: nope/)
    end

    it "rejects an unknown entity" do
      expect { query.entity("gizmo_arm.nope") }
        .to raise_error(
          described_class::NotFoundError,
          /entity not found: gizmo_arm.nope/,
        )
    end

    it "requires --urn for URN input" do
      expect { query.entity("#{urn_base}:tech:gizmo_arm.gizmo") }
        .to raise_error(described_class::UsageError, /requires --urn/)
    end

    it "rejects a malformed entity reference" do
      expect { query.entity("gizmo") }
        .to raise_error(
          described_class::UsageError, /expected SCHEMA\.ENTITY/
        )
    end
  end

  describe "#usages" do
    it "finds usages within a schema and across interfaces" do
      payload = query.usages("gizmo_state")

      expect(payload).to include(
        "kind" => "usages", "name" => "gizmo_state", "total" => 2,
      )
      expect(payload["schemas"]).to eq(
        [
          {
            "schema" => "ap_gizmo_arm",
            "file" => "schemas/applications/ap_gizmo/ap_gizmo_arm.exp",
            "owners" => [
              {
                "owner" => "ap_gizmo",
                "owner_kind" => "entity",
                "usages" => [{ "kind" => "attribute", "member" => "state" }],
              },
            ],
          },
          {
            "schema" => "gizmo_arm",
            "file" => "schemas/modules/gizmo/arm.exp",
            "owners" => [
              {
                "owner" => "gizmo",
                "owner_kind" => "entity",
                "usages" => [{ "kind" => "attribute", "member" => "state" }],
              },
            ],
          },
        ],
      )
    end

    it "finds subtype-list usages" do
      payload = query.usages("gizmo")

      expect(payload["total"]).to eq(1)
      owner_group = payload["schemas"].find { |s| s["schema"] == "gizmo_arm" }
      expect(owner_group).to include(
        "owners" => [
          {
            "owner" => "calibrated_gizmo",
            "owner_kind" => "entity",
            "usages" => [{ "kind" => "subtype_of" }],
          },
        ],
      )
    end

    it "finds select, aggregate, interface, and subtype-constraint usages" do
      fixture_query = described_class.new(manifest_file: query_manifest)

      circle = fixture_query.usages("circle")
      expect(circle["total"]).to eq(4)
      expect(usage_kinds(circle, "base_schema"))
        .to eq(["aggregate", "select"])
      expect(usage_kinds(circle, "consumer_schema")).to eq(
        ["attribute boundary", "interface round_circle"],
      )

      shape = fixture_query.usages("shape_select")
      expect(usage_kinds(shape, "consumer_schema")).to eq(
        ["attribute shape", "interface shape_select"],
      )

      constraint = fixture_query.usages("super_shape")
      expect(usage_kinds(constraint, "consumer_schema"))
        .to eq(["subtype_constraint applies_to"])
      expect(usage_kinds(fixture_query.usages("sub_shape"), "base_schema"))
        .to eq(["subtype_of", "supertype"])
    end

    it "resolves type alias and interface-renamed references" do
      fixture_query = described_class.new(manifest_file: query_manifest)
      payload = fixture_query.usages("base_id")

      expect(usage_kinds(payload, "base_schema"))
        .to eq(["attribute name", "underlying"])
      expect { fixture_query.usages("round_circle") }
        .to raise_error(
          described_class::NotFoundError,
          /no declaration named round_circle/,
        )
    end

    it "rejects an unknown name" do
      expect { query.usages("missing_thing") }
        .to raise_error(
          described_class::NotFoundError,
          /no declaration named missing_thing/,
        )
    end
  end

  describe "#schema" do
    it "reports counts, interfaces, closure, and dependents" do
      payload = query.schema("ap_gizmo_arm")

      expect(payload).to eq(
        {
          "kind" => "schema",
          "id" => "ap_gizmo_arm",
          "source" => "schemas/applications/ap_gizmo/ap_gizmo_arm.exp",
          "counts" => { "entity" => 1 },
          "interfaces" => [
            { "kind" => "USE", "target" => "gizmo_arm", "items" => [] },
            { "kind" => "USE", "target" => "widget_schema", "items" => [] },
          ],
          "dependency_closure" => ["gizmo_arm", "widget_schema"],
          "dependents" => ["ap_gizmo_mim"],
        },
      )
    end

    it "reports transitive closure and dependents" do
      closure = query.schema("ap_gizmo_mim")
      expect(closure["dependency_closure"])
        .to eq(["ap_gizmo_arm", "gizmo_arm", "widget_schema"])
      expect(closure["dependents"]).to eq([])

      gizmo = query.schema("gizmo_arm")
      expect(gizmo["counts"]).to eq(
        "entity" => 2, "enumeration-item" => 3, "type" => 1,
      )
      expect(gizmo["dependents"]).to eq(["ap_gizmo_arm", "ap_gizmo_mim"])
    end

    it "includes the schema URN when a URN base is supplied" do
      urn_query = described_class.new(manifest_file: manifest, urn: urn_base)
      expect(urn_query.schema("gizmo_arm")["urn"])
        .to eq("#{urn_base}:tech:gizmo_arm")
    end

    it "rejects an unknown schema" do
      expect { query.schema("nope") }
        .to raise_error(described_class::NotFoundError,
                        /schema not found: nope/)
    end
  end

  describe "#path" do
    it "returns the shortest directed interface chain" do
      expect(query.path("ap_gizmo_mim", "widget_schema")).to eq(
        {
          "kind" => "path",
          "from" => "ap_gizmo_mim",
          "to" => "widget_schema",
          "path" => ["ap_gizmo_mim", "ap_gizmo_arm", "widget_schema"],
          "length" => 2,
        },
      )
      expect(query.path("ap_gizmo_arm", "gizmo_arm")["path"])
        .to eq(["ap_gizmo_arm", "gizmo_arm"])
    end

    it "returns a zero-length path to the same schema" do
      payload = query.path("gizmo_arm", "gizmo_arm")

      expect(payload["path"]).to eq(["gizmo_arm"])
      expect(payload["length"]).to eq(0)
    end

    it "fails on a disconnected pair" do
      expect { query.path("widget_schema", "ap_gizmo_arm") }
        .to raise_error(
          described_class::NotFoundError,
          /no interface path from widget_schema to ap_gizmo_arm/,
        )
    end

    it "fails on an unknown schema" do
      expect { query.path("gizmo_arm", "nope") }
        .to raise_error(described_class::NotFoundError,
                        /schema not found: nope/)
    end
  end

  describe "#search" do
    it "matches names case-insensitively and sorts deterministically" do
      payload = query.search("GIZMO", kind: "entity")

      expect(payload["total"]).to eq(4)
      expect(payload["matches"].map { |m| "#{m['schema']}.#{m['element']}" })
        .to eq(
          [
            "ap_gizmo_arm.ap_gizmo",
            "ap_gizmo_mim.ap_gizmo_mapping",
            "gizmo_arm.calibrated_gizmo",
            "gizmo_arm.gizmo",
          ],
        )
      expect(payload["matches"].first).to include(
        "kind" => "entity",
        "file" => "schemas/applications/ap_gizmo/ap_gizmo_arm.exp",
      )
    end

    it "filters by kind and supports regular expressions" do
      type_match = query.search("gizmo", kind: "type")
      expect(type_match["matches"].map { |m| m["element"] })
        .to eq(["gizmo_state"])

      regex_match = query.search("^GIZMO$", regex: true, kind: "entity")
      expect(regex_match["matches"].map { |m| m["element"] })
        .to eq(["gizmo"])
    end

    it "includes element URNs when a URN base is supplied" do
      urn_query = described_class.new(manifest_file: manifest, urn: urn_base)
      match = urn_query.search("^gizmo$", regex: true, kind: "entity")
        .fetch("matches").first

      expect(match["urn"]).to eq("#{urn_base}:tech:gizmo_arm.gizmo")
    end

    it "returns no matches without error" do
      payload = query.search("zzz_nothing")

      expect(payload["total"]).to eq(0)
      expect(payload["matches"]).to eq([])
    end

    it "rejects an unknown kind, invalid regex, and empty pattern" do
      expect { query.search("x", kind: "bogus") }
        .to raise_error(described_class::UsageError, /unknown kind: bogus/)
      expect { query.search("[", regex: true) }
        .to raise_error(described_class::UsageError,
                        /invalid regular expression/)
      expect { query.search("") }
        .to raise_error(described_class::UsageError, /must not be empty/)
    end
  end

  def usage_kinds(payload, schema_id)
    group = payload["schemas"].find { |s| s["schema"] == schema_id }
    group["owners"].flat_map do |owner|
      owner["usages"].map do |usage|
        [usage["kind"], usage["member"]].compact.join(" ")
      end
    end
  end
end
# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
