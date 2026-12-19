# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Read-only views over a graph document: the URN index, the vocabulary
    # (derived concepts over schema entities) and the register sections
    # (schema nodes grouped by SchemaCategory).
    module Views
      # URN resolver view: resolves URN references to node identity and
      # lists the URN-addressed artifacts of the graph.
      class UrnIndex
        attr_reader :graph

        def initialize(graph)
          @graph = graph
        end

        def resolve(urn)
          graph.resolve(urn)
        end

        def include?(urn)
          !resolve(urn).nil?
        end

        def nodes
          graph.nodes.select { |node| urn_like?(node.canonical_id) }
        end

        def artifacts
          nodes.to_h do |node|
            [node.canonical_id.to_s, artifact_for(node)]
          end
        end

        private

        def artifact_for(node)
          {
            "urn" => node.canonical_id.to_s,
            "node_id" => node.id.to_s,
            "kind" => node.kind.to_s,
            "title" => node.title.to_s,
          }
        end

        def urn_like?(value)
          value.to_s.start_with?("urn:")
        end
      end

      # Vocabulary view: the concept nodes derived from schema entities.
      class Vocabulary
        attr_reader :graph

        def initialize(graph)
          @graph = graph
        end

        def concepts
          graph.nodes_of_kind(Derivation::CONCEPT_KIND)
        end

        def entries
          concepts.map do |concept|
            {
              "urn" => concept.canonical_id.to_s,
              "id" => concept.metadata_value("concept_id").to_s,
              "label" => concept.title.to_s,
              "schema" => concept.metadata_value("schema_id").to_s,
              "entity" => concept.metadata_value("element").to_s,
            }
          end
        end

        def concept_for(entity_reference)
          node = graph.resolve(entity_reference)
          return nil if node.nil?

          graph.derived_nodes_of(node.id, role: Derivation::CONCEPT_ROLE).first
        end
      end

      # Register view: schema nodes grouped into the schema profile's
      # ordered register categories.
      class Register
        attr_reader :graph, :profile

        def initialize(graph, profile: nil)
          @graph = graph
          @profile = profile
        end

        def sections
          grouped.map do |category, schemas|
            {
              "id" => category.id.to_s,
              "label" => category.label.to_s,
              "prefix" => category.prefix.to_s,
              "schemas" => schemas.map { |schema| schema_entry(schema) },
            }
          end
        end

        private

        def grouped
          by_category = graph.nodes_of_kind("schema")
            .group_by { |node| category_for(node) }
          SchemaCategory.for_profile(profile).filter_map do |category|
            members = by_category[category]
            [category, members] unless members.nil? || members.empty?
          end
        end

        def category_for(node)
          SchemaCategory.for_schema(
            id: schema_id(node), path: schema_path(node),
            profile: profile
          )
        end

        def schema_id(node)
          node.metadata_value("schema_id") || node.title.to_s
        end

        def schema_path(node)
          node.source_bindings.first&.path.to_s
        end

        def schema_entry(node)
          {
            "id" => node.id.to_s,
            "title" => node.title.to_s,
            "urn" => node.canonical_id.to_s,
          }
        end
      end
    end
  end
end
