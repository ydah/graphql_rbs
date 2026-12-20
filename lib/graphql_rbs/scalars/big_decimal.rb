# typed: strict
# frozen_string_literal: true

require "bigdecimal"

module GraphqlRbs
  module Scalars
    class BigDecimal
      #: (String | Numeric value) -> ::BigDecimal
      def self.decode(value) = Kernel.BigDecimal(value.to_s)

      #: (::BigDecimal value) -> String
      def self.encode(value) = value.to_s("F")
    end
  end
end
