# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Reference from a node to its payload in an existing model family
    # (schema model, document component, concept, asset).
    class PayloadReference < Lutaml::Model::Serializable
      attribute :family, :string
      attribute :ref, :string
      attribute :media_type, :string
      attribute :digest, :string
      attribute :metadata, :hash, default: -> { {} }

      yaml do
        map "family", to: :family
        map "ref", to: :ref
        map "media_type", to: :media_type
        map "digest", to: :digest
        map "metadata", to: :metadata
      end

      json do
        map "family", to: :family
        map "ref", to: :ref
        map "media_type", to: :media_type
        map "digest", to: :digest
        map "metadata", to: :metadata
      end
    end
  end
end
