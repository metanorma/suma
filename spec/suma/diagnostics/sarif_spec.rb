# frozen_string_literal: true

require "spec_helper"
require "json"
require "suma/diagnostics/sarif"

# SARIF envelope, catalog, normalization, and determinism contracts.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Diagnostics::Sarif do
  def rule(id = "SUMA_CLOSURE_UNRESOLVED", **overrides)
    { rule_id: id, message: "a problem", file: "a.exp", line: 3 }
      .merge(overrides)
  end

  def result_for(results, index = 0)
    described_class.build(results).dig("runs", 0, "results", index)
  end

  it "builds a SARIF 2.1.0 log skeleton" do
    log = described_class.build([])

    expect(log.keys).to eq(%w[$schema version runs])
    expect(log["$schema"]).to eq(described_class::SCHEMA_URI)
    expect(log["version"]).to eq("2.1.0")
    expect(log["runs"].length).to eq(1)
    run = log["runs"].first
    expect(run.keys).to eq(%w[tool results])
    driver = run.dig("tool", "driver")
    expect(driver).to include(
      "name" => "suma",
      "version" => Suma::VERSION,
      "informationUri" => described_class::INFORMATION_URI,
      "rules" => an_instance_of(Array),
    )
  end

  it "publishes a unique rule catalog sorted by id" do
    rules = described_class.build([]).dig("runs", 0, "tool", "driver",
                                          "rules")
    ids = rules.map { |r| r["id"] }

    expect(ids).to eq(ids.sort)
    expect(ids).to eq(ids.uniq)
    expect(ids).to include(
      "SUMA_CLOSURE_UNRESOLVED", "SUMA_LINK_UNRESOLVED", "SUMA_ANCHOR_DEAD",
      "SUMA_SVGMAP_MISSING_IMAGE", "SUMA_SVGMAP_MISSING_SHAPE",
      "SUMA_SVGMAP_UNLISTED_SHAPE", "SUMA_MAPPING_DRIFT",
      "SUMA_DELIVERY_BROKEN_LINK"
    )
    rules.each do |descriptor|
      expect(descriptor["name"]).to be_a(String).and(satisfy { |v| !v.empty? })
      expect(descriptor.dig("shortDescription", "text")).not_to be_empty
      expect(descriptor.dig("fullDescription", "text")).not_to be_empty
      expect(descriptor.dig("defaultConfiguration", "level")).to eq("error")
      expect(descriptor["helpUri"]).to eq(described_class::HELP_URI)
    end
  end

  it "uses only catalog rule ids in results and rejects unknown ones" do
    log = described_class.build([rule])
    rule_ids = log.dig("runs", 0, "tool", "driver", "rules")
      .map { |r| r["id"] }

    expect(rule_ids).to include(log.dig("runs", 0, "results", 0, "ruleId"))
    expect { described_class.build([rule("SUMA_NOPE")]) }
      .to raise_error(ArgumentError, /unknown SARIF rule: "SUMA_NOPE"/)
  end

  it "maps levels to SARIF levels" do
    results = [
      rule("SUMA_CLOSURE_UNRESOLVED", level: "warning", file: "1.exp"),
      rule("SUMA_CLOSURE_UNRESOLVED", level: "warn", file: "2.exp"),
      rule("SUMA_CLOSURE_UNRESOLVED", level: "info", file: "3.exp"),
      rule("SUMA_CLOSURE_UNRESOLVED", level: "note", file: "4.exp"),
      rule("SUMA_CLOSURE_UNRESOLVED", file: "5.exp"),
    ]
    levels = described_class.build(results)
      .dig("runs", 0, "results").map { |r| r["level"] }

    expect(levels).to eq(
      %w[warning warning note note error],
    )
    expect { described_class.build([rule(level: "loud")]) }
      .to raise_error(ArgumentError, /unknown SARIF level/)
  end

  it "normalizes artifact URIs relative to cwd with forward slashes" do
    relative = result_for([rule(message: "rel", line: 7)])
    uri = relative.dig("locations", 0, "physicalLocation",
                       "artifactLocation", "uri")
    expect(uri).to eq("a.exp")
    expect(relative.dig("locations", 0, "physicalLocation", "region",
                        "startLine")).to eq(7)

    absolute_path = File.expand_path("spec/fixtures/closure/broken.exp")
    absolute = result_for([rule(file: absolute_path)])
    absolute_uri = absolute.dig("locations", 0, "physicalLocation",
                                "artifactLocation", "uri")
    expect(absolute_uri).to eq("spec/fixtures/closure/broken.exp")
    expect(absolute_uri).not_to include("\\")
  end

  it "omits lines and locations when the validator has none" do
    no_line = result_for([rule(line: nil)])
    expect(no_line.dig("locations", 0, "physicalLocation"))
      .not_to have_key("region")

    no_file = result_for([rule(file: nil, line: nil)])
    expect(no_file).not_to have_key("locations")
  end

  it "merges an explicit region hash with the line" do
    entry = result_for([rule(line: 4, region: { startColumn: 2,
                                                "endLine" => 6 })])

    expect(entry.dig("locations", 0, "physicalLocation", "region")).to eq(
      "startLine" => 4, "startColumn" => 2, "endLine" => 6,
    )
  end

  it "preserves extra detail as a fullDescription annotation" do
    entry = result_for([rule(full_description: "more detail")])

    expect(entry["properties"]).to eq("fullDescription" => "more detail")
    expect(result_for([rule])).not_to have_key("properties")
  end

  it "sorts results by file, line, and rule deterministically" do
    results = [
      rule(message: "c", file: "b.exp", line: 2),
      rule(message: "a", file: "a.exp", line: 9),
      rule(message: "b", file: "a.exp", line: 1),
      rule("SUMA_ANCHOR_DEAD", message: "d", file: "a.exp", line: 1),
    ]
    built = described_class.build(results)
    ordered = built.dig("runs", 0, "results").map do |entry|
      [entry.dig("locations", 0, "physicalLocation", "artifactLocation",
                 "uri"),
       entry.dig("locations", 0, "physicalLocation", "region",
                 "startLine"),
       entry["ruleId"]]
    end

    expect(ordered).to eq(
      [
        ["a.exp", 1, "SUMA_ANCHOR_DEAD"],
        ["a.exp", 1, "SUMA_CLOSURE_UNRESOLVED"],
        ["a.exp", 9, "SUMA_CLOSURE_UNRESOLVED"],
        ["b.exp", 2, "SUMA_CLOSURE_UNRESOLVED"],
      ],
    )
    serialized = described_class.serialize(results)
    expect(serialized).to eq(described_class.serialize(results.reverse))
    expect(JSON.parse(serialized)).to eq(built)
  end

  it "emits a valid zero-result log for a passing run" do
    log = described_class.build([])
    serialized = described_class.serialize([])

    expect(log.dig("runs", 0, "results")).to eq([])
    expect(log.dig("runs", 0, "tool", "driver", "rules")).not_to be_empty
    expect(JSON.parse(serialized)).to eq(log)
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
