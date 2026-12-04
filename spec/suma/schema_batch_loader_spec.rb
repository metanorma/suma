# frozen_string_literal: true

require "suma"
require "fileutils"
require "tmpdir"

SCHEMA_ONE = <<~EXPRESS
  (* first fixture *)
  SCHEMA batch_one;
    ENTITY shared_entity;
      attr : STRING;
    END_ENTITY;
  END_SCHEMA;
EXPRESS
SCHEMA_TWO = <<~EXPRESS
  (* second fixture *)
  SCHEMA batch_two;
    USE FROM batch_one (shared_entity);
    ENTITY dependent;
      base : shared_entity;
    END_ENTITY;
  END_SCHEMA;
EXPRESS

RSpec.describe Suma::SchemaBatchLoader do
  let(:temp_dir) { Dir.mktmpdir }
  let(:cache) { Suma::SchemaCache.new(File.join(temp_dir, "cache")) }

  let(:schemas) do
    one = File.join(temp_dir, "batch_one.exp")
    two = File.join(temp_dir, "batch_two.exp")
    File.write(one, SCHEMA_ONE)
    File.write(two, SCHEMA_TWO)
    %w[batch_one batch_two].zip([one, two]).map do |id, path|
      Suma::ExpressSchema.new(id: id, path: path, output_path: temp_dir,
                              cache: cache)
    end
  end

  def source_of(schema)
    File.read(schema.path.to_s, encoding: "UTF-8")
  end

  def ids_from_store
    schemas.map do |schema|
      model = cache.fetch_parsed(source_of(schema))
      model.schemas.first.id if model
    end
  end

  after { FileUtils.rm_rf(temp_dir) }

  it "stores every schema's model through one batch parse, keyed by id" do
    described_class.new(schemas, cache).warm
    expect(ids_from_store).to eq(%w[batch_one batch_two])
  end

  it "serves the schemas' parses from the store, not fresh parser runs" do
    described_class.new(schemas, cache).warm
    before = [cache.hits, cache.misses]
    schemas.each(&:parsed)
    expect(before + [cache.hits, cache.misses]).to eq([0, 0, 2, 0])
  end

  def entry_of(schema)
    cache.parsed_entry_path(source_of(schema))
  end

  def rewarmed_state(dropped, kept)
    loader = -> { described_class.new(schemas, cache).warm }
    loader.call
    FileUtils.rm_f(entry_of(dropped))
    loader.call
    [File.file?(entry_of(dropped)), File.mtime(entry_of(kept))]
  end

  it "re-parses only the schema whose cache entry is missing" do
    described_class.new(schemas, cache).warm
    kept_mtime = File.mtime(entry_of(schemas[1]))
    expect(rewarmed_state(schemas[0], schemas[1])).to eq([true, kept_mtime])
  end

  it "is a no-op without a persistent cache" do
    expect do
      described_class.new(schemas, Suma::NullCache.new).warm
    end.not_to raise_error
  end

  it "resolves cross-schema references through the corpus repository" do
    described_class.new(schemas, cache).warm
    dependent = cache.fetch_parsed(source_of(schemas[1])).schemas.first
    domain = dependent.entities.first.attributes.first.type
    expect(domain.base_path).not_to be_empty
  end
end
