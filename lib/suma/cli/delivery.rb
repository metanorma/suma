# frozen_string_literal: true

require "json"
require "thor"

module Suma
  module Cli
    # Stitched-delivery commands (introduced for TCSC410303-2952): enumerate
    # parts, merge independently rendered per-part bundles into one stitched
    # site, resolve their unresolved cross-document references, and verify
    # the result. Artifact names (SRL/SMRL/...) are corpus-side; this
    # surface is name-neutral and driven by whatever manifests the caller
    # points it at.
    class Delivery < Thor
      desc "verify SITE_DIR",
           "Verify every link in the stitched site resolves: cross-file " \
           "hrefs to files, fragments to anchors in their target. Without " \
           "--expectations the gate is zero broken links; with one, the " \
           "manifest's thresholds (broken_links_max included) govern. " \
           "Also censuses the page shape: build-directory paths, " \
           "incomplete listings, unpublished schema remarks, asciidoc " \
           "leaks, and the per-page img/link inventory. Intra-file " \
           "fragment hrefs are reported but do not fail."
      option :out, type: :string,
                   desc: "Also write the report as JSON to this path"
      option :no_fragments, type: :boolean, default: false,
                            desc: "Skip fragment checking (file existence only)"
      option :expectations, type: :string,
                            desc: "YAML manifest of site-shape thresholds " \
                                  "(sections_min, index_pages, " \
                                  "schema_attachments_min, schema_docs_min, " \
                                  "missing_express_max, broken_links_max, " \
                                  "diagnostics_max: category => rule => " \
                                  "max rows over the site's .err.html " \
                                  "files, forbidden_path_prefixes, " \
                                  "build_dir_references_max, " \
                                  "incomplete_listings_max, " \
                                  "missing_schema_remarks_max, " \
                                  "asciidoc_leaks_max); violations fail " \
                                  "the verify"
      option :inventory_baseline, type: :string,
                                  desc: "YAML ratchet baseline (page => " \
                                        "{imgs:, links:}) over the " \
                                        "per-page inventory; pages whose " \
                                        "counts changed fail the verify"
      option :sarif, type: :string, banner: "FILE",
                     desc: "Write SARIF 2.1.0 diagnostics to FILE " \
                           "(- for stdout)"

      def verify(site_dir)
        expectations = load_expectations
        result = Suma::Delivery::SiteVerifier
          .new(site_dir, **verify_options(expectations)).verify
        log_verify(result)
        emit_delivery_sarif(result.report, site_dir)
        verify_failures(result, failures(result, expectations))
      end

      # Without an expectations manifest the contract is zero broken
      # links. With one, broken_links_max IS the broken-link contract:
      # the unconditional raise would fire first and make the cap
      # unreachable (TRThurman, iso-10303#835). The inventory baseline,
      # when given, is its own gate: any page whose img/link counts
      # moved since the baseline fails, whatever the expectations mode.
      # Defined inside no_commands so Thor does not register a command
      # for a helper and warn about the missing usage/description on
      # every run.
      no_commands do
        def verify_failures(result, failures)
          if options[:expectations]
            raise "expectations violated: #{failures.join('; ')}" unless
              failures.empty?
          elsif result.broken_count.zero?
            nil
          else
            raise "broken links found (#{result.broken_count})"
          end
          raise_inventory_drift(result)
        end

        def raise_inventory_drift(result)
          return unless options[:inventory_baseline]

          changes = Suma::Delivery::PageInventory.changes(
            result.report["page_inventory"], load_baseline
          )
          return if changes.empty?

          raise "page inventory changed: " \
                "#{Suma::Delivery::PageInventory.format_changes(changes)}"
        end

        def load_baseline
          Suma::Delivery::PageInventory
            .load_baseline(File.read(options[:inventory_baseline]))
        end
      end

      desc "resolve-fragments SITE_DIR",
           "Assembly-time cross-page fragment resolution: repoint " \
           "same-page fragment hrefs whose target renders on exactly " \
           "one other page of the stitched site. Ambiguous matches are " \
           "left untouched."
      def resolve_fragments(site_dir)
        result = Suma::Delivery::CrossPageFragments.new(site_dir).repair
        Utils.log "Fragments: #{result[:own]} own-page fine, " \
                  "#{result[:remapped]} remapped cross-page, " \
                  "#{result[:ambiguous]} ambiguous left, " \
                  "#{result[:unresolved]} unresolved"
      end

      desc "bind-svgmaps SCHEMA_DOCS_DIR",
           "Assembly-time svgmap hotspot binding: rewrite the schema " \
           "doc pages' ordinal svgmap hotspots onto the owning schema " \
           "pages, driven by each page's presentation XML and checked " \
           "against the schema_docs anchor index; pages the published " \
           "tree carries without their build XMLs bind from their " \
           "stamps. Targets with no live anchor keep their ordinals."
      def bind_svgmaps(docs_dir)
        result = Suma::Delivery::SvgmapBinder.new(docs_dir).bind
        Utils.log "Svgmaps: #{result.bound} hotspots bound over " \
                  "#{result.pages} schema pages"
      end

      desc "stitch BUNDLES_DIR",
           "Merge per-part bundles (each bundle.json + site/) into one " \
           "_site/, resolving every unresolved-eref span through the " \
           "anchor/doc/attachment registries; writes the audit records " \
           "and the merged index"
      option :plan, type: :string, required: true,
                    desc: "plan.json (part inventory: part_dir + doc_id " \
                          "per part)"
      option :out, type: :string, required: true,
                   desc: "Output merged _site directory"
      option :assets, type: :string,
                      desc: "Directory with srl_index.html, images/, sys/ " \
                            "frame-navigation assets"
      option :inject, type: :string, banner: "PART_DIR",
                      desc: "Rebuilding one part: validate the " \
                            "link-signature invariants before stitching"
      option :source_commit, type: :string,
                             desc: "Commit SHA recorded in build-info.json"
      option :source_branch, type: :string,
                             desc: "Branch recorded in build-info.json"

      def stitch(bundles_dir)
        result = Suma::Delivery::Stitcher.new(**stitch_options(bundles_dir)).stitch
        Utils.log "Stitched #{result.parts.size} into #{options[:out]}: " \
                  "#{result.resolved} ok, #{result.broken} broken, " \
                  "#{result.svgmaps_bound} svgmap hotspots bound"
      end

      desc "plan", "Enumerate parts from the collection manifest and " \
                   "write plan.json for the stitcher: per-part identity " \
                   "(iso_name, doc_id, year), input inventory, and " \
                   "doc/deps content hashes"
      option :collection, type: :string, default: "collection-resources.yml",
                          desc: "Collection manifest listing one docref per " \
                                "part, relative to --repo-root"
      option :repo_root, type: :string, default: ".",
                         desc: "Repository root"
      option :out, type: :string, required: true,
                   desc: "Output plan.json path"

      def plan
        result = Suma::Delivery::Plan.new(**plan_options).generate
        Utils.log "Planned #{result['parts_count']} parts " \
                  "from #{result['source_collection']}"
      end

      desc "pack PART", "Capture a part's built _site/ into a " \
                        "stitcher-ready bundle: normalize the per-doc " \
                        "layout, scan anchors and unresolved-eref spans, " \
                        "copy the owned schema attachments, and write " \
                        "<srl-build-base>/parts/<part>/bundle.json"
      option :srl_build_base, type: :string,
                              desc: "SRL build base holding plan.json and " \
                                    "wt/<part>/_site (default: " \
                                    "$SRL_BUILD_BASE or ~/work/srl-build)"
      option :repo_root, type: :string, default: ".",
                         desc: "Repository root holding the part's " \
                               "collection.yml"
      option :skip_layout, type: :boolean, default: false,
                           desc: "Skip layout normalization (assume " \
                                 "already done)"

      def pack(part)
        result = Suma::Delivery::Pack.new(**pack_options(part)).pack
        Utils.log "Packed #{part}: #{result.iso_name} into #{result.bundle_dir}"
      end

      desc "frame-nav SITE_DIR", "Post-process a stitched site for " \
                                 "frame navigation: strip the index chrome, " \
                                 "build the top-level index, wire onclick " \
                                 "index links, inject the frameset script, " \
                                 "and add target attributes"
      def frame_nav(site_dir)
        Suma::Delivery::FrameNav.new(site_dir).process
        Utils.log "Frame navigation applied to #{site_dir}"
      end

      private

      def emit_delivery_sarif(report, site_dir)
        return unless options[:sarif]

        results = Suma::Diagnostics::Adapters.delivery(
          report, site_dir: site_dir
        )
        SarifOutput.write(options[:sarif], results)
      end

      def verify_options(expectations)
        { check_fragments: !options[:no_fragments],
          forbidden_path_prefixes: expectations&.forbidden_path_prefixes }
      end

      def load_expectations
        return unless options[:expectations]

        Suma::Delivery::Expectations
          .from_yaml(File.read(options[:expectations]))
      end

      def failures(result, expectations)
        expectations&.violations(result.report,
                                 result.report["broken_links"]) || []
      end

      def log_verify(result)
        write_report(result.report) if options[:out]
        Utils.log verify_summary(result)
      end

      def verify_summary(result)
        r = result.report
        "Links: #{r['total_links']} total, #{r['broken_links'].size} " \
          "broken; fragments: #{r['total_fragments']} total, " \
          "#{r['broken_fragments'].size} broken; " \
          "#{r['cross_document_links']} cross-document; " \
          "hotspots=#{r['hotspots']} broken=#{r['hotspots_broken'].size}; " \
          "keyed=#{r['keyed_remark_occurrences']}; " \
          "#{inventory_summary(r)}; #{diagnostics_summary(r)}"
      end

      def inventory_summary(report)
        inv = report["inventory"]
        "site: sections=#{inv['sections']} " \
          "indexes=#{inv['index_pages']} " \
          "attachments=#{inv['schema_attachments']} " \
          "schema_docs=#{inv['schema_docs']}; " \
          "missing-express pages=#{report['missing_express_pages'].size}; " \
          "#{page_shape_summary(report)}"
      end

      # The page-shape census line (TRThurman, iso-10303#857):
      # occurrences for build-dir paths and leaks, page counts for
      # incomplete listings and unpublished remarks.
      def page_shape_summary(report)
        "build-dir=#{report['build_dir_occurrences']} " \
          "listings=#{Array(report['incomplete_listings']).size} " \
          "remarks=#{Array(report['missing_schema_remarks']).size} " \
          "leaks=#{report['asciidoc_leak_occurrences']}"
      end

      # The err.html census the verify walked: total diagnostic rows over
      # the categories the site's error reports carry.
      def diagnostics_summary(report)
        census = report["diagnostics"] || {}
        "diagnostics: #{census.sum { |_, rules| rules.values.sum }} rows " \
          "over #{census.size} categories"
      end

      def write_report(report)
        File.write(options[:out], JSON.pretty_generate(report))
      end

      def stitch_options(bundles_dir)
        {
          bundles_dir: bundles_dir,
          plan_path: options[:plan],
          out_dir: options[:out],
          assets_dir: options[:assets],
          inject: options[:inject],
          source_commit: options[:source_commit],
          source_branch: options[:source_branch],
        }
      end

      def plan_options
        {
          repo_root: options[:repo_root],
          collection: options[:collection],
          out: options[:out],
        }
      end

      def pack_options(part)
        {
          part: part,
          srl_build_base: options[:srl_build_base] || ENV["SRL_BUILD_BASE"] ||
            File.expand_path("~/work/srl-build"),
          repo_root: options[:repo_root],
          skip_layout: options[:skip_layout],
        }
      end
    end
  end
end
