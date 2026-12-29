# frozen_string_literal: true

require "spec_helper"
require "json"
require "stringio"
require "yaml"
require "suma/cli/query"

# The CLI surface pairs output streams with exit codes; each example
# checks the full diagnostic contract.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Cli::Query do
  let(:manifest) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  def run_cli(*args)
    out = StringIO.new
    err = StringIO.new
    with_streams(out, err) { run_with_exit(args, err) }
    [out.string, err.string]
  end

  def with_streams(out, err)
    saved = [$stdout, $stderr, Suma::Utils.output]
    $stdout = out
    $stderr = err
    Suma::Utils.output = err
    yield
  ensure
    $stdout = saved[0]
    $stderr = saved[1]
    Suma::Utils.output = saved[2]
  end

  def run_with_exit(args, err)
    described_class.start(args)
  rescue SystemExit => e
    err.puts "EXIT:#{e.status}"
  end

  it "renders entity detail in terminal format" do
    out, _err = run_cli("entity", "gizmo_arm.calibrated_gizmo",
                        "--manifest", manifest)

    expect(out).to include("entity gizmo_arm.calibrated_gizmo")
    expect(out).to include("source: schemas/modules/gizmo/arm.exp")
    expect(out).to include("supertypes (direct): gizmo")
    expect(out).to include("  calibration_factor : REAL")
    expect(out).to include("  sane_factor : calibration_factor > 0.0")
  end

  it "renders usages in terminal format" do
    out, _err = run_cli("usages", "gizmo_state", "--manifest", manifest)

    expect(out).to include("usages of gizmo_state (2)")
    expect(out).to include("ap_gizmo_arm")
    expect(out).to include("    attribute state")
  end

  it "emits deterministic JSON consumable by tooling" do
    args = ["search", "gizmo", "--manifest", manifest, "--format", "json"]
    first, _err = run_cli(*args)
    second, _err = run_cli(*args)

    expect(first).to eq(second)
    payload = JSON.parse(first)
    expect(payload["kind"]).to eq("search")
    expect(payload.keys).to eq(payload.keys.sort)
    expect(payload["matches"].first.keys)
      .to eq(payload["matches"].first.keys.sort)
    expect(payload["total"]).to eq(5)
    expect(payload["matches"].map { |m| m["element"] })
      .to include("gizmo", "gizmo_state")
  end

  it "emits YAML with the same data" do
    out, _err = run_cli("schema", "ap_gizmo_arm", "--manifest", manifest,
                        "--format", "yaml")
    payload = YAML.safe_load(out)

    expect(payload["kind"]).to eq("schema")
    expect(payload["dependency_closure"])
      .to eq(["gizmo_arm", "widget_schema"])
  end

  it "accepts a URN for entity when --urn is supplied" do
    out, _err = run_cli(
      "entity", "#{urn_base}:tech:gizmo_arm.gizmo",
      "--manifest", manifest, "--urn", urn_base
    )

    expect(out).to include("urn: #{urn_base}:tech:gizmo_arm.gizmo")
  end

  it "exits 1 with a diagnostic on unknown schema or element" do
    out, err = run_cli("entity", "gizmo_arm.nope", "--manifest", manifest)
    expect(out).to be_empty
    expect(err).to include("entity not found: gizmo_arm.nope")
    expect(err).to include("EXIT:1")

    out, err = run_cli("usages", "missing_thing", "--manifest", manifest)
    expect(out).to be_empty
    expect(err).to include("no declaration named missing_thing")
    expect(err).to include("EXIT:1")

    out, err = run_cli("path", "widget_schema", "ap_gizmo_arm",
                       "--manifest", manifest)
    expect(out).to be_empty
    expect(err).to include("no interface path from widget_schema")
    expect(err).to include("EXIT:1")
  end

  it "exits 2 on usage errors" do
    _out, err = run_cli("schema", "gizmo_arm", "--manifest", manifest,
                        "--format", "xml")
    expect(err).to include("unknown format: xml")
    expect(err).to include("EXIT:2")

    _out, err = run_cli("schema", "gizmo_arm")
    expect(err).to include("--manifest SCHEMAS_YAML is required")
    expect(err).to include("EXIT:2")

    _out, err = run_cli("search", "x", "--manifest", manifest,
                        "--kind", "bogus")
    expect(err).to include("unknown kind: bogus")
    expect(err).to include("EXIT:2")

    _out, err = run_cli("search", "[", "--manifest", manifest, "--regex")
    expect(err).to include("invalid regular expression")
    expect(err).to include("EXIT:2")
  end

  it "is reachable through the top-level CLI" do
    expect do
      Suma::Cli::Core.start(["query", "path", "ap_gizmo_mim",
                             "widget_schema", "--manifest", manifest])
    end.to output(/ap_gizmo_mim -> ap_gizmo_arm -> widget_schema/)
      .to_stdout
  end
end
# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
