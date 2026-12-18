# frozen_string_literal: true

module Suma
  module CollectionGraph
    # A typed, directed relation between two node references. Structural
    # relations (contains/spine) carry an order and are acyclic; domain
    # relations include schema USE/REFERENCE, derivation and attachment.
    class Relation < Lutaml::Model::Serializable
      STRUCTURAL_TYPES = %w[contains spine].freeze
      INTERFACE_TYPES = %w[schema-use schema-reference
                           schema-interface].freeze
      DERIVATION_TYPES = %w[derived-from derivation].freeze
      ATTACHMENT_TYPES = %w[attachment-of attaches].freeze
      LIFECYCLE_TYPES = %w[amends supersedes reaffirms alias-of].freeze
      DOCUMENT_TYPES = %w[document-schema].freeze

      attribute :type, :string
      attribute :from, :string
      attribute :to, :string
      attribute :order, :integer
      attribute :role, :string
      attribute :metadata, :hash, default: -> { {} }

      yaml do
        map "type", to: :type
        map "from", to: :from
        map "to", to: :to
        map "order", to: :order
        map "role", to: :role
        map "metadata", to: :metadata
      end

      json do
        map "type", to: :type
        map "from", to: :from
        map "to", to: :to
        map "order", to: :order
        map "role", to: :role
        map "metadata", to: :metadata
      end

      def structural?
        STRUCTURAL_TYPES.include?(type.to_s)
      end

      def interface?
        INTERFACE_TYPES.include?(type.to_s)
      end

      def derivation?
        DERIVATION_TYPES.include?(type.to_s)
      end

      def attachment?
        ATTACHMENT_TYPES.include?(type.to_s)
      end

      def lifecycle?
        LIFECYCLE_TYPES.include?(type.to_s)
      end

      def document?
        DOCUMENT_TYPES.include?(type.to_s)
      end

      def merge_key
        [type, from, to, order, role].map(&:to_s)
      end
    end
  end
end
