# frozen_string_literal: true

# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength
require "suma"
require "fileutils"
require "tmpdir"

RSpec.describe Suma::SchemaBatchLoader do
  let(:temp_dir) { Dir.mktmpdir }
  let(:cache) { Suma::SchemaCache.new(File.join(temp_dir, "cache")) }

  let(:schema_one) do
    <<~EXPRESS
      (* first fixture *)
      SCHEMA batch_one;
        ENTITY shared_entity;
          attr : STRING;
        END_ENTITY;
      END_SCHEMA;
    EXPRESS
  end

  let(:schema_two) do
    <<~EXPRESS
      (* second fixture *)
      SCHEMA batch_two;
        USE FROM batch_one (shared_entity);
        ENTITY dependent;
          base : shared_entity;
        END_ENTITY;
      END_SCHEMA;
    EXPRESS
  end

  let(:schemas) do
    one_path = File.join(temp_dir, "batch_one.exp")
    two_path = File.join(temp_dir, "batch_two.exp")
    File.write(one_path, schema_one)
    File.write(two_path, schema_two)
    [
      Suma::ExpressSchema.new(id: "batch_one", path: one_path,
                              output_path: temp_dir, cache: cache),
      Suma::ExpressSchema.new(id: "batch_two", path: two_path,
                              output_path: temp_dir, cache: cache),
    ]
  end

  after { FileUtils.rm_rf(temp_dir) }

  it "stores a parsed model for every schema through one batch parse" do
    described_class.new(schemas, cache).warm

    schemas.each do |schema|
      source = File.read(schema.path.to_s, encoding: "UTF-8")
      model = cache.fetch_parsed(source)
      expect(model).not_to be_nil
      expect(model.schemas.first.id).to eq(schema.id)
    end
  end

  it "serves the schemas' parses from the store, not fresh parser runs" do
    loader = described_class.new(schemas, cache)
    loader.warm
    expect(cache.hits).to eq(0)

    schemas.each(&:parsed)

    expect(cache.hits).to eq(2)
    expect(cache.misses).to eq(0)
  end

  it "re-parses only the schema whose cache entry is missing" do
    described_class.new(schemas, cache).warm

    two_source = File.read(schemas[1].path.to_s, encoding: "UTF-8")
    two_entry = cache.parsed_entry_path(two_source)
    kept_mtime = File.mtime(two_entry)

    one_source = File.read(schemas[0].path.to_s, encoding: "UTF-8")
    FileUtils.rm_f(cache.parsed_entry_path(one_source))

    described_class.new(schemas, cache).warm

    expect(File.file?(cache.parsed_entry_path(one_source))).to be(true)
    expect(File.mtime(two_entry)).to eq(kept_mtime)
  end

  it "is a no-op without a persistent cache" do
    expect do
      described_class.new(schemas, Suma::NullCache.new).warm
    end.not_to raise_error
  end

  it "resolves cross-schema references through the corpus repository" do
    described_class.new(schemas, cache).warm

    source = File.read(schemas[1].path.to_s, encoding: "UTF-8")
    dependent = cache.fetch_parsed(source).schemas.first.entities.first
    domain = dependent.attributes.first.type
    expect(domain.base_path).not_to be_nil
  end
end
# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
