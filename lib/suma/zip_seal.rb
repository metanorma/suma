# frozen_string_literal: true

module Suma
  # Seals rubyzip for worker Ractors.
  #
  # * rubyzip defines many methods from Procs created at load time
  #   (+Zip::Dirtyable.mark_dirty+'s wrappers, the +Zip::Entry+ type
  #   predicates, the filesystem adapters), and a worker may only call
  #   methods whose defining Proc is shareable. {install} prepends a
  #   Module#define_method that makes a body shareable when its source is
  #   a rubyzip file, so no gem body is reimplemented. The install must
  #   precede the rubyzip load (RactorSupport.seal! installs before its
  #   preload): a rubyzip loaded earlier keeps its Proc-defined methods as
  #   shipped (its files cannot be read again: they build anonymous
  #   classes), and +seal!+ says so.
  # * +Zip::NullCompressor+ keeps its Singleton instance in a class
  #   instance variable a worker may read only when the value is shareable;
  #   the instance carries no state, so it is published frozen.
  # * The read-only tables a worker reads — the ones kept in constants
  #   (+Zip::ExtraField::ID_MAP+, each extra field's +HEADER_ID+) and the
  #   compression-method registry — are published frozen.
  module ZipSeal
    # The files whose define_method bodies the seal makes shareable.
    RUBYZIP_SOURCE = %r{/rubyzip-[^/]+/lib/zip/}

    class << self
      # Install the shareable define_method for rubyzip's sources, ahead
      # of the rubyzip load (RactorSupport.seal! does, ahead of its
      # preload).
      def install!
        return if @installed

        @shareable_definitions = 0
        ::Module.prepend(ShareableDefineMethod)
        @installed = true
      end

      def seal!
        return true if @sealed

        install!
        require "zip"
        warn_if_loaded_before_install
        singleton_classes.each { |klass| publish(klass) }
        publish_constants
        publish_registries
        @sealed = true
      end

      def warn_if_loaded_before_install
        return unless @shareable_definitions.zero?

        Utils.log("rubyzip was loaded before the Ractor seal; its " \
                  "Proc-defined methods stay main-Ractor-only", level: :debug)
      end

      # Called for every rubyzip define_method body made shareable.
      def note_shareable_definition!
        @shareable_definitions += 1
      end

      private

      def singleton_classes
        ::Zip.constants(false).filter_map do |name|
          klass = ::Zip.const_get(name, false)
          klass if klass.is_a?(Class) && klass.include?(::Singleton)
        end
      end

      def publish(klass)
        RactorSupport.shareable(klass.instance)
      rescue StandardError
        nil
      end

      # Zip::Decompressor keeps its compression-method registry in a class
      # instance variable a worker may read only when the value is
      # shareable; the registry is filled as the gem loads, so it is
      # published frozen.
      def publish_registries
        RactorSupport.shareable(::Zip::Decompressor.decompressor_classes)
      end

      # Publishes the read-only tables rubyzip keeps in constants (the
      # extra-field id map, each field's HEADER_ID) frozen, so a worker
      # reads them, and names every module (Module#name caches its result
      # in an instance variable, which a worker may not write). Modules
      # are walked by identity, not by name: the extra-field classes carry
      # lowercase names.
      def publish_constants(root = ::Zip, seen = {}.compare_by_identity)
        return if seen.key?(root)

        seen[root] = true
        root.constants(false).each do |name|
          publish_constant(root.const_get(name, false), seen)
        end
      end

      def publish_constant(value, seen)
        if value.is_a?(Module)
          value.name
          publish_constants(value, seen)
        elsif !RactorSupport.shareable?(value)
          RactorSupport.shareable(value)
        end
      end
    end

    # Prepended to Module: a +define_method(&block)+ body sourced from a
    # rubyzip file is made shareable as it is defined (the same Proc, its
    # captured environment frozen); a Proc that cannot be made shareable
    # keeps its form.
    module ShareableDefineMethod
      DIRTYABLE_SOURCE = %r{/zip/dirtyable\.rb\z}

      def define_method(name, method = nil, &block)
        if method.nil? && block
          block = shareable_body(block, name) if sealing_rubyzip_body?(block)
          return super(name, &block)
        end
        super(name, method, &block)
      end

      private

      def sealing_rubyzip_body?(block)
        source = block.source_location&.first
        !source.nil? && RUBYZIP_SOURCE.match?(source)
      end

      # The same Proc with its captured environment made shareable; a Proc
      # that cannot be made shareable keeps its form, except that a
      # Dirtyable wrapper (it captures the unfrozen "orig_<name>" string,
      # which Ruby refuses to share) is rebuilt from the method name with
      # the body it was generated from.
      def shareable_body(block, name)
        ZipSeal.note_shareable_definition!
        RactorSupport.shareable(block)
      rescue StandardError
        dirtyable_body(block, name) || block
      end

      def dirtyable_body(block, name)
        source = block.source_location&.first
        return unless source && DIRTYABLE_SOURCE.match?(source)

        original = "orig_#{name}".freeze
        RactorSupport.shareable(proc do |param|
          @dirty = true
          send(original, param)
        end)
      end
    end
  end
end
