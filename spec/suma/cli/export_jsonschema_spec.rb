# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "suma/cli/export"
require "suma/json_schema_projection"

# JSON Schema export surface: layout, --corpus, default URN, profile
# directories, and input validation.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Cli::Export do
  let(:fixtures_root) do
    File.expand_path("../../fixtures/jsonschema", __dir__)
  end
  let(:ap_manifest) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:ifc_manifest) do
    File.expand_path("../../fixtures/ifc/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:output_path) { Dir.mktmpdir("suma_jsonschema_export") }

  after do
    FileUtils.rm_rf(output_path)
  end

  def exported_files
    Dir.glob(File.join(output_path, "**/*"))
      .select { |path| File.file?(path) }
      .map { |path| path.delete_prefix("#{output_path}/") }
      .sort
  end

  it "writes one jsonschema document per schema under its category" do
    described_class.start([
                            "export", "-o", output_path,
                            "--format", "jsonschema",
                            "--urn", urn_base,
                            ap_manifest
                          ])

    expect(exported_files).to eq(
      %w[
        applications/ap_gizmo_arm.jsonschema.json
        applications/ap_gizmo_mim.jsonschema.json
        modules/gizmo_arm.jsonschema.json
        resources/widget_schema.jsonschema.json
      ],
    )
    exported = File.read(
      File.join(output_path, "modules/gizmo_arm.jsonschema.json"),
    )
    golden = File.read(
      File.join(fixtures_root, "ap_publication", "gizmo_arm.jsonschema.json"),
    )
    expect(exported).to eq(golden)
  end

  it "writes one combined corpus document with --corpus" do
    described_class.start([
                            "export", "-o", output_path,
                            "--format", "jsonschema", "--corpus",
                            "--urn", urn_base,
                            ap_manifest
                          ])

    expect(exported_files).to eq(["corpus.jsonschema.json"])
    corpus = JSON.parse(
      File.read(File.join(output_path, "corpus.jsonschema.json")),
    )
    expect(corpus["$id"]).to eq("#{urn_base}:tech")
    expect(corpus.dig("$defs", "ap_gizmo_mim", "$defs", "ap_gizmo_mapping",
                      "allOf", 0, "$ref"))
      .to eq("#{urn_base}:tech:ap_gizmo_arm#/$defs/ap_gizmo")
  end

  it "defaults the URN base when --urn is omitted" do
    described_class.start([
                            "export", "-o", output_path,
                            "--format", "jsonschema",
                            ap_manifest
                          ])

    document = JSON.parse(
      File.read(File.join(output_path,
                          "resources/widget_schema.jsonschema.json")),
    )
    expect(document["$id"]).to eq("urn:suma:tech:widget_schema")
  end

  it "follows the profile directory for the IFC corpus" do
    described_class.start([
                            "export", "-o", output_path,
                            "--format", "jsonschema",
                            "--profile", "ifc",
                            "--urn", "urn:example:ifc",
                            ifc_manifest
                          ])

    expect(exported_files).to eq(["ifc4.jsonschema.json"])
    expect(File.read(File.join(output_path, "ifc4.jsonschema.json")))
      .to eq(File.read(File.join(fixtures_root, "ifc",
                                 "ifc4.jsonschema.json")))
  end

  it "rejects non-manifest input" do
    exp = File.join(
      __dir__, "../../fixtures/ap_publication/schemas/modules/gizmo/arm.exp"
    )
    expect do
      described_class.start([
                              "export", "-o", output_path,
                              "--format", "jsonschema",
                              File.expand_path(exp)
                            ])
    end.to raise_error(ArgumentError, /exactly one schema manifest/)
  end

  it "rejects --publication" do
    expect do
      described_class.start([
                              "export", "-o", output_path,
                              "--format", "jsonschema",
                              "--publication", "ap_gizmo_mim",
                              ap_manifest
                            ])
    end.to raise_error(ArgumentError, /--publication/)
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
