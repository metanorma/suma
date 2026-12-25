# frozen_string_literal: true

require "metanorma"
require "expressir"

module Suma
  class Processor
    # Emitted collection manifest that both the normal and staged builds render.
    COLLECTION_OUTPUT_PATH = "collection-output.yaml"

    attr_reader :metanorma_yaml_path, :output_directory, :schemas_all_path,
                :compile_flag

    def initialize(metanorma_yaml_path:, schemas_all_path:, compile: true,
                   output_directory: "_site", staged: false,
                   staged_workers: 1, staged_batch_size: nil,
                   staged_shard: nil, staged_shard_isolate: nil,
                   staged_shard_exclude: nil,
                   staged_reinflate_shard: nil,
                   incremental: false, state_file: nil, jobs: 1,
                   provenance_file: nil, sign_method: nil, sign_key: nil,
                   no_valid: false, unresolved_eref_markers: false,
                   ext: nil)
      @metanorma_yaml_path = metanorma_yaml_path
      @schemas_all_path = schemas_all_path
      @compile_flag = compile
      @output_directory = output_directory
      # Opt-in memory-bounded staged build (metanorma/suma#94); the default
      # single-process build below is unchanged when false.
      @staged = staged
      @staged_workers = staged_workers
      @staged_batch_size = staged_batch_size
      @staged_shard = staged_shard
      @staged_shard_isolate = staged_shard_isolate
      @staged_shard_exclude = staged_shard_exclude
      @staged_reinflate_shard = staged_reinflate_shard
      @incremental = incremental
      @state_file = state_file
      @jobs = jobs
      @provenance_file = provenance_file
      @sign_method = sign_method
      @sign_key = sign_key
      # Skip Metanorma document validation (metanorma `--no-valid`). Opt-in:
      # for collections whose flavor's validators are still in flight.
      @no_valid = no_valid
      @ext = ext
      @unresolved_eref_markers = unresolved_eref_markers
    end

    def run
      site_root = prepare_paths
      Dir.chdir(site_root) do
        Utils.log "Current directory: #{Dir.getwd}, " \
                  "writing #{@resolved_schemas_all_path}..."

        site_config = Suma::SiteConfig::Config.from_file(@manifest_path)

        if standalone_documents?(site_config)
          run_standalone(site_config)
        else
          run_collection(site_config)
        end

        write_provenance
        nil
      end
    end

    private

    def prepare_paths
      site_root = File.dirname(File.expand_path(metanorma_yaml_path))
      @manifest_path = File.basename(metanorma_yaml_path)
      @resolved_schemas_all_path = resolve_caller_path(schemas_all_path,
                                                       site_root)
      @resolved_provenance_file = expand_optional(@provenance_file)
      @resolved_sign_key = expand_optional(@sign_key)
      @resolved_state_file = expand_optional(@state_file)
      site_root
    end

    def resolve_caller_path(path, site_root)
      expanded = File.expand_path(path)
      if expanded.start_with?("#{site_root}#{File::SEPARATOR}")
        expanded.delete_prefix("#{site_root}#{File::SEPARATOR}")
      else
        expanded
      end
    end

    def expand_optional(path)
      path ? File.expand_path(path) : nil
    end

    def standalone_documents?(site_config)
      files = site_config.metanorma&.source&.files || []
      files.any? && files.all? { |path| path.end_with?(".adoc") }
    end

    def run_standalone(site_config)
      @standalone_sources = site_config.metanorma.source.files
      return unless @compile_flag

      compiler = Metanorma::Compile.new
      @standalone_sources.each do |doc_path|
        Utils.log "Compiling standalone document: #{doc_path}..."
        compiler.compile(doc_path, **standalone_compile_options(doc_path))
      end
    end

    def standalone_compile_options(doc_path)
      compile_flags.merge(
        output_dir: File.dirname(doc_path),
        base_dir: Dir.getwd,
      )
    end

    def run_collection(site_config)
      collection_config = export_schema_config(site_config)

      return unless @compile_flag

      Utils.log "Compiling schema collection..."
      compile_schema(@resolved_schemas_all_path, collection_config)
      compile_collection(collection_config, output_directory)
    end

    def write_provenance
      return unless @resolved_provenance_file

      Provenance.write(
        @resolved_provenance_file,
        inputs: provenance_inputs,
        outputs: provenance_outputs,
        exclude: provenance_excludes,
      )
      if @sign_method
        signature = Provenance.sign(
          @resolved_provenance_file, method: @sign_method, key: @resolved_sign_key
        )
        Utils.log "Signed build provenance (#{@sign_method}): #{signature}"
      end
      Utils.log "Wrote build provenance: #{@resolved_provenance_file}"
    end

    def provenance_inputs
      if @standalone_sources
        [@manifest_path] + @standalone_sources
      else
        [@manifest_path, @resolved_schemas_all_path] + schema_source_paths
      end
    end

    def schema_source_paths
      manifest = Expressir::SchemaManifest.from_file(@resolved_schemas_all_path)
      manifest.schemas.map { |entry| entry.path.to_s }
    end

    def provenance_outputs
      if @standalone_sources
        @standalone_sources.map { |path| File.dirname(path) }.uniq
      else
        [COLLECTION_OUTPUT_PATH, "plain_schemas", "schema_docs",
         @output_directory]
      end
    end

    # Build metadata that is not site content: the site freshness state, the
    # staged-build store, and a provenance file written inside the output tree.
    def provenance_excludes
      excludes = [File.join(@output_directory, SiteBuild::STATE_FILE)]
      if @staged
        excludes << File.join(@output_directory,
                              StagedCollectionBuilder::STORE_DIRNAME)
        excludes << File.join(@output_directory, "_staged_reinflate")
      end
      excludes + provenance_artifacts.select { |path| within_output?(path) }
    end

    def provenance_artifacts
      return [] unless @resolved_provenance_file

      base = @resolved_provenance_file
      [base, "#{base}.minisig", "#{base}.bundle"]
    end

    def within_output?(path)
      full = File.expand_path(path)
      output = File.expand_path(@output_directory)
      full == output || full.start_with?("#{output}#{File::SEPARATOR}")
    end

    def export_schema_config(site_config)
      collection_config_path = site_config.metanorma.source.files.first
      collection_config = Suma::CollectionConfig.from_file(collection_config_path)
      collection_config.path = collection_config_path

      traverser = ManifestTraverser.new(collection_config.manifest)
      traverser.expand_schemas_only("schema_docs")

      exported_schema_config =
        traverser.export_schema_config(@resolved_schemas_all_path)
      exported_schema_config.path = @resolved_schemas_all_path
      exported_schema_config.to_file

      collection_config
    end

    def compile_schema(schemas_all_path, collection_config)
      col = Suma::SchemaCollection.new(
        config_yaml: schemas_all_path,
        manifest: collection_config.manifest,
        output_path_docs: "schema_docs",
        output_path_schemas: "plain_schemas",
        options: {
          annotations: false,
          incremental: @incremental,
          state_file: @resolved_state_file,
          jobs: @jobs,
          no_valid: @no_valid,
          ext: @ext,
        },
      )

      col.compile
    end

    def compile_collection(collection_config, output_directory)
      prepare_collection_manifest(collection_config)
      write_collection_manifest(collection_config)

      if site_build.current?
        Utils.log "Collection outputs are up to date; 0 documents rendered."
        return
      end

      Utils.log "Rendering collection site..."
      render_collection(collection_config, output_directory)
      canonicalizer.canonicalize_documents
      site_build.record
    end

    # Generated manifest identifiers are canonicalized in the model, before
    # serialization: patching the dumped YAML would preserve Psych's
    # value-dependent (random) quoting decision.
    def prepare_collection_manifest(collection_config)
      ManifestTraverser.new(collection_config.manifest)
        .remove_schemas_only_sources
      canonicalizer.canonicalize_manifest(collection_config.manifest)
    end

    def write_collection_manifest(collection_config)
      collection_config.to_file(COLLECTION_OUTPUT_PATH)
    end

    def render_collection(collection_config, output_directory)
      if @staged
        # The emitted manifest is the staging input; each member is compiled
        # in its own process and then reinflated into +output_directory+.
        StagedCollectionBuilder.new(
          collection_config_path: COLLECTION_OUTPUT_PATH,
          output_directory: output_directory,
          coverpage: collection_coverpage(collection_config),
          no_valid: @no_valid,
          unresolved_eref_markers: @unresolved_eref_markers,
          workers: @staged_workers,
          batch_size: @staged_batch_size ||
            StagedCollectionBuilder::DEFAULT_BATCH_SIZE,
          shard: @staged_shard,
          isolate: @staged_shard_isolate,
          exclude: @staged_shard_exclude,
          reinflate_shard: @staged_reinflate_shard,
        ).build
      else
        Metanorma::Collection.parse(COLLECTION_OUTPUT_PATH,
                                    novalid: @no_valid)
          .render(collection_options(collection_config, output_directory))
      end
    end

    def collection_options(collection_config, output_directory)
      {
        output_folder: output_directory,
        compile: compile_flags,
        coverpage: collection_coverpage(collection_config),
      }
    end

    def compile_flags
      { install_fonts: false }.tap do |flags|
        flags[:novalid] = true if @no_valid
        flags[:unresolved_eref_markers] = true if @unresolved_eref_markers
      end
    end

    def collection_coverpage(collection_config)
      collection_config.coverpage || "cover.html"
    end

    def site_build
      @site_build ||= SiteBuild.new(
        root: Dir.getwd,
        output_directory: output_directory,
        inputs: [@resolved_schemas_all_path || schemas_all_path],
      )
    end

    def canonicalizer
      @canonicalizer ||= OutputCanonicalizer.new(
        output_directory: output_directory,
        sources: site_build.source_files,
      )
    end
  end
end
