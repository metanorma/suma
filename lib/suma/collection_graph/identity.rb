# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Stable identity of an information node: one canonical identifier,
    # aliases resolving to the same identity, and an optional content hash.
    class Identity < Lutaml::Model::Serializable
      attribute :canonical, :string
      attribute :aliases, :string, collection: true, default: -> { [] }
      attribute :content_hash, :string

      yaml do
        map "canonical", to: :canonical
        map "aliases", to: :aliases
        map "content_hash", to: :content_hash
      end

      json do
        map "canonical", to: :canonical
        map "aliases", to: :aliases
        map "content_hash", to: :content_hash
      end

      def matches?(reference)
        return false if reference.nil?

        canonical == reference || aliases.include?(reference)
      end

      def all_references
        [canonical, *aliases].compact.uniq
      end
    end
  end
end
