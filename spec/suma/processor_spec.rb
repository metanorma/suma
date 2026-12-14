# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require "suma/processor"

RSpec.describe Suma::Processor do
  def write_file(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  def create_minimal_project(project)
    write_file(
      File.join(project, "schemas/resources/demo_schema/demo_schema.exp"),
      "SCHEMA demo_schema;\nEND_SCHEMA;\n",
    )
    write_file(
      File.join(project, "documents/part1/schemas.yaml"),
      <<~YAML,
        schemas:
          demo_schema:
            path: ../../schemas/resources/demo_schema/demo_schema.exp
      YAML
    )
    write_file(File.join(project, "documents/part1/document.adoc"), "= Demo\n")
    write_file(File.join(project, "documents/part1/collection.yml"),
               part_collection_yaml)
    write_file(File.join(project, "collection.yml"), site_collection_yaml)
    write_file(File.join(project, "metanorma.yml"),
               "metanorma:\n  source:\n    files:\n      - collection.yml\n")
  end

  def part_collection_yaml
    <<~YAML
      directives:
        - documents-inline
      bibdata:
        title:
          - language: en
            content: Demo part
        type: collection
        docid:
          type: iso
          id: "1"
      manifest:
        level: collection
        title: Demo
        docref:
          - fileref: document.adoc
            identifier: part1
    YAML
  end

  def site_collection_yaml
    <<~YAML
      directives:
        - documents-inline
      bibdata:
        title:
          - language: en
            content: Demo collection
        type: collection
        docid:
          type: iso
          id: demo
      manifest:
        level: collection
        title: Demo
        docref:
          - file: documents/part1/collection.yml
    YAML
  end

  describe "#initialize" do
    it "stores configuration" do
      processor = described_class.new(
        metanorma_yaml_path: "metanorma.yml",
        schemas_all_path: "schemas.yml",
        compile: false,
        output_directory: "_site",
      )

      expect(processor.metanorma_yaml_path).to eq("metanorma.yml")
      expect(processor.schemas_all_path).to eq("schemas.yml")
      expect(processor.compile_flag).to be(false)
      expect(processor.output_directory).to eq("_site")
    end

    it "defaults compile to true" do
      processor = described_class.new(
        metanorma_yaml_path: "metanorma.yml",
        schemas_all_path: "schemas.yml",
      )

      expect(processor.compile_flag).to be(true)
    end

    it "defaults output_directory to _site" do
      processor = described_class.new(
        metanorma_yaml_path: "metanorma.yml",
        schemas_all_path: "schemas.yml",
      )

      expect(processor.output_directory).to eq("_site")
    end
  end

  describe "#run" do
    it "resolves paths from the site manifest dir regardless of caller cwd" do
      Dir.mktmpdir do |root|
        project = File.join(root, "metanorma", "project")
        caller_dir = File.join(root, "elsewhere")
        FileUtils.mkdir_p(caller_dir)
        create_minimal_project(project)
        schemas_path = File.join(project, "schemas.yml")

        Dir.chdir(caller_dir) do
          described_class.new(
            metanorma_yaml_path: File.join(project, "metanorma.yml"),
            schemas_all_path: schemas_path,
            compile: false,
          ).run
        end

        expect(File.read(schemas_path)).to include("demo_schema")
      end
    end

    it "handles a site manifest listing standalone .adoc documents" do
      Dir.mktmpdir do |project|
        write_file(File.join(project, "documents/part2/document.adoc"),
                   "= Vocabulary\n")
        manifest = File.join(project, "metanorma-part2.yml")
        write_file(
          manifest,
          <<~YAML,
            metanorma:
              source:
                files:
                  - documents/part2/document.adoc
          YAML
        )
        expect do
          described_class.new(
            metanorma_yaml_path: manifest,
            schemas_all_path: File.join(project, "schemas-part2.yml"),
            compile: false,
          ).run
        end.not_to raise_error
      end
    end
  end
end
