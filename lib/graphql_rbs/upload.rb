# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # A file to send as a variable or input field. A client reads io once, from its current position, so build another
  # Upload to send the file again.
  class Upload
    #: untyped
    attr_reader :io

    #: String
    attr_reader :filename

    #: String
    attr_reader :content_type

    #: (untyped io, ?filename: String, ?content_type: String) -> void
    def initialize(io, filename: File.basename(io.path), content_type: "application/octet-stream")
      raise ArgumentError, "content_type cannot include a line break" if content_type.match?(/[\r\n]/)

      @io = io
      @filename = filename
      @content_type = content_type
    end

    # Without this, a client that sends JSON would send the object's inspect string in place of the file.
    #: (*untyped) -> String
    def to_json(*)
      raise ArgumentError, "this client cannot send the file #{filename}; GraphqlRbs::HTTP and GraphqlRbs::Faraday can"
    end
  end
end
