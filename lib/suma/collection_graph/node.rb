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

      yaml do
        map "id", to: :id
        map "kind", to: :kind
        map "title", to: :title
        map "identity", to: :identity
        map "variant", to: :variant
        map "source_bindings", to: :source_bindings
        map "payload", to: :payload
        map "metadata", to: :metadata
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
      end

      def canonical_id
        identity&.canonical || id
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

        key.to_s.split(".").reduce(metadata) do |current, part|
          return nil unless current.is_a?(Hash)

          current.key?(part) ? current[part] : current[part.to_sym]
        end
      end
    end
  end
end
