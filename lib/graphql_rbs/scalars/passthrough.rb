# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  module Scalars
    class Passthrough
      #: (untyped value) -> untyped
      def self.decode(value) = value

      #: (untyped value) -> untyped
      def self.encode(value) = value
    end
  end
end
