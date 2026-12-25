# frozen_string_literal: true

require "openssl"

module Suma
  # Seals the openssl gem's digest classes for worker Ractors.
  #
  # OpenSSL::Digest defines every algorithm class (SHA1, SHA256, ...) from
  # Procs created at load time — `define_method(:initialize, ->(data = nil)
  # { super(name, data) })` plus the singleton +digest+ / +hexdigest+
  # helpers — and a worker may only call methods whose defining Proc is
  # shareable, so `OpenSSL::Digest::SHA1.new` raises there. suma's term
  # extraction hits it first through glossarist's +uuid_v5+
  # (glossarist/glossarist-ruby#319). The seal redefines each through a
  # shareable Proc; behaviour is unchanged.
  module OpenSslSeal
    class << self
      def seal!
        return true if @sealed
        return true unless defined?(::OpenSSL::Digest)

        algorithm_classes.each { |klass| seal_algorithm(klass) }
        @sealed = true
      end

      private

      def seal_algorithm(klass)
        name = klass.name.split("::").last.freeze
        define(klass, :initialize) { |data = nil| super(name, data) }
        define(klass.singleton_class, :digest) { |data| new.digest(data) }
        define(klass.singleton_class, :hexdigest) { |data| new.hexdigest(data) }
      end

      # The classes openssl generated under OpenSSL::Digest.
      def algorithm_classes
        ::OpenSSL::Digest.constants(false).filter_map do |constant|
          klass = ::OpenSSL::Digest.const_get(constant, false)
          klass if klass.is_a?(Class) && klass.superclass == ::OpenSSL::Digest
        end
      end

      # +body+ is created over the frozen algorithm +name+ so it can be
      # made shareable.
      def define(klass, method_name, &body)
        klass.define_method(method_name, RactorSupport.shareable(body))
      end
    end
  end
end
