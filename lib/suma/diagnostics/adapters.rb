# frozen_string_literal: true

require "pathname"

module Suma
  module Diagnostics
    # Translates each validator's native findings into the uniform
    # diagnostics result list consumed by {Sarif}.
    module Adapters
      SVGMAP_RULES = {
        "missing_image" => "SUMA_SVGMAP_MISSING_IMAGE",
        "missing_shape" => "SUMA_SVGMAP_MISSING_SHAPE",
        "unlisted_shape" => "SUMA_SVGMAP_UNLISTED_SHAPE",
        "unreadable_file" => "SUMA_SVGMAP_UNREADABLE_FILE",
      }.freeze

      module_function

      # @param violations [Array<ClosureValidator::UnresolvedReference>]
      # @return [Array<Hash>]
      def closure(violations)
        violations.map do |violation|
          {
            rule_id: "SUMA_CLOSURE_UNRESOLVED",
            message: closure_message(violation),
            file: violation.file,
            line: violation.line,
            full_description: violation.reason,
          }
        end
      end

      def closure_message(violation)
        "[#{violation.kind}] #{violation.schema_id}/#{violation.owner_id} " \
          "#{violation.reference}: #{violation.reason}"
      end

      # @param issues [Array<LinkValidationResult>]
      # @return [Array<Hash>]
      def links(issues)
        issues.map do |issue|
          {
            rule_id: "SUMA_LINK_UNRESOLVED",
            message: "<<express:#{issue.link}>>: #{issue.reason}",
            file: issue.file.to_s,
            line: issue.line,
          }
        end
      end

      # @param issues [Array<LinkValidationResult>]
      # @return [Array<Hash>]
      def anchors(issues)
        issues.map do |issue|
          {
            rule_id: "SUMA_ANCHOR_DEAD",
            message: "#{issue.link}: #{issue.reason}",
            file: issue.file.to_s,
            line: issue.line,
          }
        end
      end

      # @param violations [Array<SvgmapValidator::Violation>]
      # @param base_dir [String] manifest directory the violation file
      #   paths are relative to
      # @return [Array<Hash>]
      def svgmap(violations, base_dir: nil)
        violations.map do |violation|
          {
            rule_id: svgmap_rule(violation.type),
            message: "#{violation.type}: #{violation.detail}",
            file: expand_path(violation.file, base_dir),
          }
        end
      end

      def svgmap_rule(type)
        SVGMAP_RULES.fetch(type.to_s) do
          raise ArgumentError, "unknown svgmap violation type: #{type.inspect}"
        end
      end

      # @param keys [Array<String>] MappingDrift entry keys
      #   ("<module mapping path>|<kind>|<detail>")
      # @param documents_path [String] base the key paths are relative to
      # @return [Array<Hash>]
      def mappings(keys, documents_path:)
        keys.map do |key|
          path, kind, detail = key.to_s.split("|", 3)
          {
            rule_id: "SUMA_MAPPING_DRIFT",
            message: [kind, detail].compact.join(": "),
            file: expand_path(path, documents_path),
          }
        end
      end

      # @param report [Hash] Delivery::SiteVerifier report
      # @param site_dir [String] site directory the source paths are
      #   relative to
      # @return [Array<Hash>]
      def delivery(report, site_dir:)
        broken_link_results(report, site_dir) +
          broken_fragment_results(report, site_dir) +
          broken_hotspot_results(report, site_dir)
      end

      def broken_link_results(report, site_dir)
        Array(report["broken_links"]).map do |entry|
          {
            rule_id: "SUMA_DELIVERY_BROKEN_LINK",
            message: "broken link: #{entry['href']}",
            file: expand_path(entry["source"], site_dir),
          }
        end
      end

      def broken_fragment_results(report, site_dir)
        Array(report["broken_fragments"]).map do |entry|
          {
            rule_id: "SUMA_DELIVERY_BROKEN_FRAGMENT",
            message: "broken fragment: #{entry['href']} " \
                     "(target #{entry['target_file']})",
            file: expand_path(entry["source"], site_dir),
          }
        end
      end

      def broken_hotspot_results(report, site_dir)
        Array(report["hotspots_broken"]).map do |entry|
          {
            rule_id: "SUMA_DELIVERY_BROKEN_HOTSPOT",
            message: "broken svgmap hotspot: #{entry['href']}",
            file: expand_path(entry["source"], site_dir),
          }
        end
      end

      def expand_path(file, base_dir)
        return nil if file.nil?
        return file.to_s if base_dir.nil? || Pathname.new(file.to_s).absolute?

        File.expand_path(file.to_s, base_dir.to_s)
      end
    end
  end
end
