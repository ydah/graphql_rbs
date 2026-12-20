# typed: strict
# frozen_string_literal: true

require "time"

module GraphqlRbs
  module Scalars
    class ISO8601Time
      #: (String value) -> Time
      def self.decode(value) = Time.iso8601(value)

      #: (Time value) -> String
      def self.encode(value) = value.iso8601
    end
  end
end
