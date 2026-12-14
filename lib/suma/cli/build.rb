# frozen_string_literal: true

require "etc"
require "thor"

module Suma
  module Cli
    # Build command for building collections
    class Build < Thor
      desc "build METANORMA_SITE_MANIFEST",
           "Build collection specified in site manifest (`metanorma*.yml`)"
      option :compile, type: :boolean, default: true,
                       desc: "Compile or skip compile of collection"
      option :ext, type: :string, aliases: "-x",
                   desc: "Comma-separated schema-doc output formats " \
                         "(e.g. html) - overrides the template defaults"
      option :schemas_all_path, type: :string, aliases: "-s",
                                desc: "Generate file that contains all schemas in the collection."
      option :staged, type: :boolean, default: false,
                      desc: "Memory-bounded staged build: compile each member in " \
                            "its own process (sequential unless --staged-workers " \
                            "is given) and reinflate. For large collections that " \
                            "OOM a single-process build (suma#94)."
      option :staged_workers, type: :numeric, default: 1,
                              desc: "Concurrent staged render processes (batched " \
                                    "members per process; requires --staged)"
      option :staged_batch_size, type: :numeric,
                                 desc: "Members per staged render process " \
                                       "(default: 25)"
      option :staged_shard, type: :string,
                            desc: "Render only this shard of the collection " \
                                  "as INDEX/TOTAL (e.g. 2/8): stages every " \
                                  "INDEXth member and skips reinflate, so " \
                                  "disjoint shards can render concurrently " \
                                  "into a shared store (requires --staged)"
      option :staged_shard_isolate, type: :string,
                                    desc: "Stage only the single member " \
                                          "whose fileref contains this " \
                                          "slug (e.g. iso-10303-104) and " \
                                          "skip reinflate: gives a " \
                                          "mega-member a build run of its " \
                                          "own (requires --staged)"
      option :staged_shard_exclude, type: :string,
                                    desc: "Comma-separated fileref slugs " \
                                          "dropped from this shard's " \
                                          "selection: the members are " \
                                          "staged by a dedicated " \
                                          "--staged-shard-isolate leg " \
                                          "instead (requires " \
                                          "--staged-shard)"
      option :staged_reinflate_shard, type: :string,
                                      desc: "Reinflate only this shard of " \
                                            "the collection as INDEX/TOTAL " \
                                            "(e.g. 2/4): stage everything " \
                                            "(warm store = skips), render " \
                                            "the slice's members into the " \
                                            "site, so parallel reinflate " \
                                            "jobs over one store write " \
                                            "disjoint sections (requires " \
                                            "--staged)"
      option :incremental, type: :boolean, default: false,
                           desc: "Re-render only changed schemas and their " \
                                 "transitive dependents (state file defaults " \
                                 "to plain_schemas/.suma-build-state.json)"
      option :state_file, type: :string,
                          desc: "Path to the incremental build state file"
      option :jobs, type: :numeric, default: Etc.nprocessors,
                    desc: "Concurrent schema export workers (the parser " \
                          "releases the GVL, so this is true parallelism; " \
                          "document compilation remains sequential)"
      option :provenance, type: :string,
                          desc: "Write a provenance manifest (sha256 of inputs " \
                                "and outputs + toolchain versions) to this path"
      option :sign, type: :string, banner: "METHOD",
                    desc: "Sign the provenance manifest: minisign or sigstore"
      option :sign_key, type: :string,
                        desc: "Signing key (minisign requires it; sigstore " \
                              "signs keylessly when omitted)"
      option :no_valid, type: :boolean, default: false,
                        desc: "Skip Metanorma document validation " \
                              "(equivalent of metanorma --no-valid)"
      option :unresolved_eref_markers, type: :boolean, default: false,
                                       desc: "Emit <span class=\"unresolved-eref\"> " \
                                             "markers for cross-document erefs " \
                                             "(isodoc 3.7.9+; consumed by the " \
                                             "SRL stitcher)"

      def build(metanorma_site_manifest)
        unless File.exist?(metanorma_site_manifest)
          raise Errno::ENOENT, "Specified Metanorma site manifest file " \
                               "`#{metanorma_site_manifest}` not found."
        end

        # Allow errors to propagate
        run(metanorma_site_manifest, options)
      end

      private

      def run(manifest, options)
        Processor.new(
          metanorma_yaml_path: manifest,
          schemas_all_path: schemas_all_path(manifest, options),
          **processor_options(options),
          **staged_options(options),
        ).run
      end

      def schemas_all_path(manifest, options)
        return options[:schemas_all_path] if options[:schemas_all_path]

        dir = File.dirname(manifest)
        base = File.basename(manifest).gsub("metanorma", "schemas")
        dir == "." ? base : File.join(dir, base)
      end

      def processor_options(options)
        { compile: options[:compile],
          output_directory: "_site",
          incremental: options[:incremental],
          state_file: options[:state_file],
          jobs: options[:jobs],
          provenance_file: options[:provenance],
          sign_method: options[:sign],
          sign_key: options[:sign_key],
          no_valid: options[:no_valid],
          ext: options[:ext],
          unresolved_eref_markers: options[:unresolved_eref_markers] }
      end

      def staged_options(options)
        { staged: options[:staged],
          staged_workers: options[:staged_workers],
          staged_batch_size: options[:staged_batch_size],
          staged_shard: parse_shard(options[:staged_shard]),
          staged_shard_isolate: options[:staged_shard_isolate],
          staged_shard_exclude: parse_excludes(options[:staged_shard_exclude]),
          staged_reinflate_shard: parse_shard(options[:staged_reinflate_shard]) }
      end

      def parse_shard(value)
        return nil unless value

        index, total = value.split("/", 2).map { |p| Integer(p, 10) }
        unless total && index >= 0 && index < total
          raise ArgumentError,
                "--staged-shard expects INDEX/TOTAL with INDEX < TOTAL, " \
                "got #{value.inspect}"
        end

        [index, total]
      end

      def parse_excludes(value)
        return nil unless value

        slugs = value.split(",").map(&:strip).reject(&:empty?)
        if slugs.empty?
          raise ArgumentError,
                "--staged-shard-exclude expects at least one slug, " \
                "got #{value.inspect}"
        end

        slugs
      end

      def log_error(error)
        Utils.log "[ERROR] Error occurred during processing. See details below."
        Utils.log error
        Utils.log error.inspect
        Utils.log error.backtrace.join("\n")
      end
    end
  end
end
