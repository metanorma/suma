# frozen_string_literal: true

require "json"

module Suma
  # Deterministic JSON serialization: object keys sorted recursively,
  # pretty-printed, terminated by a newline. Arrays keep their order.
  module CanonicalJson
    module_function

    # @param value [Object] JSON-compatible data
    # @return [String] canonical JSON document
    def dump(value)
      "#{JSON.pretty_generate(canonicalize(value))}\n"
    end

    # Sort hash keys recursively, preserving array order.
    #
    # @param value [Object]
    # @return [Object]
    def canonicalize(value)
      case value
      when Hash
        value.keys.sort.to_h { |key| [key, canonicalize(value[key])] }
      when Array
        value.map { |item| canonicalize(item) }
      else
        value
      end
    end
  end
end
