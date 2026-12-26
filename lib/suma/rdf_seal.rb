# frozen_string_literal: true

module Suma
  # Seals the third-party rdf gem (3.3.x) for worker Ractors.
  #
  # rdf keeps its process state in module and class instance variables,
  # class variables, and per-object Mutexes; a worker Ractor may read only
  # shareable values, so almost every rdf call fails there as shipped. The
  # seal runs once in the main Ractor (from RactorSupport.seal!) and makes
  # the read-only parts shareable, routing the rest per Ractor:
  #
  # * RDF::URI allocates a Mutex per object and derives its frozen
  #   components under it. The seal drops the Mutex (freeze computes every
  #   memo in one go) so a frozen URI is shareable, and the URI constants
  #   (RDF::Literal::DATATYPE, XSD_STRING, the vocabulary attribute
  #   tables) are published as global read-only content.
  # * RDF.config is snapshotted as a frozen reader; workers never see the
  #   mutable OpenStruct.
  # * RDF::URI.cache moves to a per-Ractor Context slot (and the vocabulary
  #   term lookup that uses it runs per Ractor through method_missing).
  # * RDF::Literal.datatype_map is published as a frozen table; the
  #   vocabulary instances suma owns (OWL, RDFS, XSD) freeze and become
  #   shareable.
  # * The RDF namespace terms (RDF.type, RDF.nil, ...) are served from a
  #   frozen name => URI table in a worker, never touching the RDFV
  #   constant's unshareable class state.
  # * RDF::Writer.format / RDF::Format read a frozen format table in a
  #   worker instead of the Format class-variable registries.
  #
  # Call sites in the main Ractor keep their original rdf behaviour.
  module RdfSeal
    class << self
      attr_reader :sealed_config, :sealed_datatype_map, :sealed_formats,
                  :sealed_format_attributes, :sealed_writer_formats

      # True once the format registry has been snapshotted.
      def sealed?
        !@sealed_formats.nil?
      end

      def seal!
        return true if @sealed
        return true unless defined?(::RDF::URI)

        seal_state!
        seal_dispatch!
        @sealed = true
        true
      end

      # The namespace term +property+ names (RDF.type, RDF._1, RDF.to_uri),
      # or nil when it names none.
      def namespace_term(property)
        return unless @rdf_terms

        if (uri = @rdf_terms[property])
          ::RDF::Vocabulary::Term.intern(uri, vocab: @rdf_vocabulary,
                                              attributes: {})
        elsif NAMESPACE_URI_NAMES.include?(property)
          ::RDF::URI.intern(@rdf_namespace)
        elsif NUMBERED_NODE.match?(property.to_s)
          ::RDF::URI.intern("#{@rdf_namespace}#{property}")
        end
      end

      # The term behind a sealed vocabulary accessor: the attributed term
      # in the main Ractor, a fresh per-Ractor term elsewhere (an
      # attributed term carries an unshareable default Proc and cannot be
      # shared).
      def term(uri, vocabulary, name)
        if RactorSupport.main_ractor?
          @original_terms.fetch([vocabulary, name]) do
            ::RDF::Vocabulary::Term.intern(uri, vocab: vocabulary,
                                                attributes: {})
          end
        else
          ::RDF::Vocabulary::Term.intern(uri, vocab: vocabulary, attributes: {})
        end
      end

      # Redefine the term accessor +name+ on +vocabulary+ through a
      # shareable Proc carrying only the term's URI string.
      def seal_accessor(vocabulary, name)
        term = accessor_term(vocabulary, name)
        return unless term
        return if @sealed_accessors[[vocabulary, name]]

        @original_terms[[vocabulary, name]] = term
        define_accessor(vocabulary, name, term)
      end

      # The URI a term accessor answers, or nil when +name+ is no
      # identifier or answers no URI.
      def accessor_term(vocabulary, name)
        return unless name.to_s.match?(/\A[A-Za-z]\w*\z/)

        term = vocabulary.public_send(name)
        term if term.is_a?(::RDF::URI)
      rescue StandardError
        nil
      end

      def define_accessor(vocabulary, name, term)
        uri = term.to_s.freeze
        body = proc { RdfSeal.term(uri, self, name) }
        vocabulary.singleton_class.define_method(name,
                                                 RactorSupport.shareable(body))
        @sealed_accessors[[vocabulary, name]] = true
      end

      LATE_BOUND_SOURCE = %r{/rdf/util/aliasing\.rb\z}
      NAMESPACE_URI_NAMES = %i[to_uri to_iri].freeze
      NUMBERED_NODE = /\A_\d+\z/
      RDF_NAMESPACE = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

      def late_bound_alias?(method)
        source = method.source_location&.first
        source && LATE_BOUND_SOURCE.match?(source)
      end

      # Redefine +name+ on +mod+ as a shareable late-bound alias. The
      # dispatch is __send__ on purpose: an alias resolves its target
      # through the receiver at call time, whatever its visibility, and
      # public_send broke the writer aliases to non-public targets.
      def define_shareable_alias(mod, name, target)
        body = proc { |*args, &args_block|
          __send__(target, *args, &args_block)
        }
        mod.define_method(name, RactorSupport.shareable(body))
      end

      private

      # Phase one: the shareable tables (URIs, config, the format
      # registry) and the vocabulary accessors, in dependency order.
      def seal_state!
        seal_uri!
        seal_config!
        seal_uri_cache!
        seal_literal_constants!
        seal_literal_map!
        seal_vocabulary_freeze!
        seal_vocabulary_accessors!
        seal_rdf_namespace!
        seal_formats!
        seal_live_uri_mutexes!
      end

      # Phase two: the dispatch a worker takes instead of the gem's
      # module state.
      def seal_dispatch!
        seal_aliases!
        seal_ntriples_serialize!
        seal_config_prepend!
        seal_literal_prepend!
        seal_namespace_prepend!
        seal_format_prepend!
      end

      def seal_uri!
        ::RDF::URI.prepend(UriMethods)
      end

      # Ruby 4.1 refuses to deep-copy an object holding a Mutex into a
      # worker (`can not copy Array object`), so a URI built before the
      # prepend must lose its Mutex like the vocabulary constants do;
      # every live unfrozen URI takes the shareable null mutex (a frozen
      # URI was published by the seal and is already copyable).
      def seal_live_uri_mutexes!
        ObjectSpace.each_object(::RDF::URI) do |uri|
          uri.__seal_ractor__ unless uri.frozen?
        end
      end

      def seal_config!
        config = ::RDF.config
        @sealed_config = RactorSupport.shareable(
          SealedConfig.new(config.cache_size, config.uri_cache_size,
                           config.node_cache_size),
        )
      end

      def seal_uri_cache!
        ::RDF::URI.singleton_class.prepend(CacheMethods)
      end

      # Freeze the URI-held constants in place so a worker reads them:
      # RDF::Literal::XSD_STRING and every literal subclass DATATYPE.
      def seal_literal_constants!
        publish_uri(::RDF::Literal::XSD_STRING)
        literal_datatypes.each { |uri| publish_uri(uri) }
        publish_term_attributes
      end

      def literal_datatypes
        ::RDF::Literal.constants(false).filter_map do |name|
          klass = ::RDF::Literal.const_get(name, false)
          next unless klass.is_a?(Class) && klass.const_defined?(:DATATYPE,
                                                                 false)

          klass.const_get(:DATATYPE, false)
        end
      end

      def publish_term_attributes
        ::RDF::Vocabulary::Term::ATTR_URIs.each_value { |uri| publish_uri(uri) }
        ::RDF::Vocabulary::Term::URI_ATTRs.each_key { |uri| publish_uri(uri) }
        RactorSupport.shareable(::RDF::Vocabulary::Term::ATTR_URIs)
        RactorSupport.shareable(::RDF::Vocabulary::Term::URI_ATTRs)
      end

      # A URI created before the prepend still carries its Mutex.
      def publish_uri(uri)
        return uri if RactorSupport.shareable?(uri)

        uri.__seal_ractor__
        RactorSupport.shareable(uri)
      end

      def seal_literal_map!
        @sealed_datatype_map = RactorSupport.shareable(
          ::RDF::Literal.datatype_map.dup,
        )
      end

      # RDF::Vocabulary undefines freeze; restore it (the only state is
      # the URI string) and freeze the vocabulary instances suma owns so a
      # worker reads them as global read-only content. Term lookup then
      # runs per Ractor through method_missing and the per-Ractor cache.
      def seal_vocabulary_freeze!
        ::RDF::Vocabulary.class_eval do
          def freeze
            @uri = @uri.freeze if instance_variable_defined?(:@uri)
            Kernel.instance_method(:freeze).bind_call(self)
          end
        end
        [::Suma::OwlProjection::OWL, ::Suma::OwlProjection::RDFS,
         ::Suma::OwlProjection::XSD].each(&:freeze)
      end

      # Vocabulary#property defines each term accessor from a Proc that
      # closes over the attributed term, so a worker cannot call it (and
      # the attributed term itself is unshareable). Every accessor is
      # redefined through a shareable Proc: the main Ractor keeps the
      # original term, a worker interns a fresh one. Vocabularies defined
      # after the seal take the shareable path through PropertySeal.
      def seal_vocabulary_accessors!
        @original_terms = {}
        @sealed_accessors = {}
        ::RDF::VOCABS.each_value { |params| ::RDF.const_get(params[:class_name]) }
        vocabulary_classes.each do |klass|
          accessor_names(klass).each { |name| seal_accessor(klass, name) }
        end
        ::RDF::Vocabulary.singleton_class.prepend(PropertySeal)
      end

      def accessor_names(klass)
        singleton_methods_of(klass).reject do |name|
          name.to_s.start_with?("__") || SKIP_ACCESSORS.include?(name)
        end
      end

      # Every vocabulary class below RDF::Vocabulary (the gem's RDF::RDFS,
      # RDF::OWL, RDF::RDFV and the suma-created ones).
      def vocabulary_classes(klass = ::RDF::Vocabulary)
        klass.subclasses.flat_map { |sub| [sub] + vocabulary_classes(sub) }
      end

      def singleton_methods_of(object)
        Kernel.instance_method(:singleton_methods).bind_call(object, false)
      end

      def seal_rdf_namespace!
        @rdf_namespace = RDF_NAMESPACE
        @rdf_vocabulary = ::RDF::Vocabulary.new(RDF_NAMESPACE).freeze
        @rdf_terms = RactorSupport.shareable(rdfv_terms)
      end

      def rdfv_terms
        singleton_methods_of(::RDF::RDFV).each_with_object({}) do |name, terms|
          next if name.to_s.start_with?("__")

          terms[name] = ::RDF::RDFV.public_send(name).to_s
        rescue StandardError
          nil
        end
      end

      def seal_formats!
        # The writer libraries the projection path reaches (Turtle, and
        # N-Triples for term serialization) must be loaded before the
        # registry is snapshotted: a format registers when its file loads.
        %w[rdf/ntriples rdf/turtle].each { |lib| require lib }
        formats = ::RDF::Format.each.to_a
        @sealed_formats = RactorSupport.shareable(formats)
        records = formats.to_h { |format| [format, format_record(format)] }
        @sealed_format_attributes = RactorSupport.shareable(records)
        @sealed_writer_formats = RactorSupport.shareable(
          writer_formats(records),
        )
      end

      def writer_formats(records)
        records.filter_map do |format, record|
          [record[:writer], format] if record[:writer]
        end.to_h
      end

      def format_record(format)
        uri = format.uri
        RactorSupport.shareable(
          reader: format.reader,
          writer: format.writer,
          content_type: format.content_type,
          content_encoding: format.content_encoding,
          file_extension: format.file_extension,
          accept_type: format.accept_type,
          uri: uri.nil? ? nil : publish_uri(uri),
        )
      end

      # RDF::Util::Aliasing::LateBound defines every alias from a Proc
      # created at load time, and a worker may only call methods whose
      # defining Proc is shareable. Each such alias only __send__s its
      # target name, so a recording receiver names the target and the
      # alias is redefined with a shareable Proc; aliases defined later
      # take the shareable path directly.
      def seal_aliases!
        ObjectSpace.each_object(Module) do |mod|
          next unless mod.singleton_class.include?(::RDF::Util::Aliasing::LateBound)

          mod.instance_methods(false).each do |name|
            method = mod.instance_method(name)
            next unless late_bound_alias?(method)

            target = AliasProbe.target_of(mod, method)
            define_shareable_alias(mod, name, target) if target
          end
        end
        ::RDF::Util::Aliasing::LateBound.prepend(ShareableAliasing)
      end

      # RDF::NTriples::Writer.serialize memoizes its writer in a module
      # ivar; a worker keeps the writer in its Context instead.
      def seal_ntriples_serialize!
        require "rdf/ntriples" unless defined?(::RDF::NTriples::Writer)
        ::RDF::NTriples::Writer.singleton_class.prepend(NTriplesSerializeMethods)
      end

      def seal_config_prepend!
        ::RDF.singleton_class.prepend(ConfigMethods)
      end

      def seal_literal_prepend!
        ::RDF::Literal.singleton_class.prepend(LiteralMethods)
      end

      def seal_namespace_prepend!
        ::RDF.singleton_class.prepend(NamespaceMethods)
      end

      def seal_format_prepend!
        ::RDF::Writer.singleton_class.prepend(WriterFormatMethods)
        ::RDF::Format.singleton_class.prepend(FormatMethods)
      end
    end

    # Singleton methods of a vocabulary that are not term accessors.
    SKIP_ACCESSORS = %i[method_missing respond_to_missing?].freeze

    # Prepended to RDF::Vocabulary's singleton: a vocabulary defined after
    # the seal gets shareable term accessors as it defines them.
    module PropertySeal
      def property(*args)
        result = super
        name = args.first.is_a?(Hash) ? nil : args.first
        RdfSeal.seal_accessor(self, name.to_sym) if name
        result
      end
    end

    # A frozen reader for RDF.config: the worker never sees the mutable
    # OpenStruct, only the values it had when the main Ractor sealed.
    SealedConfig = Struct.new(:cache_size, :uri_cache_size, :node_cache_size)

    # Records the name a late-bound alias __send__s.
    class AliasProbe
      def self.target_of(mod, method)
        probe = probe_for(mod)
        received = nil
        quietly do
          probe.define_singleton_method(:__send__) { |name, *| received = name }
        end
        method.bind_call(probe)
        received
      rescue StandardError
        nil
      end

      # Ruby warns on every redefinition of __send__ ($VERBOSE = nil
      # quiets it); the recorder answers nothing.
      def self.quietly
        verbose = $VERBOSE
        $VERBOSE = nil
        yield
      ensure
        $VERBOSE = verbose
      end

      # An instance of the module: allocated without initialization for a
      # class, a fresh object extended with it for a module.
      def self.probe_for(mod)
        mod.is_a?(Class) ? mod.allocate : Object.new.extend(mod)
      end
    end

    # Prepended to RDF::Util::Aliasing::LateBound: aliases defined after
    # the seal are shareable from the start.
    module ShareableAliasing
      def alias_method(new_name, old_name)
        RdfSeal.define_shareable_alias(self, new_name.to_sym, old_name.to_sym)
        self
      end
    end

    # Replaces the per-URI Mutex. RDF::URI#freeze synchronizes on it once,
    # and RDF::URI itself never contends on it; a frozen no-op object is
    # shareable, where a Mutex is not, so a frozen URI becomes shareable
    # and the rdf URI constants are global read-only content.
    module NullMutex
      def synchronize
        yield
      end
    end

    NULL_MUTEX = Object.new.extend(NullMutex).freeze

    # Prepended to RDF::URI: URIs built from now on carry the shareable
    # null mutex.
    module UriMethods
      def initialize(*args, **options)
        super
        @mutex = NULL_MUTEX
      end

      # Called by the seal for URIs constructed before the prepend: swap
      # the Mutex for the shareable null mutex.
      def __seal_ractor__
        @mutex = NULL_MUTEX
      end
    end

    # Prepended to RDF::URI's singleton: a per-Ractor intern cache.
    module CacheMethods
      def cache
        Context.current.fetch(:rdf_uri_cache) do
          require "rdf/util/cache" unless defined?(::RDF::Util::Cache)
          ::RDF::Util::Cache.new(RDF.config.uri_cache_size)
        end
      end
    end

    # Prepended to RDF::NTriples::Writer's singleton: the per-Ractor
    # serialization writer (the original memo lives in a module ivar).
    module NTriplesSerializeMethods
      def serialize(value)
        return super if RactorSupport.main_ractor?

        serialize_with(Context.current.fetch(:rdf_ntriples_writer) do
          new
        end, value)
      end

      private

      def serialize_with(writer, value)
        case value
        when nil then nil
        when FalseClass then value.to_s
        when ::RDF::Statement then "#{writer.format_statement(value)}\n"
        when ::RDF::Term then writer.format_term(value)
        else
          raise ArgumentError, "expected an RDF::Statement or RDF::Term, " \
                               "but got #{value.inspect}"
        end
      end
    end

    # Prepended to RDF's singleton: the config read.
    module ConfigMethods
      def config
        sealed = RdfSeal.sealed_config
        return sealed if sealed && !RactorSupport.main_ractor?

        super
      end
    end

    # Prepended to RDF::Literal's singleton: the datatype map.
    module LiteralMethods
      def datatype_map
        sealed = RdfSeal.sealed_datatype_map
        sealed || super
      end
    end

    # Prepended to RDF's singleton: the namespace terms (RDF.type, ...).
    module NamespaceMethods
      def method_missing(property, *args)
        term = RdfSeal.namespace_term(property) if worker_lookup?(args)
        return super unless term

        term
      end

      def respond_to_missing?(property, _include_private = false)
        !RdfSeal.namespace_term(property).nil? || super
      end

      private

      def worker_lookup?(args)
        args.empty? && !RactorSupport.main_ractor?
      end
    end

    # Prepended to RDF::Writer's singleton: the format class lookup.
    module WriterFormatMethods
      def format(klass = nil)
        return super unless klass.nil?

        formats = RdfSeal.sealed_writer_formats
        return super unless formats && !RactorSupport.main_ractor?

        formats[self]
      end
    end

    # Prepended to RDF::Format's singleton: a worker reads the sealed
    # format registry instead of the Format class variables. Definition
    # calls (an argument or a block) stay on the original path.
    module FormatMethods
      def each(*args, **options, &)
        formats = sealed_attribute(:each)
        return super unless formats && args.empty? && options.empty?

        formats.each(&)
      end

      def reader(klass = nil, &block)
        return super if klass || block

        sealed_attribute(:reader) || super
      end

      def writer(klass = nil, &block)
        return super if klass || block

        sealed_attribute(:writer) || super
      end

      def content_type(type = nil, options = {})
        return super unless type.nil? && options.empty?

        sealed_attribute(:content_type) || super
      end

      def content_encoding(encoding = nil)
        return super unless encoding.nil?

        sealed_attribute(:content_encoding) || super
      end

      def file_extension
        sealed_attribute(:file_extension) || super
      end

      def accept_type
        sealed_attribute(:accept_type) || super
      end

      def uri
        sealed_attribute(:uri) || super
      end

      private

      # The sealed attribute for this format, in a worker only.
      def sealed_attribute(key)
        return unless RdfSeal.sealed? && !RactorSupport.main_ractor?

        return RdfSeal.sealed_formats if key == :each

        RdfSeal.sealed_format_attributes.fetch(self, {})[key]
      end
    end
  end
end
