# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "yaml"
require "suma/cli/compare"
require "suma/change_manifest"
require "suma/eengine/wrapper"

# compare CLI with the native engine: artifact parity (.changes.yaml,
# typed manifest, changelog, impact), engine selection, append/replace
# versions, and explicit eengine failure.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Cli::Compare do
  let(:fixtures_dir) { File.expand_path("../../fixtures/compare", __dir__) }
  let(:v1_path) { File.join(fixtures_dir, "native_v1.exp") }
  let(:v2_path) { File.join(fixtures_dir, "native_v2.exp") }
  let(:corpus_manifest) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end

  def cli(options)
    described_class.new([], options.transform_keys(&:to_s))
  end

  def with_disabled_eengine
    previous = ENV.fetch("EENGINE_DISABLED", nil)
    ENV["EENGINE_DISABLED"] = "true"
    yield
  ensure
    ENV["EENGINE_DISABLED"] = previous
  end

  it "runs natively and writes all downstream artifacts" do
    Dir.mktmpdir("suma_compare_native") do |dir|
      trial = File.join(dir, "gizmo_arm.exp")
      reference = File.join(dir, "gizmo_arm_v1.exp")
      FileUtils.cp(v2_path, trial)
      FileUtils.cp(v1_path, reference)
      output = File.join(dir, "gizmo_arm.changes.yaml")
      typed = File.join(dir, "typed.yaml")

      command = cli(
        version: "2", engine: "native", output: output,
        typed_output: typed, changelog: true, impact: true,
        manifest: corpus_manifest
      )
      pattern = Regexp.new([
        "Change YAML file: #{Regexp.escape(output)}.*",
        "Typed change manifest:.*## Schema `gizmo_arm` — version 2.*",
        "affected_schemas:.*ap_gizmo_mim",
      ].join, Regexp::MULTILINE)
      expect { command.compare(trial, reference) }
        .to output(pattern).to_stdout

      expect(File).to exist(output)
      change = Expressir::Changes::SchemaChange.from_file(output)
      expect(change.schema).to eq("gizmo_arm")
      expect(change.versions.map(&:version)).to eq([2])
      expect(change.versions.first.additions.length).to eq(7)
      expect(change.versions.first.modifications.length).to eq(11)
      expect(change.versions.first.deletions.length).to eq(8)

      manifest = Suma::ChangeManifest.from_yaml(File.read(typed))
      expect(manifest.summary).to eq("additive" => 7, "breaking" => 19)
    end
  end

  it "uses native under auto when eengine is disabled" do
    Dir.mktmpdir("suma_compare_auto") do |dir|
      trial = File.join(dir, "gizmo_arm.exp")
      reference = File.join(dir, "gizmo_arm_v1.exp")
      FileUtils.cp(v2_path, trial)
      FileUtils.cp(v1_path, reference)
      output = File.join(dir, "out.changes.yaml")

      with_disabled_eengine do
        expect { cli(version: "2", output: output).compare(trial, reference) }
          .not_to raise_error
      end

      expect(File).to exist(output)
      expect(Expressir::Changes::SchemaChange.from_file(output).schema)
        .to eq("gizmo_arm")
    end
  end

  it "keeps explicit eengine failure when eengine is absent" do
    allow(Suma::Eengine::Wrapper).to receive(:available?).and_return(false)
    Dir.mktmpdir("suma_compare_eengine") do |dir|
      trial = File.join(dir, "gizmo_arm.exp")
      reference = File.join(dir, "gizmo_arm_v1.exp")
      FileUtils.cp(v2_path, trial)
      FileUtils.cp(v1_path, reference)

      command = cli(version: "2", engine: "eengine")
      expect { command.compare(trial, reference) }
        .to raise_error(Thor::Error, /eengine not found in PATH/)
    end
  end

  it "reports no changes without writing a file" do
    Dir.mktmpdir("suma_compare_same") do |dir|
      trial = File.join(dir, "gizmo_arm.exp")
      reference = File.join(dir, "gizmo_arm_old.exp")
      FileUtils.cp(v1_path, trial)
      FileUtils.cp(v1_path, reference)
      output = File.join(dir, "out.changes.yaml")

      command = cli(version: "2", engine: "native", output: output)
      expect { command.compare(trial, reference) }
        .to output(/No changes detected between schemas/).to_stdout
      expect(File).not_to exist(output)
    end
  end

  it "appends a new version to an existing changes file" do
    Dir.mktmpdir("suma_compare_versions") do |dir|
      trial = File.join(dir, "gizmo_arm.exp")
      reference = File.join(dir, "gizmo_arm_v1.exp")
      FileUtils.cp(v2_path, trial)
      FileUtils.cp(v1_path, reference)
      output = File.join(dir, "out.changes.yaml")

      cli(version: "1", engine: "native", output: output)
        .compare(trial, reference)
      cli(version: "2", engine: "native", output: output)
        .compare(trial, reference)

      change = Expressir::Changes::SchemaChange.from_file(output)
      expect(change.versions.map(&:version)).to eq([1, 2])
    end
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
