# typed: strict
# frozen_string_literal: true

require "date"

module GraphqlRbs
  module Scalars
    class ISO8601Date
      #: (String value) -> Date
      def self.decode(value) = Date.iso8601(value)

      #: (Date value) -> String
      def self.encode(value) = value.iso8601
    end
  end
end
