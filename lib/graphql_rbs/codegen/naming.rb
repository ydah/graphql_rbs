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
        yield
      ].freeze
      RESERVED_METHODS = (OBJECT_METHODS + KEYWORDS + %w[to_h deconstruct_keys to_graphql initialize]).to_set.freeze
      RESERVED_CONSTANTS = %w[
        String Integer Float Array Hash Time Date BigDecimal GraphqlRbs Data Result Types Fragments
      ].freeze

      attr_reader :warnings

      def initialize(config)
        @warnings = []
        @reserved_constants = (RESERVED_CONSTANTS + [config.namespace.split("::").first] +
                               config.scalars.values.flat_map { |s| s[:type].scan(/\b[A-Z]\w*/) }).to_set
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
        return name unless KEYWORDS.include?(name) || name == "client"

        warn_rename(where, name, "#{name}_")
      end

      def class_name(key, where, extra_reserved = [])
        name = key.split("_").reject(&:empty?).map { |part| part[0].upcase + part[1..] }.join
        name = "T#{name}" unless name.match?(/\A[A-Z]/)
        return name unless @reserved_constants.include?(name) || extra_reserved.include?(name)

        warn_rename(where, name, "#{name}_")
      end

      def type_name(name) = name[0].upcase + name[1..]

      def enum_constant(value)
        name = value.match?(/\A[A-Z]/) ? value : value.upcase
        name.match?(/\A[A-Z]/) ? name : "V#{name}"
      end

      # Raises when two GraphQL names map to the same Ruby name.
      def unique!(names, where)
        duplicate = names.tally.find { |_, count| count > 1 }&.first
        raise Error, "#{where}: more than one field maps to the Ruby name #{duplicate}" if duplicate
      end

      private

      def warn_rename(where, from, to)
        @warnings << "#{where}: #{from} is reserved in Ruby; generated as #{to}"
        to
      end
    end
  end
end
