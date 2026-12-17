# frozen_string_literal: true

require "digest"
require "pathname"

module Suma
  module CollectionGraph
    # Adapter that lowers a Suma::CorpusGraph schema corpus into the
    # collection graph domain shape: schema nodes with stable identity,
    # declared-element nodes (entity, type, function, rule, constant and
    # other declarations), ordered containment relations, and USE/REFERENCE
    # interface relations carrying their item/rename metadata.
    #
    # The output is a serializable {GraphDocument}; it carries provenance
    # (source bindings to parsed schema files and expressir payload
    # references) and is independent of the collection graph runtime gem.
    class CorpusGraphAdapter
      ADAPTER_NAME = "corpus-graph"

      INTERFACE_RELATION_TYPES = {
        "USE" => "schema-use",
        "REFERENCE" => "schema-reference",
      }.freeze
      INTERFACE_FALLBACK_TYPE = "schema-interface"

      attr_reader :corpus_graph, :urn, :manifest_file, :root, :metadata

      # Build a graph document from a schema manifest file.
      #
      # @param manifest_file [String] path to the schemas.yaml manifest
      # @param options [Hash] adapter options (urn:, root:, metadata:)
      # @return [GraphDocument]
      def self.from_manifest(manifest_file, **options)
        graph = CorpusGraph.from_manifest(manifest_file)
        options = { manifest_file: manifest_file }.merge(options)
        new(graph, **options).to_graph
      end

      # @param corpus_graph [CorpusGraph] parsed schema corpus graph
      # @param urn [String, Urn, nil] optional corpus URN base
      # @param manifest_file [String, nil] source manifest path (provenance)
      # @param root [String, nil] source root for relative binding paths
      # @param metadata [Hash, nil] extra graph metadata
      def initialize(corpus_graph, urn: nil, manifest_file: nil, root: nil,
                     metadata: nil)
        @corpus_graph = corpus_graph
        @urn = urn && Suma::Urn.new(urn)
        @manifest_file = manifest_file && File.expand_path(manifest_file)
        @root = root || (@manifest_file && File.dirname(@manifest_file))
        @metadata = metadata || {}
      end

      # Export the corpus graph as a collection graph document.
      #
      # @return [GraphDocument]
      def to_graph
        document = GraphDocument.new(metadata: graph_metadata)
        corpus_graph.schema_ids.each do |schema_id|
          add_schema_nodes(document, schema_id)
          add_schema_relations(document, schema_id)
        end
        document
      end

      alias export to_graph
      alias call to_graph

      private

      def add_schema_nodes(document, schema_id)
        record = schema_record(schema_id)
        document.add_node(schema_node(record))
        corpus_graph.schema_elements(schema_id).each do |element|
          document.add_node(element_node(record, element))
        end
      end

      def add_schema_relations(document, schema_id)
        record = schema_record(schema_id)
        corpus_graph.schema_elements(schema_id).each do |element|
          document.add_relation(containment_relation(record, element))
        end
        corpus_graph.interface_edges(schema_id).each_with_index do |edge, index|
          document.add_relation(interface_relation(schema_id, edge, index))
        end
      end

      def schema_record(schema_id)
        corpus_graph.schema_record(schema_id) ||
          CorpusGraph::SchemaRecord.new(
            id: schema_id, normalized_id: schema_id.to_s.downcase,
            source_path: nil
          )
      end

      def schema_node(record)
        source = source_path(record)
        Node.new(schema_node_attributes(record, source))
      end

      def schema_node_attributes(record, source)
        {
          id: record.normalized_id.to_s,
          kind: "schema",
          title: record.id.to_s,
          identity: schema_identity(record),
          source_bindings: source_bindings(record, source,
                                           "schema:#{record.id}"),
          payload: schema_payload(record, source),
          metadata: schema_metadata(record),
        }
      end

      def schema_identity(record)
        canonical = schema_canonical(record)
        Identity.new(
          canonical: canonical,
          aliases: schema_aliases(record, canonical),
          content_hash: schema_content_hash(record),
        )
      end

      def schema_payload(record, source)
        PayloadReference.new(
          family: "expressir",
          ref: source || record.id.to_s,
          media_type: "application/express",
          metadata: { "schema_id" => record.id.to_s },
        )
      end

      def element_node(record, element)
        source = source_path(record)
        node_id = element_node_id(record.normalized_id.to_s, element)
        Node.new(element_node_attributes(record, element, source, node_id))
      end

      def element_node_attributes(record, element, source, node_id)
        {
          id: node_id,
          kind: element_node_kind(element),
          title: element.id.to_s,
          identity: element_identity(record, element, node_id),
          source_bindings: source_bindings(record, source,
                                           "element:#{node_id}"),
          payload: element_payload(record, element),
          metadata: element_metadata(record, element),
        }
      end

      def element_identity(record, element, node_id)
        declared_ref = "#{record.id}.#{element.id}"
        canonical = element_canonical(declared_ref)
        Identity.new(
          canonical: canonical,
          aliases: element_aliases(record, element, node_id, declared_ref,
                                   canonical),
        )
      end

      def element_payload(record, element)
        PayloadReference.new(
          family: "expressir",
          ref: "#{record.id}.#{element.id}",
          media_type: "application/express",
          metadata: payload_metadata(record, element),
        )
      end

      def source_bindings(record, source, locator)
        return [] if source.nil?

        [
          SourceBinding.new(
            adapter: ADAPTER_NAME,
            root: root.to_s,
            path: source,
            locator: locator,
            metadata: { "schema_id" => record.id.to_s },
          ),
        ]
      end

      def source_path(record)
        raw = record.source_path.to_s
        return nil if raw.empty?
        return raw if root.to_s.empty?

        relative_path(raw)
      end

      def relative_path(raw)
        Pathname.new(raw).relative_path_from(Pathname.new(root.to_s)).to_s
      rescue ArgumentError
        raw
      end

      def schema_canonical(record)
        urn ? urn.for_schema(record.id.to_s) : record.id.to_s
      end

      def element_canonical(declared_ref)
        urn ? urn.for_entity(declared_ref) : declared_ref
      end

      def schema_aliases(record, canonical)
        normalized = record.normalized_id.to_s
        candidates = [record.id.to_s, normalized]
        candidates << urn.for_schema(normalized) if urn
        candidates.uniq.reject do |reference|
          reference.empty? || reference == canonical ||
            reference == normalized
        end
      end

      def element_aliases(record, element, node_id, declared_ref, canonical)
        candidates = element_alias_candidates(record, element, node_id,
                                              declared_ref)
        if urn
          candidates << urn.for_entity(
            "#{record.normalized_id}.#{element.id.to_s.downcase}",
          )
        end
        candidates.uniq.reject do |reference|
          reference.empty? || reference == canonical || reference == node_id
        end
      end

      def element_alias_candidates(record, element, node_id, declared_ref)
        schema_key = record.normalized_id.to_s
        normalized_element = element.id.to_s.downcase
        [
          declared_ref,
          "#{record.id}.#{normalized_element}",
          "#{schema_key}.#{element.id}",
          node_id,
        ]
      end

      def element_node_id(schema_key, element)
        "#{schema_key}.#{element.id.to_s.downcase}"
      end

      def element_node_kind(element)
        kind = element.kind.to_s
        kind.empty? ? "schema-element" : "schema-#{kind}"
      end

      def schema_content_hash(record)
        schema_id = record.normalized_id.to_s
        sections = [record.id.to_s]
        sections.concat(element_signatures(schema_id))
        sections.concat(interface_signatures(schema_id))
        "sha256:#{Digest::SHA256.hexdigest(sections.join("\n"))}"
      end

      def element_signatures(schema_id)
        corpus_graph.schema_elements(schema_id).map do |element|
          "element:#{element.order}:#{element.kind}:#{element.id}"
        end
      end

      def interface_signatures(schema_id)
        corpus_graph.interface_edges(schema_id).map do |edge|
          interface_signature(edge)
        end
      end

      def interface_signature(edge)
        renames = edge.renames.sort.map do |visible, original|
          "#{visible}=#{original}"
        end
        [
          "interface", edge.kind, edge.target, edge.items.join(","),
          renames.join(",")
        ].join(":")
      end

      def schema_metadata(record)
        schema_id = record.normalized_id.to_s
        {
          "schema_id" => record.id.to_s,
          "normalized_id" => schema_id,
          "declared_element_count" =>
            corpus_graph.schema_elements(schema_id).length,
          "interface_count" =>
            corpus_graph.interface_edges(schema_id).length,
        }
      end

      def element_metadata(record, element)
        {
          "schema" => record.id.to_s,
          "schema_id" => record.normalized_id.to_s,
          "element" => element.id.to_s,
          "element_kind" => element.kind.to_s,
          "order" => element.order,
        }
      end

      def payload_metadata(record, element)
        {
          "schema_id" => record.id.to_s,
          "element" => element.id.to_s,
          "element_kind" => element.kind.to_s,
        }
      end

      def containment_relation(record, element)
        schema_key = record.normalized_id.to_s
        Relation.new(
          type: "contains",
          from: schema_key,
          to: element_node_id(schema_key, element),
          order: element.order,
          role: "declaration",
          metadata: relation_element_metadata(element),
        )
      end

      def relation_element_metadata(element)
        {
          "element_kind" => element.kind.to_s,
          "element" => element.id.to_s,
        }
      end

      def interface_relation(schema_id, edge, index)
        Relation.new(
          type: interface_relation_type(edge.kind),
          from: schema_id.to_s,
          to: edge.target.to_s,
          order: index + 1,
          role: edge.kind.to_s.downcase,
          metadata: interface_metadata(edge),
        )
      end

      def interface_relation_type(kind)
        INTERFACE_RELATION_TYPES.fetch(kind.to_s.upcase,
                                       INTERFACE_FALLBACK_TYPE)
      end

      def interface_metadata(edge)
        details = { "interface_kind" => edge.kind.to_s }
        add_interface_items(details, edge.items)
        add_interface_renames(details, edge.renames)
        details
      end

      def add_interface_items(details, items)
        details["items"] = items.map(&:to_s) unless items.empty?
      end

      def add_interface_renames(details, renames)
        return if renames.nil? || renames.empty?

        details["renames"] = renames.transform_keys(&:to_s)
          .transform_values(&:to_s)
      end

      def graph_metadata
        metadata = {
          "domain" => "iso-10303-schema",
          "source" => "suma:corpus-graph",
          "adapter" => ADAPTER_NAME,
          "schema_count" => corpus_graph.schema_ids.length,
          "element_count" => element_count,
        }
        metadata["manifest"] = manifest_file.to_s if manifest_file
        metadata["urn_base"] = urn.to_s if urn
        metadata.merge(@metadata.transform_keys(&:to_s))
      end

      def element_count
        corpus_graph.schema_ids.sum do |schema_id|
          corpus_graph.schema_elements(schema_id).length
        end
      end
    end
  end
end
