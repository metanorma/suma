# frozen_string_literal: true

require "json"
require "pathname"

module Suma
  module Diagnostics
    # Builds SARIF 2.1.0 logs from the uniform diagnostics result list
    #   { rule_id:, level:, message:, file:, line:, region: }
    # (symbol or string keys). Output is deterministic: the rule catalog
    # is sorted by id, results by file/line/rule/message, and the JSON
    # key order is fixed by construction.
    class Sarif
      SCHEMA_URI = "https://json.schemastore.org/sarif-2.1.0.json"
      SARIF_VERSION = "2.1.0"
      INFORMATION_URI = "https://github.com/metanorma/suma"
      HELP_URI =
        "https://github.com/metanorma/suma/blob/main/README.adoc#sarif-diagnostics"

      # Stable rule catalog: id => [name, short description, full description].
      RULE_DEFINITIONS = {
        "SUMA_ANCHOR_DEAD" => [
          "AnchorDead",
          "Dead anchor in rendered schema docs",
          "A cross-reference or in-page link in a rendered schema " \
          "document points at no anchor.",
        ],
        "SUMA_CLOSURE_UNRESOLVED" => [
          "ClosureUnresolved",
          "Unresolved EXPRESS-internal reference",
          "A reference in the schema corpus does not resolve to a " \
          "declaration visible in scope.",
        ],
        "SUMA_DELIVERY_BROKEN_FRAGMENT" => [
          "DeliveryBrokenFragment",
          "Broken fragment in the stitched site",
          "A cross-page fragment href in the stitched delivery site " \
          "does not resolve to an anchor in its target page.",
        ],
        "SUMA_DELIVERY_BROKEN_HOTSPOT" => [
          "DeliveryBrokenHotspot",
          "Broken svgmap hotspot in the stitched site",
          "An SVG hotspot in the stitched delivery site points at a " \
          "missing page or anchor.",
        ],
        "SUMA_DELIVERY_BROKEN_LINK" => [
          "DeliveryBrokenLink",
          "Broken link in the stitched site",
          "A link href in the stitched delivery site points at a file " \
          "that does not exist.",
        ],
        "SUMA_LINK_UNRESOLVED" => [
          "LinkUnresolved",
          "Unresolved EXPRESS link",
          "An <<express:...>> link in a document does not resolve to a " \
          "schema element.",
        ],
        "SUMA_MAPPING_DRIFT" => [
          "MappingDrift",
          "Module mapping drift",
          "A module mapping.yaml link or reference path does not match " \
          "the parsed module corpus.",
        ],
        "SUMA_SVGMAP_MISSING_IMAGE" => [
          "SvgmapMissingImage",
          "Missing svgmap image",
          "An __expressg [.svgmap] block references an image file that " \
          "does not exist.",
        ],
        "SUMA_SVGMAP_MISSING_SHAPE" => [
          "SvgmapMissingShape",
          "Svgmap marker missing from SVG",
          "An ordinal marker in a [.svgmap] block has no anchor-wrapped " \
          "shape in its SVG.",
        ],
        "SUMA_SVGMAP_UNLISTED_SHAPE" => [
          "SvgmapUnlistedShape",
          "SVG shape missing from svgmap",
          "An anchor-wrapped SVG shape is not covered by any marker in " \
          "the [.svgmap] block.",
        ],
        "SUMA_SVGMAP_UNREADABLE_FILE" => [
          "SvgmapUnreadableFile",
          "Unreadable svgmap schema file",
          "A schema listed for svgmap validation could not be read.",
        ],
      }.transform_values(&:freeze).freeze

      DEFAULT_LEVEL = "error"
      LEVELS = {
        "error" => "error",
        "warning" => "warning",
        "warn" => "warning",
        "note" => "note",
        "info" => "note",
      }.freeze

      # @param results [Array<Hash>] uniform diagnostics results
      # @return [Hash] SARIF 2.1.0 log
      def self.build(results)
        new(results).build
      end

      # @param results [Array<Hash>] uniform diagnostics results
      # @return [String] deterministic single-line JSON with trailing newline
      def self.serialize(results)
        "#{JSON.generate(build(results))}\n"
      end

      def initialize(results)
        @results = Array(results)
      end

      # @return [Hash] SARIF 2.1.0 log
      def build
        {
          "$schema" => SCHEMA_URI,
          "version" => SARIF_VERSION,
          "runs" => [
            {
              "tool" => { "driver" => driver },
              "results" => normalized_results,
            },
          ],
        }
      end

      private

      def driver
        {
          "name" => "suma",
          "version" => Suma::VERSION,
          "informationUri" => INFORMATION_URI,
          "rules" => rules,
        }
      end

      def rules
        RULE_DEFINITIONS.keys.sort.map { |id| rule_descriptor(id) }
      end

      def rule_descriptor(id)
        name, short, full = RULE_DEFINITIONS.fetch(id)
        {
          "id" => id,
          "name" => name,
          "shortDescription" => { "text" => short },
          "fullDescription" => { "text" => full },
          "defaultConfiguration" => { "level" => DEFAULT_LEVEL },
          "helpUri" => HELP_URI,
        }
      end

      def normalized_results
        @results.map { |result| normalize_result(result) }
          .sort_by { |result| result_sort_key(result) }
      end

      def normalize_result(result)
        entry = result_header(result)
        locations = locations_for(result)
        entry["locations"] = locations if locations
        detail = full_description(result)
        entry["properties"] = { "fullDescription" => detail.to_s } if detail
        entry
      end

      def result_header(result)
        {
          "ruleId" => checked_rule_id(result),
          "level" => normalize_level(field(result, :level)),
          "message" => { "text" => field(result, :message).to_s },
        }
      end

      def checked_rule_id(result)
        rule_id = field(result, :rule_id)
        return rule_id if RULE_DEFINITIONS.key?(rule_id)

        raise ArgumentError, "unknown SARIF rule: #{rule_id.inspect}"
      end

      def full_description(result)
        field(result, :full_description) || field(result, :detail)
      end

      def normalize_level(level)
        level = DEFAULT_LEVEL if level.nil?
        LEVELS.fetch(level.to_s.downcase) do
          raise ArgumentError, "unknown SARIF level: #{level.inspect}"
        end
      end

      def locations_for(result)
        file = field(result, :file)
        return nil if file.nil? || file.to_s.empty?

        physical = {
          "artifactLocation" => { "uri" => normalized_uri(file) },
        }
        region = region_for(result)
        physical["region"] = region if region
        [{ "physicalLocation" => physical }]
      end

      def region_for(result)
        region = { "startLine" => field(result, :line) }.compact
        extra = field(result, :region)
        region.merge!(stringify_keys(extra)) if extra.is_a?(Hash)
        region.empty? ? nil : region
      end

      def stringify_keys(hash)
        hash.each_with_object({}) { |(key, value), out| out[key.to_s] = value }
      end

      def normalized_uri(file)
        base = Pathname.new(Dir.pwd).expand_path
        path = Pathname.new(file.to_s)
        absolute = path.absolute? ? path : base.join(path)
        absolute.expand_path.relative_path_from(base).to_s.tr("\\", "/")
      rescue ArgumentError
        file.to_s.tr("\\", "/")
      end

      def result_sort_key(result)
        physical = result.dig("locations", 0, "physicalLocation") || {}
        uri = physical.dig("artifactLocation", "uri").to_s
        line = physical.dig("region", "startLine") || 0
        [uri, line, result["ruleId"], result.dig("message", "text").to_s]
      end

      def field(result, key)
        return result[key] if result.key?(key)

        result[key.to_s]
      end
    end
  end
end
