# frozen_string_literal: true

module Suma
  module Utils
    class << self
      # Where +log+ writes: the calling Ractor's sink, +$stderr+ unless this
      # Ractor installed one. Held in the Context because a module ivar
      # raises Ractor::IsolationError from a worker Ractor.
      def output
        Context.current.output
      end

      # @param io [IO, #puts] the calling Ractor's log sink
      def output=(io)
        Context.current.output = io
      end

      def log(message, level: :info)
        return if level == :debug && !ENV["SUMA_DEBUG"]

        output.puts "[suma] #{message}"
      end
    end
  end
end
