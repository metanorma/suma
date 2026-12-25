# frozen_string_literal: true

module Suma
  # Seals Kernel#require for worker Ractors on Ruby 3.3–3.4 under Bundler.
  #
  # RubyGems' bundled-gems wrapper (Gem::BUNDLED_GEMS.replace_require in
  # bundled_gems.rb) defines Kernel#require and Kernel.require from Procs
  # that capture the spec list, and a worker may only call methods whose
  # defining Proc is shareable: every lazy require on a worker path raised
  # "defined with an un-shareable Proc in a different Ractor" (first met
  # through lutaml's YAML engine, metanorma/suma#320). Ruby 4.0's require
  # is built in. The seal keeps the wrapper for the main Ractor and routes
  # a worker's require to the require the wrapper wrapped.
  #
  # A feature still has to be loaded in the main Ractor before a worker
  # requires it (every Ruby before 3.4 refuses to load in a worker), so
  # the seal also loads the features the suma worker paths reach through
  # a lazy require inside a gem.
  module RequireSeal
    BUNDLED_GEMS_SOURCE = %r{/bundled_gems\.rb\z}

    # Loaded on demand inside glossarist (its export transforms).
    GLOSSARIST_FEATURES = %w[
      glossarist/transforms/concept_to_gloss_transform
      glossarist/transforms/concept_to_tbx_transform
    ].freeze

    class << self
      def seal!
        return true if @sealed

        seal_kernel if bundled_gems_require?
        load_lazy_features
        @sealed = true
      end

      private

      def bundled_gems_require?
        source = ::Kernel.instance_method(:require).source_location&.first
        !source.nil? && BUNDLED_GEMS_SOURCE.match?(source)
      end

      def seal_kernel
        [::Kernel.singleton_class, ::Kernel].each do |klass|
          klass.alias_method(:bundled_gems_require, :require)
          klass.define_method(:require, RactorSupport.shareable(body))
        end
        ::Kernel.class_eval { private :require }
      end

      # The worker's require skips the bundled-gems warning (it is about
      # features that will stop being bundled) and loads through the
      # require the wrapper wrapped; the main Ractor keeps the wrapper.
      def body
        proc do |name|
          if RactorSupport.main_ractor?
            bundled_gems_require(name)
          else
            no_warning_require(name)
          end
        end
      end

      def load_lazy_features
        if defined?(::Lutaml::Yamls::Adapter)
          ::Lutaml::Yamls::Adapter::YeptrisAdapter.available?
        end
        return unless defined?(::Glossarist)

        GLOSSARIST_FEATURES.each do |feature|
          require feature
        rescue LoadError
          nil
        end
      end
    end
  end
end
