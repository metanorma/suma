# frozen_string_literal: true

require "lutaml/model"

module Suma
  # Schema-domain collection graph: a typed graph document shaped for the
  # collection graph model (stable identity, typed nodes and relations),
  # adapters from the Suma schema corpus and legacy manifests, and the
  # serializable model itself.
  module CollectionGraph
    SCHEMA_VERSION = "1"

    autoload :Identity, "suma/collection_graph/identity"
    autoload :Variant, "suma/collection_graph/variant"
    autoload :SourceBinding, "suma/collection_graph/source_binding"
    autoload :PayloadReference, "suma/collection_graph/payload_reference"
    autoload :Node, "suma/collection_graph/node"
    autoload :Relation, "suma/collection_graph/relation"
    autoload :Diagnostic, "suma/collection_graph/diagnostic"
    autoload :ValidationResult, "suma/collection_graph/validation_result"
    autoload :GraphDocument, "suma/collection_graph/graph_document"
    autoload :CorpusGraphAdapter, "suma/collection_graph/corpus_graph_adapter"
    autoload :LegacyManifestAdapter,
             "suma/collection_graph/legacy_manifest_adapter"
    autoload :Derivation, "suma/collection_graph/derivation"
    autoload :Linker, "suma/collection_graph/linker"
    autoload :Views, "suma/collection_graph/views"

    module_function

    # Convert an existing Suma::CorpusGraph into a graph document.
    #
    # @param corpus_graph [Suma::CorpusGraph]
    # @param options [Hash] adapter options
    #   (urn:, manifest_file:, root:, metadata:)
    # @return [Suma::CollectionGraph::GraphDocument]
    def from_corpus_graph(corpus_graph, **)
      CorpusGraphAdapter.new(corpus_graph, **).to_graph
    end

    # Parse a schema manifest into a CorpusGraph and convert it into a
    # graph document.
    #
    # @param manifest_file [String]
    # @param options [Hash]
    # @return [Suma::CollectionGraph::GraphDocument]
    def from_manifest(manifest_file, **)
      CorpusGraphAdapter.from_manifest(manifest_file, **)
    end

    # Compose the full collection graph: lower +manifest+ (a legacy
    # CollectionManifest tree) into document and attachment nodes, merge
    # the +schema_graph+ (a CorpusGraph or GraphDocument) by node identity,
    # link documents to schemas, and derive the schema-doc and concept
    # layers.
    #
    # @param manifest [Suma::CollectionManifest]
    # @param schema_graph [Suma::CorpusGraph, GraphDocument]
    # @param urn [String, nil] corpus URN base
    # @param concepts [Boolean] also derive concept nodes (default true);
    #   false derives the schema-doc layer only, saving a node per entity
    # @return [GraphDocument]
    def build_collection(manifest, schema_graph, urn: nil, concepts: true)
      document = LegacyManifestAdapter.new(manifest).to_graph
      linked = Linker.new(document,
                          corpus_document(schema_graph, urn: urn)).to_graph
      Derivation.new(linked, urn: urn, concepts: concepts).to_graph
    end

    # Derive the schema-doc and concept layers over an existing graph
    # document (in place; returns the same document).
    #
    # @param document [GraphDocument]
    # @param urn [String, nil] corpus URN base
    # @param concepts [Boolean] also derive concept nodes (default true)
    # @return [GraphDocument]
    def derive(document, urn: nil, concepts: true)
      Derivation.new(document, urn: urn, concepts: concepts).to_graph
    end

    def corpus_document(schema_graph, urn: nil)
      if schema_graph.is_a?(Suma::CorpusGraph)
        CorpusGraphAdapter.new(schema_graph, urn: urn).to_graph
      else
        schema_graph
      end
    end
  end
end
