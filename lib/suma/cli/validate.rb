# frozen_string_literal: true

require "thor"

module Suma
  module Cli
    # Validate command group. Thin Thor adapter around
    # +Suma::LinkValidation+ — argument parsing, result presentation.
    # All orchestration (manifest loading, link extraction, schema
    # indexing, validation) lives in the deep module and is reachable
    # from specs without invoking Thor.
    class Validate < Thor
      def self.exit_on_failure?
        true
      end
      desc "links SCHEMAS_FILE DOCUMENTS_PATH [OUTPUT_FILE]",
           "Extract and validate express links without creating intermediate file"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"
      def links(schemas_file = "schemas-srl.yml",
                documents_path = "documents",
                output_file = "validation_results.txt")
        result = LinkValidation.new(
          schemas_file: schemas_file,
          documents_path: documents_path,
          output_file: output_file,
        ).call
        emit_sarif(options[:sarif],
                   Suma::Diagnostics::Adapters.links(result.unresolved))
        puts LinkValidation.generate_summary(result) unless sarif_stdout?
      end

      desc "closure SCHEMAS_MANIFEST [DOCUMENTS_PATH]",
           "Validate referential closure: every EXPRESS-internal reference " \
           "resolves; optionally merge documentation-layer link failures"
      option :format, type: :string, default: "terminal",
                      desc: "Report format: terminal, json, yaml, " \
                            "or sarif (stdout)"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"
      def closure(schemas_manifest_file, documents_path = nil)
        graph = CorpusGraph.from_manifest(schemas_manifest_file)
        violations = ClosureValidator.new(graph)
          .validate_manifest(schemas_manifest_file)
        if documents_path
          violations += documentation_violations(schemas_manifest_file,
                                                 documents_path)
        end
        emit_closure_report(violations)
      end

      desc "mappings DOCUMENTS_PATH",
           "Validate module mapping.yaml links and reference paths " \
           "against the parsed module corpus; only NEW drift " \
           "(not in the baseline) fails"
      option :baseline, type: :string, default: nil,
                        desc: "Baseline YAML path (default: " \
                              "mapping-drift-baseline.yml under DOCUMENTS_PATH)"
      option :write_baseline, type: :boolean, default: false,
                              desc: "Write the scanned drift as the new " \
                                    "baseline instead of checking"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"
      def mappings(documents_path = "documents")
        drift = MappingDrift.new(documents_path)
        path = options[:baseline] || default_baseline_path(documents_path)

        return write_baseline(drift, path) if options[:write_baseline]

        assert_baseline!(path)
        report, fresh = drift.check(path)
        emit_mapping_sarif(fresh, documents_path)
        fail_on_new_drift(report, fresh, path)
      end

      desc "anchors SCHEMA_DOCS_PATH",
           "Validate rendered schema docs: every Expressir cross-reference " \
           "and in-page link resolves to an anchor in its HTML"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"
      def anchors(schema_docs_path = "schema_docs")
        violations = AnchorValidator.new(schema_docs_path).validate
        emit_sarif(options[:sarif],
                   Suma::Diagnostics::Adapters.anchors(violations))
        if violations.empty?
          puts "All anchors resolve: no dead links." unless sarif_stdout?
          return
        end

        puts anchor_violation_lines(violations) unless sarif_stdout?
        raise Thor::Error,
              "Anchor validation failed: #{violations.size} dead link(s)"
      end

      desc "svgmap SCHEMAS_MANIFEST",
           "Source-layer svgmap gate: every `__expressg` [.svgmap] block's " \
           "image exists, and its ordinal markers match the SVG's " \
           "anchor-wrapped shapes (exit 1 on violations)"
      option :baseline, type: :string, default: nil,
                        desc: "Baseline YAML path (default: " \
                              "svgmap-baseline.yml beside the manifest)"
      option :write_baseline, type: :boolean, default: false,
                              desc: "Write the scanned violations as the " \
                                    "new baseline instead of checking"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"
      def svgmap(schemas_manifest_file)
        result = Suma::SvgmapValidator.new.validate_manifest(
          schemas_manifest_file,
        )
        print_svgmap_summary(result) unless sarif_stdout?
        path = options[:baseline] || default_svgmap_baseline_path(
          schemas_manifest_file,
        )
        return write_svgmap_baseline(result, path) if options[:write_baseline]

        assert_svgmap_baseline!(result, path, schemas_manifest_file)
      end

      MAX_DETAIL_LINES = 20

      private

      def anchor_violation_lines(violations)
        violations.map { |v| "#{v.file}: #{v.link} — #{v.reason}" }.join("\n")
      end

      def print_svgmap_summary(result)
        puts "svgmap: #{result.checked_schemas} schemas, " \
             "#{result.checked_blocks} blocks checked, " \
             "#{result.violations.size} violations"
      end

      def print_svgmap_violations(violations)
        violations.group_by(&:type).each do |type, group|
          puts "#{type}: #{group.size}"
          group.first(MAX_DETAIL_LINES)
            .each { |v| puts "  #{v.file}: #{v.detail}" }
          remaining = group.size - MAX_DETAIL_LINES
          puts "  ... +#{remaining} more" if remaining.positive?
        end
      end

      def default_svgmap_baseline_path(schemas_manifest_file)
        File.join(File.dirname(schemas_manifest_file),
                  "svgmap-baseline.yml")
      end

      def write_svgmap_baseline(result, path)
        File.write(path, SvgmapValidator::Report
          .from_violations(result.violations).to_yaml)
        puts "svgmap baseline written: #{result.violations.size} " \
             "entrie(s) -> #{path}"
      end

      # Only NEW violations fail: the committed baseline floors the
      # standing source defects (WG 12 figure-source follow-up), the
      # MappingDrift pattern.
      def assert_svgmap_baseline!(result, path, manifest_path = nil)
        unless File.file?(path)
          raise Thor::Error, "no svgmap baseline at #{path} - generate " \
                             "one with --write-baseline and commit it"
        end

        fresh = fresh_svgmap_violations(result, path)
        emit_svgmap_sarif(fresh, manifest_path)
        print_svgmap_violations(fresh) unless sarif_stdout?
        return if fresh.empty?

        raise Thor::Error, "#{fresh.size} new svgmap violation(s) vs " \
                           "#{path}"
      end

      def emit_svgmap_sarif(violations, manifest_path)
        return unless options[:sarif] && manifest_path

        results = Suma::Diagnostics::Adapters.svgmap(
          violations, base_dir: File.dirname(File.expand_path(manifest_path))
        )
        SarifOutput.write(options[:sarif], results)
      end

      def fresh_svgmap_violations(result, path)
        known = SvgmapValidator::Report.from_yaml(File.read(path)).keys
        result.violations
          .reject { |v| known.include?(v.key) }
          .uniq(&:key)
      end

      # Print the closure report and raise on any unresolved reference.
      def emit_closure_report(violations)
        results = Suma::Diagnostics::Adapters.closure(violations)
        return emit_closure_sarif(violations, results) if sarif_closure_output?

        emit_sarif(options[:sarif], results)
        emit_closure_human(violations)
      end

      def sarif_closure_output?
        options[:format] == "sarif" || sarif_stdout?
      end

      def emit_closure_sarif(violations, results)
        if options[:sarif] && options[:sarif] != "-"
          SarifOutput.write(options[:sarif], results)
        end
        $stdout.write(Suma::Diagnostics::Sarif.serialize(results))
        return if violations.empty?

        raise_closure_failure(violations)
      end

      def emit_closure_human(violations)
        if violations.empty?
          puts closure_success_message
          return
        end

        puts format_closure_report(violations)
        raise_closure_failure(violations)
      end

      def raise_closure_failure(violations)
        raise Thor::Error,
              "Referential closure failed: #{violations.size} unresolved " \
              "reference(s)"
      end

      def closure_success_message
        case options[:format]
        when "json"
          require "json"
          { "violations" => [] }.to_json
        when "yaml"
          require "yaml"
          { "violations" => [] }.to_yaml
        else
          "Referential closure OK: all references resolve."
        end
      end

      def format_closure_report(violations)
        case options[:format]
        when "json"
          require "json"
          { "violations" => violations.map(&:to_h) }.to_json
        when "yaml"
          require "yaml"
          { "violations" => violations.map(&:to_h) }.to_yaml
        else
          violations.map { |v| format_closure_line(v) }
            .sort
            .join("\n")
        end
      end

      def format_closure_line(violation)
        location = [violation.file, violation.line].compact.join(":")
        "[#{violation.kind}] #{violation.schema_id}/#{violation.owner_id} " \
          "#{violation.reference} (#{location}) — #{violation.reason}"
      end

      # Merge documentation-layer link failures into the closure report:
      # the same unresolved-reference predicate, applied by the doc-layer
      # extractor.
      def documentation_violations(schemas_file, documents_path)
        result = LinkValidation.new(
          schemas_file: schemas_file,
          documents_path: documents_path,
          output_file: nil,
        ).call
        result.unresolved.map { |issue| documentation_violation(issue) }
      rescue StandardError => e
        Utils.log "documentation-layer validation skipped: #{e.message}"
        []
      end

      def documentation_violation(issue)
        ClosureValidator::UnresolvedReference.new(
          file: issue.file.to_s,
          line: issue.line,
          schema_id: issue.link.to_s.split(".").first,
          owner_id: "(documentation)",
          kind: "documentation",
          reference: issue.link,
          reason: issue.reason,
        )
      end

      def default_baseline_path(documents_path)
        File.join(documents_path, "mapping-drift-baseline.yml")
      end

      def assert_baseline!(path)
        return if File.file?(path)

        raise Thor::Error, "no baseline at #{path} — generate one with " \
                           "--write-baseline and commit it"
      end

      def emit_mapping_sarif(fresh, documents_path)
        target = options[:sarif]
        return unless target

        results = Suma::Diagnostics::Adapters.mappings(
          fresh, documents_path: documents_path
        )
        SarifOutput.write(target, results)
      end

      def emit_sarif(target, results)
        return unless target

        SarifOutput.write(target, results)
      end

      def sarif_stdout?
        options[:sarif] == "-"
      end

      def fail_on_new_drift(report, fresh, path)
        unless sarif_stdout?
          say "#{report.entries.size} drift entr(ies), " \
              "#{fresh.size} new vs #{path}"
        end
        return if fresh.empty?

        raise Thor::Error,
              "#{fresh.size} new mapping drift:\n#{fresh.join("\n")}"
      end

      def write_baseline(drift, path)
        report = drift.scan
        File.write(path, report.to_yaml)
        say "baseline written: #{path} (#{report.entries.size} entries)"
      end
    end
  end
end
