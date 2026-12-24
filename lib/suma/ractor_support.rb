# frozen_string_literal: true

module Suma
  # Ractor plumbing shared by the gem. The two tiers of the architecture:
  #
  # * Global read-only content — load-time tables, deep-frozen where they
  #   are defined so every Ractor reads the same objects.
  # * {Context} — per-Ractor mutable state (log sink, per-Ractor memos).
  #
  # One language rule needs a spawner-side step: Ruby 3.1–3.3 refuse to
  # autoload inside a non-main Ractor (`require by autoload on non-main
  # Ractor is not supported`), and suma's namespace is autoload-only. A
  # spawner on those Rubies calls {seal!} once in the main Ractor before
  # creating worker Ractors; on 3.4+ the preload is redundant but harmless.
  module RactorSupport
    class << self
      # True in the main Ractor, and on engines without Ractor.
      def main_ractor?
        return true unless defined?(::Ractor)
        return ::Ractor.main? if ::Ractor.respond_to?(:main?)

        ::Ractor.current.equal?(::Ractor.main)
      end

      # +value+ made readable by every Ractor (deep-frozen in place).
      def shareable(value)
        return value unless defined?(::Ractor)

        ::Ractor.make_shareable(value)
      end

      # Prepare worker Ractors: load every suma namespace in this (main)
      # Ractor and publish the facts a worker cannot recompute. Idempotent.
      def seal!
        preload!
        Provenance.seal!
      end

      # Resolve every suma autoload in the calling Ractor.
      def preload!
        load_constants(Suma)
      end

      private

      def load_constants(mod)
        mod.constants(false).each { |name| load_constant(mod, name) }
        mod
      end

      def load_constant(mod, name)
        value = mod.const_get(name, false)
        load_constants(value) if nested?(mod, value)
      rescue NameError
        # An autoload whose file does not define the constant is dead
        # weight, not a preload failure.
        nil
      end

      def nested?(parent, child)
        child.is_a?(Module) && child.name.to_s.start_with?("#{parent.name}::")
      end
    end
  end
end
