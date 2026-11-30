# frozen_string_literal: true

require "expressir"

module Suma
  # Warms the on-disk parse cache through Expressir's native batch lane
  # instead of the per-schema loop. The per-schema from_file loop the
  # pipeline otherwise uses is ~6x slower than from_files on the same
  # schemas (measured on the iso-10303 corpus, expressir 2.5.1: 27.9s
  # vs 4.8s per 40 schemas). The loader parses cache misses in chunks,
  # stores each model through SchemaCache#store_parsed, and
  # materializes nothing on the schemas themselves: consumers keep
  # their lazy fetch-from-cache path and the exporter's per-worker
  # release semantics, so the resident-model footprint is unchanged.
  #
  # Without a persistent cache (SUMA_SCHEMA_CACHE_DIR unset) there is
  # nowhere to park the batch results, so the loader is a no-op and
  # the build keeps its per-schema parse behavior.
  class SchemaBatchLoader
    CHUNK = 32

    def initialize(schemas, cache)
      @schemas = schemas
      @cache = cache
    end

    def warm
      return unless @cache.persistent?

      misses = @schemas.reject { |schema| cached?(schema) }
      log_pending(misses)
      misses.each_slice(CHUNK) { |chunk| warm_chunk(chunk) }
    end

    private

    def log_pending(misses)
      return if misses.empty?

      Utils.log "[batch-parse] #{misses.size} schema(s) to parse " \
                "(#{@schemas.size - misses.size} already cached)"
    end

    def cached?(schema)
      @cache.parsed_cached?(source_of(schema))
    end

    def warm_chunk(chunk)
      repo = Expressir::Express::Parser.from_files(
        chunk.map { |schema| schema.path.to_s },
      )
      repo.files.zip(chunk) { |exp_file, schema| store_model(exp_file, schema) }
    end

    def store_model(exp_file, schema)
      # A file that fails to parse comes back nil without an error
      # object; the log names it, and the schema's own lazy parse
      # raises the real SchemaParseFailure at its use site, matching
      # the per-schema behavior this loader replaces.
      unless exp_file
        Utils.log "[batch-parse] #{schema.id}: parse failed; " \
                  "the schema's own parse will report it"
        return
      end

      @cache.store_parsed(source_of(schema), exp_file)
    end

    def source_of(schema)
      File.read(schema.path.to_s, encoding: "UTF-8")
    end
  end
end
