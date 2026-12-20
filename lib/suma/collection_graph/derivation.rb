# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Derivation adapter: derives the document and concept layers from the
    # schema subgraph by node identity — one schema-doc node per schema
    # node, one concept node per schema entity node — each linked to its
    # source node through a derived-from relation.
    class Derivation
      ADAPTER_NAME = "derivation"
      SCHEMA_DOC_ROLE = "schema-doc"
      SCHEMA_DOC_KIND = "schema-doc"
      CONCEPT_ROLE = "concept"
      CONCEPT_KIND = "concept"

      attr_reader :document, :urn, :metadata

      def initialize(document, urn: nil, metadata: nil, concepts: true)
        @document = document
        @urn = urn && Suma::Urn.new(urn)
        @metadata = metadata || {}
        @concepts = concepts
      end

      # Derive the schema-doc and concept nodes onto the document and
      # return it. +concepts: false+ derives the schema-doc layer only.
      def to_graph
        derive_schema_docs
        derive_concepts if @concepts
        document
      end

      alias call to_graph

      def derive_schema_docs
        document.nodes_of_kind("schema").each do |schema|
          document.add_derived_node(
            schema_doc_node(schema),
            from: schema.canonical_id, role: SCHEMA_DOC_ROLE,
            metadata: { "schema_id" => schema.id.to_s }
          )
        end
        document
      end

      def derive_concepts
        entity_nodes.each { |entity| add_concept(entity) }
        document
      end

      def add_concept(entity)
        document.add_derived_node(
          concept_node(entity),
          from: entity.canonical_id, role: CONCEPT_ROLE,
          metadata: element_metadata(entity)
        )
      end

      private

      def entity_nodes
        document.nodes_of_kind("schema-entity")
      end

      def copy_bindings(bindings)
        Array(bindings).map do |binding|
          SourceBinding.new(
            adapter: binding.adapter, root: binding.root,
            path: binding.path, locator: binding.locator,
            revision: binding.revision, line: binding.line,
            metadata: (binding.metadata || {}).dup
          )
        end
      end

      def schema_doc_node(schema)
        Node.new(schema_doc_attributes(schema))
      end

      def schema_doc_attributes(schema)
        {
          id: "#{schema.id}::#{SCHEMA_DOC_KIND}",
          kind: SCHEMA_DOC_KIND,
          title: "#{schema.title} documentation",
          identity: schema_doc_identity(schema),
          source_bindings: copy_bindings(schema.source_bindings),
          payload: schema_doc_payload(schema),
          metadata: schema_doc_metadata(schema),
        }
      end

      def schema_doc_identity(schema)
        Identity.new(
          canonical: "#{schema.canonical_id}/doc",
          aliases: ["#{schema.id}.doc"],
        )
      end

      def schema_doc_payload(schema)
        PayloadReference.new(
          family: "metanorma-document",
          ref: "doc_#{schema.id}.xml",
          media_type: "application/xml",
          metadata: { "schema_id" => schema.id.to_s },
        )
      end

      def schema_doc_metadata(schema)
        {
          "schema_id" => schema.id.to_s,
          "schema_urn" => schema.canonical_id.to_s,
        }
      end

      def concept_node(entity)
        Node.new(concept_attributes(entity))
      end

      def concept_attributes(entity)
        concept_id = concept_identifier(entity)
        {
          id: "#{entity.id}::#{CONCEPT_KIND}",
          kind: CONCEPT_KIND,
          title: entity.title.to_s,
          identity: concept_identity(entity, concept_id),
          payload: concept_payload(concept_id, entity),
          metadata: concept_metadata(entity, concept_id),
        }
      end

      def concept_identity(entity, concept_id)
        Identity.new(canonical: concept_canonical(entity, concept_id))
      end

      def concept_payload(concept_id, entity)
        PayloadReference.new(
          family: "glossarist",
          ref: concept_id,
          media_type: "application/yaml",
          metadata: element_metadata(entity),
        )
      end

      def concept_metadata(entity, concept_id)
        element_metadata(entity).merge(
          "element_kind" => "entity",
          "concept_id" => concept_id,
        )
      end

      def element_metadata(entity)
        {
          "schema_id" => schema_id_of(entity),
          "element" => entity.title.to_s,
        }
      end

      def concept_identifier(entity)
        "#{schema_id_of(entity)}.#{entity.title}"
      end

      def concept_canonical(entity, concept_id)
        urn ? urn.for_term(concept_id) : "#{entity.canonical_id}#concept"
      end

      def schema_id_of(entity)
        meta = entity.metadata_value("schema_id").to_s
        return meta unless meta.empty?

        entity.id.to_s.split(".").first.to_s
      end
    end
  end
end
