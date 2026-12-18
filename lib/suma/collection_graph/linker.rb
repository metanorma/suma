# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Composes a collection/legacy-manifest graph with a schema graph:
    # merges both by node identity, then links document nodes that name
    # schemas (metadata "schema_ids") to the schema nodes through
    # document-schema relations by identity.
    class Linker
      ADAPTER_NAME = "collection-linker"
      DOCUMENT_SCHEMA_TYPE = "document-schema"

      attr_reader :document, :schemas

      def initialize(document, schemas)
        @document = document
        @schemas = schemas
      end

      def to_graph
        merged = document.merge(schemas)
        link_documents(merged)
        merged
      end

      alias call to_graph

      private

      def link_documents(merged)
        merged.nodes.each do |node|
          schema_ids_of(node).each_with_index do |schema_id, index|
            add_document_schema_relation(merged, node, schema_id, index)
          end
        end
      end

      def schema_ids_of(node)
        Array(node.metadata_value("schema_ids"))
      end

      def add_document_schema_relation(merged, node, schema_id, index)
        schema = merged.resolve(schema_id)
        return unless linkable?(node, schema)
        return if relation_present?(merged, node.id, schema.id)

        merged.add_relation(document_schema_relation(node, schema, index))
      end

      def linkable?(node, schema)
        !schema.nil? && schema.id != node.id
      end

      def document_schema_relation(node, schema, index)
        Relation.new(
          type: DOCUMENT_SCHEMA_TYPE,
          from: node.id.to_s,
          to: schema.id.to_s,
          order: index + 1,
          role: "schema",
          metadata: { "schema_id" => schema.id.to_s },
        )
      end

      def relation_present?(graph, from, to)
        graph.relations.any? do |relation|
          relation.type.to_s == DOCUMENT_SCHEMA_TYPE &&
            relation.from.to_s == from.to_s && relation.to.to_s == to.to_s
        end
      end
    end
  end
end
