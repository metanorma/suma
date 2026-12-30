# frozen_string_literal: true

require "spec_helper"
require "expressir"
require "suma/native_schema_differ"
require "suma/change_manifest"
require "suma/eengine_converter"

# Native diff contract: additions/deletions/modifications across every
# declaration kind, deterministic eengine-compatible descriptions,
# classification through ChangeManifest, and parity with the recorded
# eengine comparison fixture.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers

RSpec.describe Suma::NativeSchemaDiffer do
  subject(:differ) do
    described_class.new(v2_model, v1_model, schema_name: "native_demo")
  end

  let(:fixtures_dir) { File.expand_path("../fixtures/compare", __dir__) }
  let(:v1_path) { File.join(fixtures_dir, "native_v1.exp") }
  let(:v2_path) { File.join(fixtures_dir, "native_v2.exp") }
  let(:v1_model) { Expressir::Express::Parser.from_file(v1_path) }
  let(:v2_model) { Expressir::Express::Parser.from_file(v2_path) }

  def modification(differ, type, name)
    differ.changes[:modifications].find do |item|
      item.type == type && item.name == name
    end
  end

  def pairs(items)
    items.map { |item| [item.type, item.name] }
  end

  it "reports added declarations across every kind" do
    expect(pairs(differ.changes[:additions])).to eq(
      [
        %w[CONSTANT added_const],
        %w[ENTITY new_entity],
        %w[FUNCTION added_func],
        %w[PROCEDURE added_proc],
        %w[RULE added_rule],
        %w[SUBTYPE_CONSTRAINT added_sc],
        %w[TYPE new_type],
      ],
    )
    added_type = differ.changes[:additions].find { |i| i.name == "new_type" }
    expect(added_type.description).to eq(["TYPE new_type: STRING added"])
  end

  it "reports removed declarations across every kind" do
    expect(pairs(differ.changes[:deletions])).to eq(
      [
        %w[CONSTANT removed_const],
        %w[ENTITY old_entity],
        %w[FUNCTION old_func],
        %w[PROCEDURE old_proc],
        %w[RULE old_rule],
        %w[SUBTYPE_CONSTRAINT old_sc],
        %w[TYPE old_type],
        %w[TYPE removed_type],
      ],
    )
    removed = differ.changes[:deletions].find { |i| i.name == "old_type" }
    expect(removed.description).to eq(["TYPE old_type removed"])
  end

  it "reports only modified declarations, never unchanged ones" do
    expect(pairs(differ.changes[:modifications])).to eq(
      [
        %w[CONSTANT max_items],
        %w[ENTITY base_entity],
        %w[ENTITY item],
        %w[ENTITY sub_entity],
        %w[FUNCTION kept_func],
        %w[PROCEDURE kept_proc],
        %w[RULE kept_rule],
        %w[SUBTYPE_CONSTRAINT kept_sc],
        %w[TYPE changed_type],
        %w[TYPE enum_changed],
        %w[TYPE where_type],
      ],
    )
    expect(pairs(differ.changes[:modifications]))
      .not_to include(%w[ENTITY stable_entity])
  end

  it "summarizes entity flags, supertypes, attributes, and where rules" do
    base = modification(differ, "ENTITY", "base_entity")
    expect(base.description).to eq(
      [
        "ENTITY base_entity: ABSTRACT changed from false to true",
        "ENTITY base_entity: Supertype expression changed from (none) " \
        "to ONEOF(sub_entity)",
      ],
    )

    item = modification(differ, "ENTITY", "item")
    expect(item.description).to include(
      "ENTITY item: Attribute added_attr added",
      "ENTITY item: Attribute retyped type changed from INTEGER to STRING",
      "ENTITY item: Attribute optional_me mandatory changed to OPTIONAL",
      "ENTITY item: Attribute mandatory_me OPTIONAL changed to mandatory",
      "ENTITY item: Attribute removed_attr removed",
      "ENTITY item: Derived Attribute cached expression changed from 1 to 2",
      "ENTITY item: Inverse Attribute children expression changed from " \
      "parent to children_of",
      "ENTITY item: WHERE rule wr_added added",
      "ENTITY item: WHERE rule wr_changed changed from label <> 'a' " \
      "to label <> 'b'",
      "ENTITY item: WHERE rule wr_removed removed",
    )

    sub = modification(differ, "ENTITY", "sub_entity")
    expect(sub.description)
      .to eq(["ENTITY sub_entity: Attribute x type changed from INTEGER " \
              "to STRING"])
  end

  it "summarizes type, enum, and type where-rule changes" do
    expect(modification(differ, "TYPE", "changed_type").description).to eq(
      ["TYPE changed_type: Underlying Type changed from INTEGER to REAL"],
    )
    expect(modification(differ, "TYPE", "enum_changed").description).to eq(
      [
        "TYPE enum_changed: Underlying Type changed from " \
        "ENUMERATION OF (one) to ENUMERATION OF (one, two)",
      ],
    )
    expect(modification(differ, "TYPE", "where_type").description).to eq(
      [
        "TYPE where_type: WHERE rule positive changed from SELF >= 0.0 " \
        "to SELF > 0.0",
      ],
    )
  end

  it "summarizes function and procedure parameter/return changes" do
    function = modification(differ, "FUNCTION", "kept_func")
    expect(function.description).to eq(
      [
        "FUNCTION kept_func: Parameter a type changed from INTEGER to REAL",
        "FUNCTION kept_func: Parameter c added",
        "FUNCTION kept_func: Parameter b removed",
        "FUNCTION kept_func: Return type changed from BOOLEAN to INTEGER",
      ],
    )
    procedure = modification(differ, "PROCEDURE", "kept_proc")
    expect(procedure.description).to eq(
      [
        "PROCEDURE kept_proc: Parameter a type changed from INTEGER to REAL",
        "PROCEDURE kept_proc: Parameter added added",
        "PROCEDURE kept_proc: Parameter removed removed",
      ],
    )
  end

  it "summarizes rule, constant, and subtype-constraint changes" do
    rule = modification(differ, "RULE", "kept_rule")
    expect(rule.description).to eq(
      [
        "RULE kept_rule: Applies to changed from item to base_entity",
        "RULE kept_rule: WHERE rule r changed from label <> '' to label <> 'x'",
      ],
    )
    constant = modification(differ, "CONSTANT", "max_items")
    expect(constant.description).to eq(
      [
        "CONSTANT max_items: Constant type changed from INTEGER to REAL",
        "CONSTANT max_items: Constant value changed from 10 to 20.0",
      ],
    )
    constraint = modification(differ, "SUBTYPE_CONSTRAINT", "kept_sc")
    expect(constraint.description).to eq(
      [
        "SUBTYPE_CONSTRAINT kept_sc: Applies to changed from item " \
        "to base_entity",
      ],
    )
  end

  it "produces deterministic non-empty descriptions" do
    first = differ.changes
    second = described_class.new(v2_model, v1_model,
                                 schema_name: "native_demo").changes
    expect(first.values.flatten.map(&:description))
      .to eq(second.values.flatten.map(&:description))
    expect(first.values.flatten).not_to be_empty
    expect(first.values.flatten).to all(satisfy do |item|
      item.description.all? { |d| d.is_a?(String) && !d.empty? }
    end)
  end

  it "classifies changes through ChangeManifest" do
    manifest = Suma::ChangeManifest.from_schema_change(
      differ.diff(version: 2), version: 2
    )

    expect(manifest.summary).to eq("additive" => 7, "breaking" => 19)
    expect(manifest).to be_breaking
    expect(manifest.entries.select { |e| e.action == "added" }
      .map(&:classification).uniq).to eq(["additive"])
    expect(manifest.entries.reject { |e| e.action == "added" }
      .map(&:classification).uniq).to eq(["breaking"])
  end

  it "appends and replaces versions through the SchemaChange model" do
    existing = Expressir::Changes::SchemaChange.new(schema: "native_demo")
    existing.add_or_update_version(1, nil, { additions: [],
                                             modifications: [],
                                             deletions: [] })

    updated = differ.diff(version: 2, existing_change_schema: existing)
    expect(updated.versions.map(&:version)).to eq([1, 2])
    expect(updated.versions.last.modifications.length).to eq(11)

    replaced = differ.diff(version: 2, existing_change_schema: existing)
    expect(replaced.versions.map(&:version)).to eq([1, 2])
    expect(replaced.versions.last.additions.length).to eq(7)
  end

  it "reports no changes for identical schemas" do
    same = described_class.new(v1_model, v1_model, schema_name: "native_demo")

    expect(same.changed?).to be(false)
    expect(same.changes.values.flatten).to eq([])
    expect(same.diff(version: 2).versions.first.additions).to eq([])
  end

  it "accepts Schema models directly and defaults the schema name" do
    model = described_class.new(v2_model.schemas.first, v1_model.schemas.first)

    expect(model.schema_name).to eq("native_demo")
    expect(model.changed?).to be(true)
  end

  describe "parity with the recorded eengine fixture" do
    let(:e_fixture) { File.join(fixtures_dir, "schema_v2.exp") }
    let(:r_fixture) { File.join(fixtures_dir, "schema_v1.exp") }
    let(:xml_fixture) do
      File.join(fixtures_dir, "expected_comparison.xml")
    end

    def native_manifest
      differ = described_class.new(
        Expressir::Express::Parser.from_file(e_fixture),
        Expressir::Express::Parser.from_file(r_fixture),
        schema_name: "schema_v2",
      )
      Suma::ChangeManifest.from_schema_change(differ.diff(version: 2),
                                              version: 2)
    end

    def eengine_manifest
      change = Suma::EengineConverter.new(
        "schema_v2", File.read(xml_fixture)
      ).convert(version: 2)
      Suma::ChangeManifest.from_schema_change(change, version: 2)
    end

    def triple(entry)
      [entry.element, entry.element_type, entry.action, entry.classification]
    end

    it "matches the fixture's element names, types, actions, classifications" do
      native = native_manifest.entries.map { |e| triple(e) }.sort
      expect(native).to eq(
        [
          ["document", "ENTITY", "modified", "breaking"],
          ["status", "TYPE", "added", "additive"],
          ["text", "TYPE", "modified", "breaking"],
        ].sort,
      )
    end

    it "agrees with the eengine importer on every change it imports" do
      native_by_key = native_manifest.entries.to_h do |entry|
        [[entry.element, entry.element_type, entry.action], triple(entry)]
      end
      eengine_entries = eengine_manifest.entries
      expect(eengine_entries).not_to be_empty
      eengine_entries.each do |entry|
        key = [entry.element, entry.element_type, entry.action]
        expect(native_by_key[key]).to eq(triple(entry))
      end
    end

    it "describes the eengine fixture changes in compatible style" do
      by_element = native_manifest.entries.to_h { |e| [e.element, e] }
      expect(by_element["text"].description.join)
        .to include("Underlying Type changed from STRING")
      expect(by_element["status"].description.join)
        .to include("ENUMERATION OF (active, inactive) added")
      expect(by_element["document"].description.join)
        .to include("Attribute doc_status added")
    end
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/MultipleMemoizedHelpers
