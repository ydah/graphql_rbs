# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Ruby names for GraphQL names (design doc section 7). Collisions with methods every generated object already has,
    # or with constants the generated signatures refer to, get a trailing "_" and a warning.
    class Naming
      # Public methods of Object in a Ruby without gems loaded (identical on 3.3 and 4.0), fixed here so the output
      # does not depend on what the generator process has loaded.
      OBJECT_METHODS = %w[
        __id__ __send__ class clone define_singleton_method display dup enum_for extend freeze hash inspect
        instance_eval instance_exec instance_variable_get instance_variable_set instance_variables itself method
        methods object_id private_methods protected_methods public_method public_methods public_send
        remove_instance_variable send singleton_class singleton_method singleton_methods tap then to_enum to_s
        yield_self
      ].freeze
      KEYWORDS = %w[
        __ENCODING__ __FILE__ __LINE__ alias and begin break case class def defined? do else elsif end ensure false
        for if in module next nil not or redo rescue retry return self super then true undef unless until when while
        yield _1 _2 _3 _4 _5 _6 _7 _8 _9
      ].freeze
      RUNTIME_METHODS = %w[to_h to_json as_json deconstruct_keys to_graphql initialize].freeze
      RESERVED_METHODS = (OBJECT_METHODS + KEYWORDS + RUNTIME_METHODS).to_set.freeze
      # The generated signatures refer to these by their short names, so no generated constant may shadow them.
      SIGNATURE_CONSTANTS = %w[String Integer Float Array Hash Time Date BigDecimal GraphqlRbs].freeze
      RESERVED_CONSTANTS = %w[Data Result Types Fragments].freeze

      TAKEN = "would hide a constant that the generated code uses"

      attr_reader :warnings

      def initialize(config)
        @warnings = []
        @signature_constants = (SIGNATURE_CONSTANTS + [config.namespace.split("::").first, *("T" if config.rbi_out)] +
                                config.scalars.values.flat_map { |s| s[:type].scan(/(?<![\w:])[A-Z]\w*/) }).to_set
        @reserved_constants = @signature_constants | RESERVED_CONSTANTS
      end

      def snake(name)
        name.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
      end

      def method_name(key, where)
        name = snake(key)
        return name unless RESERVED_METHODS.include?(name)

        warn_rename(where, name, "#{name}_")
      end

      def variable_name(key, where)
        name = snake(key)
        return name unless KEYWORDS.include?(name) || %w[client block response].include?(name)

        warn_rename(where, name, "#{name}_")
      end

      def class_name(key, where, extra_reserved = [])
        name = key.split("_").reject(&:empty?).map { |part| part[0].upcase + part[1..] }.join
        name = "T#{name}" unless name.match?(/\A[A-Z]/)
        return name unless @reserved_constants.include?(name) || extra_reserved.include?(name)

        warn_rename(where, name, "#{name}_", TAKEN)
      end

      # The constant of an operation, a fragment, an enum or an input object, defined in the module where.
      def type_name(name, where)
        name = "T#{name}" if name.start_with?("_")
        const = name[0].upcase + name[1..]
        @signature_constants.include?(const) ? warn_rename(where, const, "#{const}_", TAKEN) : const
      end

      def enum_constant(value, where)
        name = value.match?(/\A[A-Z]/) ? value : value.upcase
        name = "V#{name}" unless name.match?(/\A[A-Z]/)
        @signature_constants.include?(name) ? warn_rename(where, name, "#{name}_", TAKEN) : name
      end

      # [[constant, value], ...]. Unlike a field, a value cannot get an alias in the operation. So of the values with
      # one Ruby name, such as created_asc and CREATED_ASC, the one that is spelled like the constant keeps it.
      def enum_constants(values, where)
        names = values.to_h { |value| [value, enum_constant(value, where)] }
        taken = names.filter_map { |value, name| name if value == name }.to_set
        names.map do |value, name|
          const = name
          const += "_" until value == name || taken.add?(const)
          @warnings << "#{where}: #{value} and another value are both #{name}; generated as #{const}" if const != name
          [const, value]
        end
      end

      def unique!(names, where)
        duplicate = names.tally.find { |_, count| count > 1 }&.first
        raise Error, "#{where}: more than one field maps to the Ruby name #{duplicate}" if duplicate
      end

      private

      def warn_rename(where, from, to, reason = "is reserved in Ruby")
        @warnings << "#{where}: #{from} #{reason}; generated as #{to}"
        to
      end
    end
  end
end
