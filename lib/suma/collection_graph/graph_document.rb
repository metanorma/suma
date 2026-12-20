# frozen_string_literal: true

module Suma
  module CollectionGraph
    # Serializable schema/domain collection graph document. Serializes
    # through lutaml-model mappings to YAML and JSON in the same shape as
    # the collection graph model: a schema version, typed nodes, directed
    # relations and metadata.
    class GraphDocument < Lutaml::Model::Serializable
      AliasContext = Struct.new(:canonical_owners, :id_owners, :claims, :seen,
                                :diagnostics, keyword_init: true)
      CycleContext = Struct.new(:adjacency, :state, :stack, :seen,
                                :diagnostics, keyword_init: true)
      EMPTY_LIST = [].freeze

      attribute :schema_version, :string
      attribute :nodes, Node, collection: true, default: -> { [] }
      attribute :relations, Relation, collection: true, default: -> { [] }
      attribute :metadata, :hash, default: -> { {} }
      attribute :diagnostics, Diagnostic, collection: true,
                                          default: -> { [] }

      def initialize(attributes = {})
        super({ schema_version: SCHEMA_VERSION }.merge(attributes || {}))
      end

      yaml do
        map "schema_version", to: :schema_version
        map "nodes", to: :nodes
        map "relations", to: :relations
        map "metadata", to: :metadata
        map "diagnostics", to: :diagnostics
      end

      json do
        map "schema_version", to: :schema_version
        map "nodes", to: :nodes
        map "relations", to: :relations
        map "metadata", to: :metadata
        map "diagnostics", to: :diagnostics
      end

      def add_node(node)
        nodes << node
        invalidate_indexes!
        self
      end

      def add_relation(relation)
        relations << relation
        invalidate_indexes!
        self
      end

      # Add a node derived from an existing node, plus its typed
      # derived-from relation. Used by schema-document and concept
      # derivations over the same graph identity.
      def add_derived_node(node, from:, role: nil, metadata: {})
        add_node(node)
        add_relation(
          Relation.new(type: "derived-from", from: node.id, to: from.to_s,
                       role: role, metadata: metadata || {}),
        )
        self
      end

      # Merge +other+ into this graph by node identity: a node whose id
      # or (canonical identity, variant) already exists is not duplicated,
      # relations are added once per merge key, and metadata keys already
      # present here win. Compose document, schema and derived graphs over
      # shared identity this way — one attachment or schema node can carry
      # many incoming relations without duplicated entries.
      def merge!(other)
        return self if other.nil?

        merge_nodes!(other.nodes)
        merge_relations!(other.relations)
        merge_metadata!(other.metadata)
        self
      end

      # Non-mutating merge: a new document holding both graphs' nodes and
      # relations, deduplicated by identity.
      def merge(other)
        GraphDocument.new(
          nodes: nodes.dup, relations: relations.dup,
          metadata: metadata.dup, diagnostics: diagnostics.dup
        ).merge!(other)
      end

      def node_by_id(id)
        id_index[id.to_s]
      end

      def resolve_all(reference)
        return EMPTY_LIST if reference.nil?

        ref = reference.to_s
        return EMPTY_LIST if ref.empty?

        reference_index.fetch(ref, EMPTY_LIST)
      end

      def resolve(reference)
        candidates = resolve_all(reference)
        candidates.length == 1 ? candidates.first : nil
      end

      def nodes_of_kind(kind)
        kind_index.fetch(kind.to_s, EMPTY_LIST)
      end

      # Structural children of a node (schema declarations, containment).
      def contained_elements(schema_id)
        source = reference_id(schema_id)
        structural_relations_for(source)
          .filter_map { |relation| resolve(relation.to) }
          .uniq(&:id)
      end

      # Schema ids directly referenced by +schema_id+'s interface edges.
      def interface_targets(schema_id)
        interface_adjacency.fetch(reference_id(schema_id), EMPTY_LIST)
      end

      # Transitive interface closure matching Suma::CorpusGraph semantics.
      def dependency_closure(schema_id)
        seen = {}
        queue = interface_targets(schema_id).dup
        until queue.empty?
          id = queue.shift
          next if seen.key?(id)

          seen[id] = true
          queue.concat(interface_targets(id))
        end
        seen.keys
      end

      # Reverse transitive interface closure matching CorpusGraph.
      def dependents_of(schema_id)
        target = reference_id(schema_id)
        dependents = reverse_closure(target)
        schema_ids = schema_id_set
        dependents.keys.select { |id| schema_ids.key?(id) }.sort
      end

      # Relations leaving +reference+ (resolved to its node).
      def outgoing_relations(reference)
        node = resolve(reference)
        return EMPTY_LIST if node.nil?

        from_relations.fetch(node.id.to_s, EMPTY_LIST)
      end

      # Relations pointing at +reference+ — the many incoming relations an
      # attachment or schema node carries.
      def incoming_relations(reference)
        node = resolve(reference)
        return EMPTY_LIST if node.nil?

        to_relations.fetch(node.id.to_s, EMPTY_LIST)
      end

      # Nodes derived from +reference+ (the schema-doc / concept layer),
      # optionally restricted to one derivation role.
      def derived_nodes_of(reference, role: nil)
        incoming_relations(reference)
          .select(&:derivation?)
          .select { |relation| role.nil? || relation.role.to_s == role.to_s }
          .filter_map { |relation| resolve(relation.from) }
          .uniq(&:id)
      end

      # Schema-entity nodes a document node references through its
      # document-schema links.
      def referenced_entities(reference)
        outgoing_relations(reference)
          .select(&:document?)
          .flat_map { |relation| contained_elements(relation.to) }
          .select { |node| node.kind.to_s == "schema-entity" }
          .uniq(&:id)
      end

      # Unresolved relation endpoints — the graph analogue of the
      # referential-closure gate.
      def closure_violations
        validate.diagnostics.select do |finding|
          finding.code == "unresolved_relation_target"
        end
      end

      def closed?
        closure_violations.empty?
      end

      # Change-impact invalidation (issue #295): given a changed schema or
      # declared-element node, every node invalidated by the change —
      # dependent schemas, their declarations, derived schema docs and
      # concepts, and the documents referencing them.
      def change_impact(reference)
        changed = resolve(reference)
        changed_id = changed ? changed.id.to_s : reference.to_s
        schemas = affected_schemas_for(changed)
        collections = impact_collections(changed, schemas)
        impact_report(changed_id, schemas, collections)
      end

      def invalidated_nodes(reference)
        change_impact(reference)["invalidated_nodes"]
      end

      # Attach a diagnostic to the contextual node it concerns
      # (metanorma/suma#297): the subject reference resolves to a node and
      # the finding attaches to that node; an unresolvable subject stays on
      # the graph-level diagnostics list.
      def attach_diagnostic(reference, diagnostic)
        node = resolve(reference)
        list = node ? node.diagnostics : diagnostics
        unless list.any? { |existing| duplicate_finding?(existing, diagnostic) }
          list << diagnostic
        end
        self
      end

      def attach_diagnostics(findings)
        Array(findings).each do |finding|
          attach_diagnostic(finding.subject, finding)
        end
        self
      end

      def diagnostics_for(reference)
        node = resolve(reference)
        return node.diagnostics if node

        diagnostics.select { |d| d.subject.to_s == reference.to_s }
      end

      def all_diagnostics
        diagnostics + nodes.flat_map(&:diagnostics)
      end

      def validate(attach: false)
        findings = []
        validate_node_identities(findings)
        validate_aliases(findings)
        validate_relations(findings)
        validate_structural_cycles(findings)
        attach_diagnostics(findings) if attach
        ValidationResult.new(diagnostics: findings)
      end

      def valid?
        validate.valid?
      end

      private

      # Lookup indexes: every query above resolves references in O(1)
      # against these lazily built maps instead of scanning all nodes and
      # relations per lookup — the scan-based lookups were quadratic in the
      # graph size (validate, closure, change impact).
      def invalidate_indexes!
        @reference_index = nil
        @kind_index = nil
        @id_index = nil
        @interface_adjacency = nil
        @reverse_interface_adjacency = nil
        @from_relations = nil
        @to_relations = nil
        @structural_children_index = nil
        self
      end

      def reference_index
        @reference_index ||= begin
          index = {}
          nodes.each do |node|
            node.references.each do |reference|
              (index[reference.to_s] ||= []) << node
            end
          end
          index.transform_values(&:freeze).freeze
        end
      end

      def kind_index
        @kind_index ||= nodes.group_by { |node| node.kind.to_s }
          .transform_values(&:freeze).freeze
      end

      def id_index
        @id_index ||= nodes.each_with_object({}) do |node, index|
          id = node.id.to_s
          index[id] = node unless index.key?(id)
        end.freeze
      end

      def interface_adjacency
        @interface_adjacency ||=
          relations.each_with_object({}) do |relation, index|
            next unless relation.interface?

            key = reference_id(relation.from)
            (index[key] ||= []) << reference_id(relation.to)
          end.transform_values(&:freeze).freeze
      end

      def reverse_interface_adjacency
        @reverse_interface_adjacency ||=
          interface_adjacency.each_with_object({}) do |(from, targets), index|
            targets.each { |target| (index[target] ||= []) << from }
          end.transform_values(&:freeze).freeze
      end

      def from_relations
        @from_relations ||= relation_index(:from)
      end

      def to_relations
        @to_relations ||= relation_index(:to)
      end

      def relation_index(side)
        relations.each_with_object({}) do |relation, index|
          key = reference_id(relation.public_send(side))
          (index[key] ||= []) << relation
        end.transform_values(&:freeze).freeze
      end

      def structural_children_index
        @structural_children_index ||= sorted_structural_children
      end

      def sorted_structural_children
        group_structural_relations.transform_values do |pairs|
          pairs.sort_by { |relation, index| [order_value(relation), index] }
            .map(&:first).freeze
        end.freeze
      end

      def group_structural_relations
        grouped = {}
        relations.each_with_index do |relation, index|
          next unless relation.structural?

          key = reference_id(relation.from)
          (grouped[key] ||= []) << [relation, index]
        end
        grouped
      end

      def reverse_closure(target)
        seen = {}
        queue = [target]
        extend_reverse_closure(queue, seen, target) until queue.empty?
        seen
      end

      def extend_reverse_closure(queue, seen, target)
        id = queue.shift
        reverse_interface_adjacency.fetch(id, EMPTY_LIST).each do |dependent|
          next if dependent == target || seen.key?(dependent)

          seen[dependent] = true
          queue << dependent
        end
      end

      def schema_id_set
        nodes_of_kind("schema").to_h { |node| [node.id.to_s, true] }
      end

      def identity_keys_for(list)
        list.each_with_object({}) do |node, index|
          next if node.canonical_id.to_s.empty?

          index[node.identity_key] = true
        end
      end

      def identity_duplicate?(identities, node)
        !node.canonical_id.to_s.empty? && identities.key?(node.identity_key)
      end

      def duplicate_finding?(left, right)
        left.code == right.code && left.subject == right.subject &&
          left.message == right.message
      end

      def affected_schemas_for(changed)
        return [] if changed.nil?

        kind = changed.kind.to_s
        if kind == "schema"
          dependents_of(changed.id)
        elsif kind.start_with?("schema-")
          owner = schema_owner_of(changed)
          owner.empty? ? [] : dependents_of(owner)
        else
          []
        end
      end

      def schema_owner_of(node)
        metadata_id = node.metadata_value("schema_id")
        return metadata_id.to_s unless metadata_id.to_s.empty?

        node.id.to_s.split(".").first.to_s
      end

      def affected_elements_for(changed, schemas)
        elements = schemas.flat_map { |id| contained_elements(id) }
        elements << changed if changed_element?(changed)
        elements.uniq(&:id)
      end

      def changed_element?(changed)
        kind = changed&.kind.to_s
        kind.start_with?("schema-") && kind != Derivation::SCHEMA_DOC_KIND
      end

      def impact_collections(changed, schemas)
        elements = affected_elements_for(changed, schemas)
        {
          elements: elements,
          concepts: concepts_for(elements),
          docs: schema_docs_for(schemas),
          documents: affected_documents_for(schemas),
        }
      end

      def concepts_for(elements)
        elements.flat_map do |node|
          derived_nodes_of(node.id, role: Derivation::CONCEPT_ROLE)
        end
      end

      def schema_docs_for(schemas)
        schemas.flat_map do |schema_id|
          derived_nodes_of(schema_id, role: Derivation::SCHEMA_DOC_ROLE)
        end
      end

      def impact_report(changed_id, schemas, collections)
        report_fields(changed_id, schemas, collections).merge(
          "invalidated_nodes" => invalidated_list(
            changed_id, schemas, collections
          ),
        )
      end

      def report_fields(changed_id, schemas, collections)
        {
          "changed" => changed_id,
          "affected_schemas" => schemas,
          "affected_elements" => element_ids(collections[:elements]),
          "affected_concepts" => element_ids(collections[:concepts]),
          "affected_schema_docs" => element_ids(collections[:docs]),
          "affected_documents" => element_ids(collections[:documents]),
        }
      end

      def merge_nodes!(other_nodes)
        ids = nodes.to_h { |node| [node.id.to_s, true] }
        identities = identity_keys_for(nodes)
        other_nodes.each { |node| add_merged_node(node, ids, identities) }
      end

      def add_merged_node(node, ids, identities)
        return if ids.key?(node.id.to_s) ||
          identity_duplicate?(identities, node)

        add_node(node)
        ids[node.id.to_s] = true
        return if node.canonical_id.to_s.empty?

        identities[node.identity_key] = true
      end

      def merge_relations!(other_relations)
        keys = relations.to_h { |relation| [relation.merge_key, true] }
        other_relations.each do |relation|
          key = relation.merge_key
          next if keys.key?(key)

          add_relation(relation)
          keys[key] = true
        end
      end

      def merge_metadata!(other_metadata)
        other_metadata.each do |key, value|
          metadata[key] = value unless metadata.key?(key)
        end
      end

      def affected_documents_for(schemas)
        schemas.flat_map do |schema_id|
          incoming_relations(schema_id)
            .select(&:document?)
            .filter_map { |relation| resolve(relation.from) }
        end.uniq(&:id)
      end

      def element_ids(items)
        items.map(&:id).uniq.sort
      end

      def invalidated_list(changed_id, schemas, collections)
        ids = [changed_id] + schemas + collections.values.flat_map do |nodes|
          element_ids(nodes)
        end
        ids.compact.reject(&:empty?).uniq.sort
      end

      def structural_relations_for(source)
        structural_children_index.fetch(source.to_s, EMPTY_LIST)
      end

      def order_value(relation)
        relation.order.nil? ? Float::INFINITY : relation.order
      end

      def reference_id(reference)
        resolve(reference)&.id || reference.to_s.downcase
      end

      def diagnostic(code, message, subject, details = {})
        Diagnostic.new(code: code, severity: "error", message: message,
                       subject: subject.to_s, details: details)
      end

      def validate_node_identities(diagnostics)
        groups = Hash.new { |hash, key| hash[key] = [] }
        nodes.each do |node|
          record_node_identity(node, groups, diagnostics)
        end
        validate_duplicate_ids(groups, diagnostics)
        validate_duplicate_identities(diagnostics)
      end

      def record_node_identity(node, groups, diagnostics)
        id = node.id.to_s
        record_node_id(node, id, groups, diagnostics)
        record_missing_identity(node, id, diagnostics)
      end

      def record_node_id(node, id, groups, diagnostics)
        if id.empty?
          diagnostics << diagnostic("missing_node_id", "Node has no id",
                                    node.title)
        else
          groups[id] << node
        end
      end

      def record_missing_identity(node, id, diagnostics)
        return unless node.identity.nil? ||
          node.identity.canonical.to_s.empty?

        diagnostics << diagnostic(
          "missing_identity",
          "Node '#{node.id}' has no canonical identity", id
        )
      end

      def validate_duplicate_ids(groups, diagnostics)
        groups.each do |id, group|
          next if group.length < 2

          diagnostics << diagnostic(
            "duplicate_id", "Duplicate node id '#{id}'", id,
            { "node_ids" => group.map(&:id) }
          )
        end
      end

      def validate_duplicate_identities(diagnostics)
        nodes.reject { |node| node.canonical_id.to_s.empty? }
          .group_by { |node| [node.canonical_id, node.variant_key] }
          .each do |(canonical, variant_key), group|
            next if group.length < 2

            diagnostics << duplicate_identity_diagnostic(
              canonical, variant_key, group
            )
          end
      end

      def duplicate_identity_diagnostic(canonical, variant_key, group)
        diagnostic(
          "duplicate_identity", "Duplicate identity '#{canonical}'",
          canonical,
          {
            "node_ids" => group.map(&:id),
            "variant" => variant_key.reject(&:empty?),
          }
        )
      end

      def validate_aliases(diagnostics)
        context = alias_context(diagnostics)
        nodes.each { |node| validate_node_aliases(node, context) }
        validate_shared_aliases(context)
      end

      def alias_context(diagnostics)
        owners = alias_owners
        AliasContext.new(
          canonical_owners: owners[:canonical],
          id_owners: owners[:id],
          claims: alias_claims,
          seen: {},
          diagnostics: diagnostics,
        )
      end

      def alias_owners
        nodes.each_with_object({ canonical: {}, id: {} }) do |node, owners|
          canonical = node.canonical_id.to_s
          owners[:canonical][canonical] ||= node unless canonical.empty?
          id = node.id.to_s
          owners[:id][id] ||= node unless id.empty?
        end
      end

      def alias_claims
        Hash.new { |hash, key| hash[key] = [] }
      end

      def validate_node_aliases(node, context)
        canonical = node.canonical_id.to_s
        return if canonical.empty?

        node.aliases.each do |name|
          validate_node_alias(name.to_s, canonical, context)
        end
      end

      def validate_node_alias(name, canonical, context)
        return if name.empty? || name == canonical

        context.claims[name] << canonical
        check_alias_owner(context.canonical_owners[name], name, canonical,
                          "canonical", context)
        check_alias_owner(context.id_owners[name], name, canonical, "node_id",
                          context)
      end

      def check_alias_owner(owner, name, canonical, kind, context)
        return if owner.nil? || owner.canonical_id.to_s == canonical

        key = [kind, name, canonical, owner.canonical_id.to_s]
        return if context.seen[key]

        context.seen[key] = true
        context.diagnostics << alias_conflict_diagnostic(
          name, canonical, kind,
          { "conflicting_canonical" => owner.canonical_id.to_s }
        )
      end

      def validate_shared_aliases(context)
        context.claims.each do |name, canonicals|
          unique = canonicals.uniq.sort
          next if unique.length < 2

          add_shared_alias_conflict(context, name, unique)
        end
      end

      def add_shared_alias_conflict(context, name, unique)
        key = ["identity", name, unique.join(",")]
        return if context.seen[key]

        context.seen[key] = true
        context.diagnostics << alias_conflict_diagnostic(
          name, unique.join(","), "identity",
          { "canonicals" => unique }
        )
      end

      def alias_conflict_diagnostic(name, canonical, kind, extra)
        details = {
          "conflict" => kind,
          "alias" => name,
          "canonical" => canonical,
        }.merge(extra)
        diagnostic("conflicting_alias",
                   "Alias '#{name}' conflicts with another identity",
                   name, details)
      end

      def validate_relations(diagnostics)
        relations.each_with_index do |relation, index|
          validate_relation_type(diagnostics, relation, index)
          relation_endpoints(relation).each do |side, reference|
            validate_relation_endpoint(diagnostics, relation, index, side,
                                       reference)
          end
        end
      end

      def validate_relation_type(diagnostics, relation, index)
        return unless relation.type.to_s.empty?

        diagnostics << diagnostic(
          "invalid_relation", "Relation at index #{index} has no type",
          index.to_s, { "index" => index }
        )
      end

      def validate_relation_endpoint(diagnostics, relation, index, side,
                                     reference)
        return unless resolve_all(reference).empty?

        diagnostics << diagnostic(
          "unresolved_relation_target",
          unresolved_message(relation, side, reference),
          reference.to_s,
          unresolved_details(relation, index, side, reference),
        )
      end

      def unresolved_message(relation, side, reference)
        "Relation '#{relation.type}' has unresolved #{side} '#{reference}'"
      end

      def unresolved_details(relation, index, side, reference)
        {
          "index" => index,
          "type" => relation.type.to_s,
          "endpoint" => side,
          "reference" => reference.to_s,
        }
      end

      def relation_endpoints(relation)
        [["from", relation.from], ["to", relation.to]]
      end

      def validate_structural_cycles(diagnostics)
        context = cycle_context(diagnostics)
        context.adjacency.each_key do |id|
          visit_cycles(id, context) unless context.state[id]
        end
      end

      def cycle_context(diagnostics)
        CycleContext.new(
          adjacency: structural_adjacency,
          state: {},
          stack: [],
          seen: {},
          diagnostics: diagnostics,
        )
      end

      def visit_cycles(id, context)
        context.state[id] = :visiting
        context.stack << id
        (context.adjacency[id] || []).each do |target|
          visit_cycle_target(target, context)
        end
        context.stack.pop
        context.state[id] = :visited
      end

      def visit_cycle_target(target, context)
        case context.state[target]
        when :visiting
          record_structural_cycle(context, target)
        when nil
          visit_cycles(target, context)
        end
      end

      def record_structural_cycle(context, target)
        start = context.stack.index(target)
        return if start.nil?

        cycle = context.stack[start..] + [target]
        key = canonical_cycle_key(cycle)
        return if context.seen[key]

        context.seen[key] = true
        context.diagnostics << cycle_diagnostic(cycle)
      end

      def cycle_diagnostic(cycle)
        diagnostic(
          "structural_cycle",
          "Structural cycle: #{cycle.join(' -> ')}", cycle.first,
          { "cycle" => cycle }
        )
      end

      def canonical_cycle_key(cycle)
        ids = cycle[0...-1]
        return [] if ids.empty?

        min_index = ids.each_with_index.min_by { |id, _| id }.last
        ids.rotate(min_index)
      end

      def structural_adjacency
        adjacency = Hash.new { |hash, key| hash[key] = [] }
        visited = {}
        nodes.each { |node| adjacency[node.id.to_s] }
        relations.each do |relation|
          add_structural_edges(adjacency, visited, relation)
        end
        adjacency
      end

      def add_structural_edges(adjacency, visited, relation)
        return unless relation.structural?

        edge = structural_edge(relation)
        return if edge.nil? || visited.key?(edge)

        visited[edge] = true
        adjacency[edge.first] << edge.last
      end

      def structural_edge(relation)
        from = resolve(relation.from)&.id
        to = resolve(relation.to)&.id
        [from, to] if from && to
      end
    end
  end
end
