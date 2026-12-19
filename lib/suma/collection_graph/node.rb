# frozen_string_literal: true

module Suma
  module CollectionGraph
    # An addressable information node: stable identity, kind, title,
    # optional variant, source provenance, payload reference and metadata.
    class Node < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :title, :string
      attribute :identity, Identity
      attribute :variant, Variant
      attribute :source_bindings, SourceBinding,
                collection: true, default: -> { [] }
      attribute :payload, PayloadReference
      attribute :metadata, :hash, default: -> { {} }
      attribute :diagnostics, Diagnostic, collection: true,
                                          default: -> { [] }

      yaml do
        map "id", to: :id
        map "kind", to: :kind
        map "title", to: :title
        map "identity", to: :identity
        map "variant", to: :variant
        map "source_bindings", to: :source_bindings
        map "payload", to: :payload
        map "metadata", to: :metadata
        map "diagnostics", to: :diagnostics
      end

      json do
        map "id", to: :id
        map "kind", to: :kind
        map "title", to: :title
        map "identity", to: :identity
        map "variant", to: :variant
        map "source_bindings", to: :source_bindings
        map "payload", to: :payload
        map "metadata", to: :metadata
        map "diagnostics", to: :diagnostics
      end

      def canonical_id
        identity&.canonical || id
      end

      # Identity key used to deduplicate nodes across merged graphs: the
      # canonical identity plus the variant axes that tell two views of
      # the same identity apart.
      def identity_key
        [canonical_id.to_s, variant_key]
      end

      # Attach a diagnostic to this node: the contextual node the
      # erroneous content contributes to (metanorma/suma#297).
      def attach_diagnostic(diagnostic)
        diagnostics << diagnostic
        self
      end

      def errors
        diagnostics.select(&:error?)
      end

      def aliases
        identity&.aliases || []
      end

      def provenance
        source_bindings
      end

      def variant_scope
        variant || Variant.new
      end

      def variant_key
        Variant.key_for(variant_scope)
      end

      def references
        [id, canonical_id, *aliases].compact.uniq
      end

      def matches_reference?(reference)
        return false if reference.nil?

        reference = reference.to_s
        !reference.empty? && references.include?(reference)
      end

      def metadata_value(key)
        return nil if metadata.nil? || key.nil?

        key = key.to_s
        if key.include?(".")
          nested_metadata_value(metadata, key)
        else
          metadata_lookup(metadata, key)
        end
      end

      def nested_metadata_value(source, key)
        key.split(".").reduce(source) do |current, part|
          return nil unless current.is_a?(Hash)

          metadata_lookup(current, part)
        end
      end

      def metadata_lookup(hash, key)
        hash.key?(key) ? hash[key] : hash[key.to_sym]
      end
    end
  end
end
