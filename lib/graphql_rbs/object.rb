# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Base class of generated result and input classes: frozen value objects.
  class Object
    #: -> Hash[Symbol, untyped]
    def to_h
      instance_variables.to_h { |iv| [iv.to_s.delete_prefix("@").to_sym, instance_variable_get(iv)] }
    end

    #: (Array[Symbol]? _keys) -> Hash[Symbol, untyped]
    def deconstruct_keys(_keys) = to_h

    #: (untyped other) -> bool
    def ==(other)
      return false unless other.instance_of?(self.class)

      other.to_h == to_h
    end

    #: (untyped other) -> bool
    def eql?(other) = self == other

    #: -> Integer
    def hash = [self.class, to_h].hash
  end
end
