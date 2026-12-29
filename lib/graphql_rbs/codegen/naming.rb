# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # Ruby names for GraphQL names (design doc section 7). Collisions with methods every generated object already has,
    # or with constants the generated signatures refer to, get a trailing "_" and a warning.
    class Naming
      # Public methods of Object in a Ruby without gems loaded (identical on 3.3 and 4.1), fixed here so the output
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
      # Private methods of Kernel, which a field may be named after. Sorbet takes an override for one of them, too.
      KERNEL_METHODS = %w[
        abort at_exit autoload binding caller caller_locations catch eval exec exit fail fork format gets
        global_variables lambda load local_variables loop open p pp print printf proc putc puts raise rand readline
        readlines require require_relative select set_trace_func sleep spawn sprintf srand syscall system test throw
        trace_var trap untrace_var warn
      ].to_set.freeze
      # The generated signatures refer to these by their short names, so no generated constant may shadow them.
      SIGNATURE_CONSTANTS = %w[String Integer Float Array Hash Time Date BigDecimal GraphqlRbs].freeze
      RESERVED_CONSTANTS = %w[Data Result Types Fragments].freeze

      TAKEN = "would hide a constant that the generated code uses"

      # The annotation for Sorbet of a reader that implements the one of a fragment.
      def self.override(name) = KERNEL_METHODS.include?(name) ? "override(allow_incompatible: true)" : "override"

      def initialize(config)
        @renames = []
        @signature_constants = (SIGNATURE_CONSTANTS + [config.namespace.split("::").first, *("T" if config.rbi_out)] +
                                config.scalars.values.flat_map { |s| s[:type].scan(/(?<![\w:])[A-Z]\w*/) }).to_set
        @reserved_constants = @signature_constants | RESERVED_CONSTANTS
      end

      # A fragment brings its fields into the class of every operation that uses it, so one name is often taken in many.
      def warnings
        alike = @renames.uniq.group_by { |where, text| [where[/[#.]\w+\z/], text] }.values
        alike.map { |renames| "#{renames[0].join(": ")}#{Codegen.more_places(renames.size - 1)}" }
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

      # Ruby names by value, and by input field.
      def enum_constants(values, where)
        distinct(values.to_h { |value| [value, enum_constant(value, where)] }, where, "value")
      end

      def input_names(keys, where)
        distinct(keys.to_h { |key| [key, method_name(key, "#{where}##{key}")] }, where, "field")
      end

      def unique!(members, where, advice)
        name, clash = members.group_by(&:name).find { |_, all| all[1] }
        raise Error, "#{where}: #{clash.map(&:key).join(" and ")} have the Ruby name #{name}; #{advice}" if name
      end

      private

      # Unlike a selected field, an enum value or an input field cannot get an alias in the operation. So of those with
      # one Ruby name, such as created_asc and CREATED_ASC, the one that is spelled like the Ruby name keeps it.
      def distinct(names, where, kind)
        taken = names.filter_map { |key, name| name if key == name }.to_set
        names.to_h do |key, name|
          found = name
          found += "_" until key == name || taken.add?(found)
          @renames << [where, "#{key} and another #{kind} are both #{name}; generated as #{found}"] if found != name
          [key, found]
        end
      end

      def warn_rename(where, from, to, reason = "is reserved in Ruby")
        @renames << [where, "#{from} #{reason}; generated as #{to}"]
        to
      end
    end
  end
end
