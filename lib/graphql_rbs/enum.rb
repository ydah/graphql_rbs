# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Base class of generated enums. Known values are constants; values the server added
  # after generation decode to an instance with unknown? == true.
  class Enum
    #: String
    attr_reader :value

    #: (String value, ?unknown: bool) -> void
    def initialize(value, unknown: false)
      @value = value
      @unknown = unknown
      freeze
    end

    #: -> bool
    def unknown? = @unknown

    #: -> String
    def to_s = @value

    #: -> String
    def to_graphql = @value

    #: -> String
    def inspect = "#<#{self.class.name} #{@value}#{" (unknown)" if @unknown}>"

    #: (untyped other) -> bool
    def ==(other)
      return false unless other.instance_of?(self.class)

      other.value == @value
    end

    #: (untyped other) -> bool
    def eql?(other) = self == other

    #: -> Integer
    def hash = [self.class, @value].hash
  end
end
