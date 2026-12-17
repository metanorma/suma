# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Migration seam for legacy Suma::CollectionManifest trees. Lowers a
    # manifest node and its nested entries into graph nodes and ordered
    # containment relations, preserving the legacy manifest fields as node
    # metadata. Schema corpora are lowered by {CorpusGraphAdapter}; this
    # adapter keeps existing manifest callers working while they migrate to
    # the graph domain.
    class LegacyManifestAdapter
      ADAPTER_NAME = "collection-manifest"
      MANIFEST_FIELDS = %i[
        identifier type level title attachment schemas_only index
        sectionsplit sectionsplit_output sectionsplit_filename file url
      ].freeze

      attr_reader :manifest, :root, :metadata

      # @param manifest [Suma::CollectionManifest] legacy manifest tree root
      # @param root [String, nil] optional root used for source bindings
      # @param metadata [Hash, nil] extra graph metadata
      def initialize(manifest, root: nil, metadata: nil)
        @manifest = manifest
        @root = root
        @metadata = metadata || {}
      end

      # @return [GraphDocument]
      def to_graph
        document = GraphDocument.new(metadata: graph_metadata)
        walk(document, manifest, nil, 1)
        document
      end

      alias export to_graph
      alias call to_graph

      private

      def walk(document, entry, parent_id, order)
        id = node_id(entry, parent_id, order)
        document.add_node(manifest_node(entry, id))
        add_parent_relations(document, entry, id, parent_id, order)
        Array(entry.entry).each_with_index do |child, index|
          walk(document, child, id, index + 1)
        end
      end

      def add_parent_relations(document, entry, id, parent_id, order)
        return if parent_id.nil?

        document.add_relation(
          containment_relation(entry, id, parent_id, order),
        )
        add_attachment_relation(document, id, parent_id) if entry.attachment
      end

      def containment_relation(entry, id, parent_id, order)
        Relation.new(
          type: "contains",
          from: parent_id,
          to: id,
          order: order,
          role: entry.attachment ? "attachment" : "member",
        )
      end

      def add_attachment_relation(document, id, parent_id)
        document.add_relation(
          Relation.new(type: "attachment-of", from: id, to: parent_id,
                       role: "attachment"),
        )
      end

      def manifest_node(entry, id)
        Node.new(
          id: id,
          kind: kind_for(entry),
          title: title_for(entry, id),
          identity: identity_for(entry, id),
          source_bindings: source_bindings(entry, id),
          payload: payload_for(entry),
          metadata: manifest_metadata(entry),
        )
      end

      def node_id(entry, parent_id, order)
        identifier = entry.identifier.to_s.strip
        return identifier unless identifier.empty?

        title = slug(entry.title.to_s)
        return title unless title.empty?

        "#{parent_id || 'manifest'}-#{order}"
      end

      def slug(text)
        text.to_s.downcase.gsub(/[^a-z0-9]+/, "-")
          .gsub(/\A-+|-+\z/, "")
      end

      def kind_for(entry)
        return "attachment" if entry.attachment

        type = entry.type.to_s.strip.downcase
        return "document" if type.empty?
        return "publication" if type == "collection"

        type
      end

      def title_for(entry, id)
        title = entry.title.to_s
        title.empty? ? id : title
      end

      def identity_for(entry, id)
        identifier = entry.identifier.to_s.strip
        Identity.new(
          canonical: identifier.empty? ? id : identifier,
          aliases: identifier.empty? || identifier == id ? [] : [id],
        )
      end

      def source_bindings(entry, id)
        path = entry.file.to_s
        return [] if path.empty?

        [
          SourceBinding.new(
            adapter: ADAPTER_NAME,
            root: root.to_s,
            path: path,
            locator: "manifest:#{id}",
          ),
        ]
      end

      def payload_for(entry)
        ref = entry.file.to_s
        return nil if ref.empty?

        PayloadReference.new(
          family: "metanorma-document",
          ref: ref,
          metadata: { "identifier" => entry.identifier.to_s },
        )
      end

      def manifest_metadata(entry)
        metadata = legacy_metadata(entry)
        metadata["schema_ids"] = schema_ids(entry.schema_config) if
          entry.schema_config
        metadata
      end

      def legacy_metadata(entry)
        MANIFEST_FIELDS.to_h do |field|
          [field.to_s, entry.public_send(field)]
        end.compact
      end

      def schema_ids(schema_config)
        Array(schema_config.schemas).map(&:id)
      end

      def graph_metadata
        metadata = {
          "source" => "collection-manifest",
          "adapter" => ADAPTER_NAME,
        }
        metadata.merge(@metadata.transform_keys(&:to_s))
      end
    end
  end
end
