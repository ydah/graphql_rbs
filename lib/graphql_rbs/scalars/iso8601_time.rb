# typed: strict
# frozen_string_literal: true

require "time"

module GraphqlRbs
  module Scalars
    class ISO8601Time
      # Time.new parses a plain UTC time to the same Time, without the 13 objects that Time.iso8601 creates on the way.
      # It would keep a 60th second or a June 31 as it is, and lose the zone's name for an offset.
      #: (String value) -> Time
      def self.decode(value)
        plain = value.match?(/\A\d{4}-\d\d-(?:[01]\d|2[0-8])T\d\d:\d\d:[0-5]\d(?:\.\d{1,9})?Z\z/)
        return Time.iso8601(value) unless plain

        text = value #: untyped
        Time.new(text) # Sorbet only knows it with numbers
      end

      # With the fraction of a second if there is one, in milli-, micro- or nanoseconds.
      #: (Time value) -> String
      def self.encode(value)
        nsec = value.nsec
        value.iso8601([0, 3, 6].find { |digits| (nsec % (10**(9 - digits))).zero? } || 9)
      end
    end
  end
end
