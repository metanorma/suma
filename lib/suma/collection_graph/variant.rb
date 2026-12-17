# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Variant axes: alternate views of the same node identity (edition,
    # locale, script, language, stage, amendment, direction).
    class Variant < Lutaml::Model::Serializable
      FIELDS = %i[edition locale script language stage amendment
                  direction].freeze

      attribute :edition, :string
      attribute :locale, :string
      attribute :script, :string
      attribute :language, :string
      attribute :stage, :string
      attribute :amendment, :string
      attribute :direction, :string

      yaml do
        map "edition", to: :edition
        map "locale", to: :locale
        map "script", to: :script
        map "language", to: :language
        map "stage", to: :stage
        map "amendment", to: :amendment
        map "direction", to: :direction
      end

      json do
        map "edition", to: :edition
        map "locale", to: :locale
        map "script", to: :script
        map "language", to: :language
        map "stage", to: :stage
        map "amendment", to: :amendment
        map "direction", to: :direction
      end

      def self.key_for(variant)
        FIELDS.map { |field| variant&.public_send(field).to_s }
      end

      def empty?
        FIELDS.all? { |field| public_send(field).to_s.empty? }
      end

      def key
        self.class.key_for(self)
      end
    end
  end
end
