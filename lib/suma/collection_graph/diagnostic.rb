# frozen_string_literal: true

module Suma
  module CollectionGraph
    # A typed validation finding emitted alongside graph documents.
    class Diagnostic < Lutaml::Model::Serializable
      SEVERITIES = %w[error warning info].freeze

      attribute :code, :string
      attribute :severity, :string, default: "error"
      attribute :message, :string
      attribute :subject, :string
      attribute :details, :hash, default: -> { {} }

      yaml do
        map "code", to: :code
        map "severity", to: :severity
        map "message", to: :message
        map "subject", to: :subject
        map "details", to: :details
      end

      json do
        map "code", to: :code
        map "severity", to: :severity
        map "message", to: :message
        map "subject", to: :subject
        map "details", to: :details
      end

      def error?
        severity.to_s == "error"
      end

      def warning?
        severity.to_s == "warning"
      end
    end
  end
end
