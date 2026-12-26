# frozen_string_literal: true

require "etc"
require "fileutils"

module Suma
  # Exports EXPRESS schemas to a directory, with optional ZIP packaging.
  #
  # Pure sink: the exporter accepts already-loaded +Suma::ExpressSchema+
  # instances and writes their content to disk. Construction of those
  # instances (with the right +output_path+ and +is_standalone_file+
  # flags) is the caller's responsibility — the exporter does not
  # reach across the seam to inspect manifest entries or classify
  # schema types itself.
  #
  # This is a deep module: a small interface (one +export+ method, one
  # option hash) backed by save_exp + zip packaging. The CLI and
  # SchemaCollection adapters construct ExpressSchema instances; the
  # exporter never inspects their shape.
  class SchemaExporter
    attr_reader :schemas, :output_path, :options

    def initialize(schemas:, output_path:, options: {})
      @schemas = schemas
      @output_path = Pathname.new(output_path).expand_path
      @options = default_options.merge(options)
      @cache = build_cache
    end

    def export
      Utils.log "Exporting schemas to: #{output_path}"

      export_to_directory(schemas)
      create_zip_archive if options[:create_zip]

      Utils.log "Export complete!"
    end

    private

    def default_options
      {
        annotations: false,
        create_zip: false,
        structure: :preserve,
        # Cold-parse parallelism by default: the parsanol parse is the
        # dominant cost of a vanilla (no cache) build and is GVL-free
        # (Rust), so N workers is a near-N-fold cut. Pass jobs: to pin it.
        jobs: Etc.nprocessors,
      }
    end

    def export_to_directory(schemas)
      run_pool_export(schemas)
    rescue SystemStackError
      # One pathological schema (a very deep AST) can overflow the
      # worker threads' ~1 MB stack. The main thread has the full OS
      # stack and every completed export is cached, so the retry only
      # pays for the schemas that did not finish.
      Utils.log "[export] worker thread stack exhausted; " \
                "retrying the remaining schemas on the main thread"
      schemas.each { |schema| export_single_schema(schema) }
    end

    def run_pool_export(schemas)
      WorkerPool.new(size: options[:jobs]).map(schemas) do |schema|
        export_single_schema(schema)
      end
    end

    # Reuse cached plain/annotated output when the schema source is unchanged,
    # otherwise generate it via +save_exp+ and cache the result. The Expressir
    # parse (the cost) happens only on a cache miss. Caching is an orchestration
    # concern, so it lives here in the service rather than in the ExpressSchema
    # data model.
    def export_single_schema(schema)
      export_content(schema)
    ensure
      schema.release_parsed
    end

    def export_content(schema)
      source = File.read(schema.path.to_s, encoding: "UTF-8")
      cached = @cache.fetch(source, annotations: options[:annotations])
      if cached
        write_cached(schema, cached)
      else
        generate_and_cache(schema, source)
      end
    end

    def generate_and_cache(schema, source)
      schema.save_exp(with_annotations: options[:annotations])
      content = File.read(schema.filename_plain)
      @cache.store(source, annotations: options[:annotations], content: content)
    end

    def write_cached(schema, content)
      relative = Pathname.new(schema.filename_plain).relative_path_from(Dir.pwd)
      Utils.log "Save schema (cached): #{relative}"
      FileUtils.mkdir_p(File.dirname(schema.filename_plain))
      File.write(schema.filename_plain, content)
    end

    # A shared, content-addressed cache when a cache directory is configured
    # (via the +:cache_dir+ option or the SUMA_SCHEMA_CACHE_DIR environment
    # variable), otherwise a null cache (caching disabled).
    def build_cache
      SchemaCache.build(options)
    end

    # rubocop:disable-next Metrics/MethodLength
    def create_zip_archive
      require "omnizip"

      zip_path = "#{output_path}.zip"
      Utils.log "Creating ZIP archive: #{zip_path}"

      Omnizip::Zip::File.open(zip_path, create: true) do |zipfile|
        Dir.glob("#{output_path}/**/*").each do |file|
          next if File.directory?(file)

          relative_path = file.sub("#{output_path}/", "")
          zipfile.add(relative_path, file)
        end
      end

      Utils.log "ZIP archive created: #{zip_path}"
    end
  end
end
