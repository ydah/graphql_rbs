# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # A file to send as a variable or input field.
  class Upload
    #: untyped
    attr_reader :io

    #: String
    attr_reader :filename

    #: String
    attr_reader :content_type

    #: (untyped io, ?filename: String?, ?content_type: String) -> void
    def initialize(io, filename: nil, content_type: "application/octet-stream")
      raise ArgumentError, "content_type cannot include a line break" if content_type.match?(/[\r\n]/)

      path = io.path if filename.nil? && io.respond_to?(:path)
      raise ArgumentError, "give filename:, because the #{io.class} has no path" unless filename || path

      @io = io
      @filename = filename || File.basename(path) #: String
      @content_type = content_type
    end

    # Clients call it before they read io. What was read before, for example by an earlier request, would be missing.
    # An IO that cannot be read fails here, and not as an error of the connection.
    #: -> void
    def rewind
      return unless @io.respond_to?(:rewind)

      @io.rewind
      @io.read(1)
      @io.rewind
    rescue Errno::ESPIPE # a pipe, which can be read only once
      nil
    end

    # Without this, a client that sends JSON would send the object's inspect string in place of the file.
    #: (*untyped) -> String
    def to_json(*)
      raise ArgumentError, "this client cannot send the file #{filename}; GraphqlRbs::HTTP and GraphqlRbs::Faraday can"
    end
  end
end
