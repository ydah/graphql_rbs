# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    module IR
      # kind: :builtin, :float, :typename, :enum, :scalar (const is the coder), :object, :union, :module, :input
      # name: the GraphQL name of a custom scalar; for :typename a type the object can have.
      Named = Data.define(:kind, :const, :rbs, :name) do
        def initialize(kind:, const:, rbs:, name: nil) = super
      end
      List = Data.define(:of)
      Nullable = Data.define(:of)

      # override: an included fragment module declares the same reader (abstract). A class implements it; a fragment
      # module sets this only when it narrows the type.
      # doc: the schema's description as comment lines, here and below.
      Field = Data.define(:key, :name, :type, :override, :doc)
      Klass = Data.define(:const, :fields, :includes, :children)
      # variants: [[typename, Klass]]; fallback: the class for possible types with nothing type-specific selected.
      Union = Data.define(:const, :variants, :fallback)
      FragmentModule = Data.define(:const, :fields, :includes, :children)
      # Another name for a Klass or a Union that is written earlier in the same operation.
      Alias = Data.define(:const, :node)
      # values: [[constant, GraphQL name, doc]]
      Enum = Data.define(:const, :values, :doc)
      Argument = Data.define(:key, :name, :type, :optional, :doc) do
        def initialize(key:, name:, type:, optional:, doc: []) = super
      end
      InputObject = Data.define(:const, :fields, :one_of, :doc)
      # document is the exact value of the generated DOCUMENT constant, which always ends with one newline.
      Operation = Data.define(:const, :name, :type, :file, :source, :document, :variables, :data, :children) do
        def subscription? = type == "subscription"
      end
      Program = Data.define(:types, :fragments, :operations)

      # Sorbet takes a comment line that starts with @ for an annotation, such as @abstract.
      def self.doc(member)
        member.description.to_s.strip.split(/\R/).map do |line|
          "# #{line.gsub(/[[:cntrl:]]/, " ").sub(/\A\s*@/) { |start| start.sub("@", "\\@") }}".rstrip
        end
      end

      def self.rbs(type)
        case type
        when Nullable then rbs(type.of) == "untyped" ? "untyped" : "#{rbs(type.of)}?"
        when List then "Array[#{rbs(type.of)}]"
        else type.rbs
        end
      end

      # nil omits a variable or input field; GraphqlRbs::NULL sends an explicit null where the schema allows one.
      def self.input_rbs(argument)
        type = argument.type
        return "#{rbs(type)}#{"?" if argument.optional}" unless type.is_a?(Nullable)

        "(#{rbs(type.of)} | GraphqlRbs::Null)?"
      end

      def self.build(schema, document, transformed, config, naming)
        Builder.new(schema, document, config, naming).program(transformed)
      end

      # A module must be defined before another includes it, also when the include is in a nested module. A fragment
      # that includes a module nested in another fragment's includes the other fragment too.
      def self.dependency_order(fragments)
        includes = ->(node) { node.includes + node.children.flat_map(&includes) }
        places = fragments.each_with_index.to_h { |fragment, i| [fragment.const, i] }
        ordered = {}
        visit = lambda do |fragment|
          next if ordered.key?(fragment.const)

          places.values_at(*includes.call(fragment)).compact.uniq.sort.each { |i| visit.call(fragments[i]) }
          ordered[fragment.const] = fragment
        end
        fragments.each(&visit)
        ordered.values
      end

      # Clears override on the readers a fragment module declares with the type an included module already gives them.
      def self.keep_narrowing_overrides(fragments)
        modules = {}
        index = ->(node) { (modules[node.const] = node).children.each(&index) }
        fragments.each(&index)
        clear = lambda do |node|
          fields = node.fields.map do |f|
            f.with(override: f.override && rbs(inherited_reader(modules, node, f.key).type) != rbs(f.type))
          end
          node.with(fields:, children: node.children.map(&clear))
        end
        fragments.map(&clear)
      end

      def self.inherited_reader(modules, node, key)
        node.includes.reverse_each do |const|
          included = modules.fetch(const)
          reader = included.fields.find { |f| f.key == key } || inherited_reader(modules, included, key)
          return reader if reader
        end
        nil
      end

      def self.operation_name_errors(operations)
        clashes = operations.group_by(&:file).select { |f, all| all[1] || %w[types fragments index].include?(f) }
        clashes.map do |file, group|
          names = group.map { |operation| "#{operation.name} (#{operation.source})" }.join(" and ")
          "#{names} would be written to #{file}.rb#{", which the generator uses" if group.one?}"
        end
      end

      # Names that differ only in the case of their first letter would define one class twice.
      def self.constant_errors(nodes)
        clashes = nodes.map(&:const).tally.select { |_, n| n > 1 }.keys
        clashes.map { |clash| "#{clash}: more than one type or fragment maps to this name" }
      end

      # A selection seen while merging a selection set. ctx is the fragment module that declares the field (nil when
      # no module does); conditions are the @include and @skip directives it depends on, none when it is always
      # present in the object; parent is the type the field was selected on.
      Ctx = Data.define(:const, :type)
      Contribution = Data.define(:node, :ctx, :conditions, :parent) do
        def conditional? = conditions.any?

        # True when the response can have this key without this selection's own fields, because of the other selection.
        def absent_from?(other) = !other.node.equal?(node) && (conditions - other.conditions).any?
      end
      Merged = Data.define(:fields, :includes) do
        # The same for two types that get the same class.
        def signature
          [includes, fields.transform_values { |all| all.map { |c| [c.node.object_id, c.ctx, c.conditions] } }]
        end
      end

      class Builder
        Nodes = GraphQL::Language::Nodes
        BUILTIN = { "String" => "String", "ID" => "String", "Int" => "Integer", "Boolean" => "bool" }.freeze

        def initialize(schema, document, config, naming)
          @schema = SchemaTypes.new(schema)
          @config = config
          @naming = naming
          @fragments = document.definitions.grep(Nodes::FragmentDefinition).to_h { |f| [f.name, f] }
          @operations = document.definitions.grep(Nodes::OperationDefinition)
          @types = {}
          @errors = [] # of which the user wants to see all at once
        end

        def program(transformed)
          fragments, operations = transformed.definitions.partition { |d| d.is_a?(Nodes::FragmentDefinition) }
          printed = fragments.to_h { |d| [d.name, d] }
          operations = @operations.zip(operations).map { |op, node| operation(op, node, printed) }.sort_by(&:file)
          fragments = @fragments.values.sort_by(&:name).map { |f| fragment(f) }
          refuse(@errors.uniq + IR.operation_name_errors(operations) + IR.constant_errors(@types.values + fragments))
          Program.new(types: @types.values.sort_by(&:const), operations:,
                      fragments: IR.keep_narrowing_overrides(IR.dependency_order(fragments)))
        end

        private

        def refuse(errors)
          raise Error, errors.join("\n") if errors.any?
        end

        def namespace = @config.namespace

        def fragment_const(name) = const_in("#{namespace}::Fragments", name)

        def const_in(scope, name) = "#{scope}::#{@naming.type_name(name, scope)}"

        def operation(op, node, printed)
          @selected = {}
          const = const_in(namespace, op.name)
          root = @schema.root(op.operation_type)
          data = klass("#{const}::Data", const, root, merge([[op.selections, nil, [], root]], @schema.applies_to(root)))
          used = used_fragments(op.selections).sort
          text = Nodes::Document.new(definitions: [node, *used.map { |n| printed.fetch(n) }])
          Operation.new(const:, name: op.name, type: op.operation_type || "query",
                        file: @naming.snake(op.name), source: op.filename,
                        document: "#{text.to_query_string.chomp}\n", variables: variables(op, const),
                        data: data.with(children: []), children: data.children)
        end

        def used_fragments(selections, found = [])
          selections.each do |node|
            if node.is_a?(Nodes::FragmentSpread)
              next if found.include?(node.name)

              found << node.name
              used_fragments(@fragments.fetch(node.name).selections, found)
            elsif node.respond_to?(:selections)
              used_fragments(node.selections, found)
            end
          end
          found
        end

        def variables(op, const)
          args = op.variables.map do |v|
            type = input_type(v.type)
            Argument.new(key: v.name, name: @naming.variable_name(v.name, "#{const}.execute"), type:,
                         optional: type.is_a?(Nullable) || !v.default_value.nil?)
          end
          check_names(args, op.variables, "rename one of the variables")
          required_first(args)
        end

        # Sorbet rejects a signature that declares an optional keyword before a required one.
        def required_first(args) = args.partition { |a| !a.optional }.flatten

        def fragment(definition)
          const = fragment_const(definition.name)
          type = @schema.type(definition.type.name)
          fragment_module(const, type, merge([[definition.selections, Ctx.new(const, type), [], type]],
                                             @schema.covering(type)))
        end

        def merge(groups, applies)
          fields = {}
          includes = groups.filter_map { |_, ctx, _, _| ctx&.const }.uniq
          groups.each do |selections, ctx, conditions, parent|
            walk(selections, applies, ctx, conditions, parent, fields, includes)
          end
          Merged.new(fields:, includes:)
        end

        # rubocop:disable-next Metrics/ParameterLists, Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
        def walk(selections, applies, ctx, outer, parent, fields, includes)
          selections.each do |node|
            conditions = outer | node.directives.select { |d| %w[include skip].include?(d.name) }.map(&:to_query_string)
            case node
            when Nodes::Field
              (fields[node.alias || node.name] ||= []) << Contribution.new(node, ctx, conditions, parent)
            when Nodes::InlineFragment
              type = node.type ? @schema.type(node.type.name) : parent
              next unless node.type.nil? || applies.call(type)

              inner = ctx && (node.type.nil? || @schema.covers?(type, ctx.type)) ? ctx : nil
              walk(node.selections, applies, inner, conditions, type, fields, includes)
            when Nodes::FragmentSpread
              definition = @fragments.fetch(node.name)
              type = @schema.type(definition.type.name)
              next unless applies.call(type)

              # A conditional spread may be absent, so the class cannot promise the fragment's interface.
              inner = conditions.any? ? nil : Ctx.new(fragment_const(node.name), type)
              includes << inner.const if inner && !includes.include?(inner.const)
              walk(definition.selections, applies, inner, conditions, type, fields, includes)
            end
          end
        end

        def klass(const, scope, type, merged)
          children = []
          fields = merged.fields.map do |key, contributions|
            field = field(key, contributions, type, scope, "#{const}##{key}") { |node| children << node }
            field.with(override: contributions.any?(&:ctx))
          end
          check_names(fields, merged.fields.each_value.map { |all| all.first.node }, "give one of them an alias")
          Klass.new(const:, fields:, includes: merged.includes, children:)
        end

        def fragment_module(const, type, merged)
          children = []
          own = merged.fields.select { |_, cs| cs.any? { |c| c.ctx&.const == const } }
          fields = own.map do |key, contributions|
            field = field(key, contributions, type, const, "#{const}##{key}", module_children: true) do |n|
              children << n
            end
            # Re-declaring a reader an included fragment declares narrows its type; Steep cannot type `super` there.
            field.with(override: contributions.any? { |c| c.ctx && c.ctx.const != const })
          end
          check_names(fields, own.each_value.map { |all| all.first.node }, "give one of them an alias")
          FragmentModule.new(const:, fields:, includes: merged.includes - [const], children:)
        end

        def field(key, contributions, owner, scope, where, module_children: false) # rubocop:disable Metrics/ParameterLists
          name = contributions.first.node.name
          definition = @schema.narrowest_field(name, [owner, *contributions.map(&:parent)])
          unwrapped = definition.type.unwrap
          leaf = if unwrapped.kind.composite?
                   child = composite("#{scope}::#{@naming.class_name(key, where)}", unwrapped, key, contributions,
                                     module_children)
                   yield child
                   composite_leaf(child)
                 else
                   name == "__typename" ? typename_leaf(owner) : scalar_leaf(unwrapped)
                 end
          type = wrap(definition.type) { leaf }
          type = Nullable.new(type) if contributions.all?(&:conditional?) && !type.is_a?(Nullable)
          doc = name == "__typename" ? [] : IR.doc(definition)
          Field.new(key:, name: @naming.method_name(key, where), type:, override: false, doc:)
        end

        def composite(const, type, key, contributions, module_children)
          groups = contributions.map do |c|
            others = contributions.select { |other| c.absent_from?(other) }
            verify_fragment_holds!(c, others, key)
            parent = @schema.narrowest_field(c.node.name, [c.parent]).type.unwrap
            [c.node.selections, child_ctx(c.ctx, contributions, key, const), others.empty? ? [] : c.conditions, parent]
          end
          return fragment_module(const, type, merge(groups, @schema.covering(type))) if module_children

          shared(const, type, groups) do
            next union(const, type, groups) if type.kind.abstract?

            klass(const, const, type, merge(groups, @schema.applies_to(type)))
          end
        end

        # The module is for the type that the field has in the fragment, which can be wider than the type here.
        def child_ctx(ctx, contributions, key, where)
          return unless ctx

          declared = contributions.select { |c| c.ctx == ctx }
          field = @schema.narrowest_field(declared.first.node.name, [ctx.type, *declared.map(&:parent)])
          Ctx.new("#{ctx.const}::#{@naming.class_name(key, where)}", field.type.unwrap)
        end

        # A selection on an interface or in a fragment is there again in the class of every type that it applies to.
        def shared(const, type, groups)
          selected = [type, groups.map { |selections, ctx, conditions, _| [selections.object_id, ctx, conditions] }]
          return Alias.new(const:, node: @selected[selected]) if @selected.key?(selected)

          @selected[selected] = yield
        end

        # The fragment's module promises that the object has the fields the fragment selects. Another selection that
        # makes the object appear without them breaks that promise.
        def verify_fragment_holds!(contribution, others, key)
          return if contribution.ctx.nil? || others.all? { |other| other.ctx == contribution.ctx }

          @errors << "#{position(contribution.node)}: #{key} is under @include or @skip in a fragment " \
                     "and is also selected outside it, so the object may lack the fragment's fields; " \
                     "put the directive on the fragment spread or use another alias"
        end

        # The nodes are those that the members come from, in the same order.
        def check_names(members, nodes, advice)
          members.zip(nodes).group_by { |member, _| member.name }.each do |name, clash|
            next if clash.one?

            @errors << "#{position(clash.last.last)}: #{clash.map { |member, _| member.key }.join(" and ")} have the " \
                       "Ruby name #{name}; #{advice}"
          end
        end

        def position(node) = "#{node.filename}:#{node.line}:#{node.col}"

        def union(const, type, groups)
          common = merge(groups, @schema.covering(type))
          specific, generic = @schema.possible(type).map { |t| [t, merge(groups, @schema.applies_to(t))] }
                                     .partition { |_, merged| merged.signature != common.signature }
          return klass(const, const, type, common) if specific.empty?

          variants = specific.map do |t, merged|
            name = @naming.class_name(t.graphql_name, const, ["Other"])
            [t.graphql_name, klass("#{const}::#{name}", "#{const}::#{name}", t, merged)]
          end
          other = "#{const}::Other"
          Union.new(const:, variants:, fallback: (klass(other, other, type, common) if generic.any?))
        end

        def composite_leaf(node)
          case node
          when Alias then composite_leaf(node.node)
          when FragmentModule then Named.new(kind: :module, const: node.const, rbs: node.const)
          when Union
            consts = [*node.variants.map { |_, k| k.const }, node.fallback&.const].compact
            Named.new(kind: :union, const: node.const, rbs: "(#{consts.join(" | ")})")
          else Named.new(kind: :object, const: node.const, rbs: node.const)
          end
        end

        def typename_leaf(owner)
          Named.new(kind: :typename, const: nil, rbs: "String", name: @schema.possible(owner).map(&:graphql_name).min)
        end

        def scalar_leaf(type)
          name = type.graphql_name
          return Named.new(kind: :enum, const: enum(type), rbs: enum(type)) if type.kind.enum?
          return Named.new(kind: :float, const: nil, rbs: "Float") if name == "Float"
          return Named.new(kind: :builtin, const: nil, rbs: BUILTIN[name]) if BUILTIN.key?(name)

          scalar = @config.scalars.fetch(name)
          Named.new(kind: :scalar, const: scalar[:coder], rbs: scalar[:type], name:)
        end

        def wrap(type, &)
          return wrap_non_null(type.of_type, &) if type.non_null?

          Nullable.new(wrap_non_null(type, &))
        end

        def wrap_non_null(type, &leaf) = type.list? ? List.new(wrap(type.of_type, &leaf)) : leaf.call(type)

        def input_type(node)
          return wrap_input_non_null(node.of_type) if node.is_a?(Nodes::NonNullType)

          Nullable.new(wrap_input_non_null(node))
        end

        def wrap_input_non_null(node)
          return List.new(input_type(node.of_type)) if node.is_a?(Nodes::ListType)

          input_leaf(@schema.type(node.name))
        end

        def input_leaf(type)
          return scalar_leaf(type) unless type.kind.input_object?

          const = const_in("#{namespace}::Types", type.graphql_name)
          unless @types.key?(type.graphql_name)
            @types[type.graphql_name] = nil
            fields = input_fields(type, const)
            @types[type.graphql_name] = InputObject.new(const:, fields:, one_of: type.one_of?, doc: IR.doc(type))
          end
          Named.new(kind: :input, const:, rbs: const)
        end

        def input_fields(type, const)
          names = @naming.input_names(type.arguments.keys, const)
          fields = type.arguments.values.map do |arg|
            field_type = wrap(arg.type) { |t| input_leaf(t) }
            optional = field_type.is_a?(Nullable) || arg.default_value?
            field_type = field_type.of if type.one_of? # takes no null
            Argument.new(key: arg.graphql_name, name: names.fetch(arg.graphql_name), type: field_type, optional:,
                         doc: IR.doc(arg))
          end
          required_first(fields)
        end

        def enum(type)
          const = const_in("#{namespace}::Types", type.graphql_name)
          @types[type.graphql_name] ||= begin
            constants = @naming.enum_constants(type.values.keys, const)
            values = constants.map { |value, name| [name, value, IR.doc(type.values.fetch(value))] }
            Enum.new(const:, values:, doc: IR.doc(type))
          end
          const
        end
      end
    end
  end
end
