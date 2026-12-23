# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  class Object
    #: -> Hash[Symbol, untyped]
    def to_h
      instance_variables.to_h { |iv| [iv.to_s.delete_prefix("@").to_sym, instance_variable_get(iv)] }
    end

    #: (Array[Symbol]? keys) -> Hash[Symbol, untyped]
    def deconstruct_keys(keys)
      return to_h if keys.nil?

      found = {} #: Hash[Symbol, untyped]
      keys.each do |key|
        iv = "@#{key}"
        found[key] = instance_variable_get(iv) if instance_variable_defined?(iv)
      end
      found
    end

    #: (untyped other) -> bool
    def ==(other)
      return false unless other.instance_of?(self.class)

      instance_variables.all? { |iv| instance_variable_get(iv) == other.instance_variable_get(iv) }
    end

    #: (untyped other) -> bool
    def eql?(other) = self == other

    #: -> Integer
    def hash = [self.class, *instance_variables.map { |iv| instance_variable_get(iv) }].hash
  end
end
