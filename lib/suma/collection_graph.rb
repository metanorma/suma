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
  end
end
