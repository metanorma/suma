# frozen_string_literal: true

module Suma
  # Tier 2 of the Ractor architecture: everything mutable or with identity
  # is owned by a Context — one per Ractor, shared by that Ractor's threads,
  # never handed across a Ractor boundary. Tier 1 (global read-only) lives
  # outside as load-time constants made shareable where they are defined.
  #
  #   Suma::Context.current.fetch(:slot) { build }   # memoize per Ractor
  #   Suma::Context.current.set(:slot, value)        # install per Ractor
  #   Suma::Context.reset!(:slot)                     # spec seam
  #
  # On engines without Ractor the process has one context. The loading
  # Ractor seeds its context eagerly so the lazy `||=` in {.current} cannot
  # race two of its threads into two contexts; a worker seeds on its first
  # {.current}.
  #
  # Process-wide facts a worker cannot recompute itself (the render
  # toolchain reads +Gem::Specification+, which is unreadable outside the
  # main Ractor) are not Context slots: the main Ractor publishes them as
  # shareable values (see +Provenance.seal!+).
  class Context
    # The per-Ractor storage key.
    KEY = :suma_context

    class << self
      # The calling Ractor's context; threads inside one Ractor share it.
      def current
        if defined?(::Ractor)
          ractor = ::Ractor.current
          ractor[KEY] ||= new
          ractor[KEY]
        else
          @current ||= new
        end
      end

      # Seed the calling Ractor's context eagerly.
      def seed
        ::Ractor.current[KEY] = new if defined?(::Ractor)
      end

      # Drop the calling Ractor's memo under +key+ (every slot when +nil+).
      def reset!(key = nil)
        slots = if defined?(::Ractor)
                  ::Ractor.current[KEY]
                else
                  @current
                end
        return unless slots

        key ? slots.reset(key) : slots.reset_all
      end
    end

    def initialize
      @slots = {}
    end

    # The value under +key+, computed and stored by the block on first
    # access. The result belongs to this Ractor.
    def fetch(key)
      return @slots[key] if @slots.key?(key)

      @slots[key] = yield
    end

    # Install +value+ under +key+ for this Ractor.
    def set(key, value)
      @slots[key] = value
    end

    # Drop the memo under +key+.
    def reset(key)
      @slots.delete(key)
    end

    # Drop every memo.
    def reset_all
      @slots.clear
    end

    # Where +Utils.log+ writes; +$stderr+ unless the Ractor installed its
    # own sink (+Utils.output = io+). An IO is never shared between Ractors.
    def output
      fetch(:output) { $stderr }
    end

    # Install +value+ as this Ractor's log sink; +nil+ restores the default.
    def output=(value)
      if value.nil?
        reset(:output)
      else
        set(:output, value)
      end
    end
  end

  # Seed the loading Ractor's context so the lazy `||=` in {.current} cannot
  # race two of its threads into two contexts.
  Context.seed
end
