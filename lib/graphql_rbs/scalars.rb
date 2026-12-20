# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Coders for custom scalars. Each coder requires the library it needs, so only the ones in use load
  # (bigdecimal is a bundled gem since Ruby 3.4 and must not load unless asked for).
  module Scalars
    autoload :ISO8601Time, "graphql_rbs/scalars/iso8601_time"
    autoload :ISO8601Date, "graphql_rbs/scalars/iso8601_date"
    autoload :BigDecimal, "graphql_rbs/scalars/big_decimal"
    autoload :Passthrough, "graphql_rbs/scalars/passthrough"
  end
end
