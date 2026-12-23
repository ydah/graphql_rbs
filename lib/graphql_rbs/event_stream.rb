# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Reads Server-Sent Events from chunks that may end anywhere, even inside a character.
  class EventStream
    #: -> void
    def initialize
      @buffer = "".b #: String
      @event = nil #: String?
      @data = [] #: Array[String]
    end

    # Yields the type and data of every event that the chunk completes. Unlike a browser it also yields an event that
    # has a type and no data, because some servers send "complete" that way.
    #: (String chunk) { (String, String) -> void } -> void
    def feed(chunk, &block)
      # Only the new chunk is searched, so that the time for a large event grows with its size and not its square.
      *lines, rest = chunk.b.split("\n", -1)
      @buffer << (lines.first || rest.to_s)
      return if lines.empty?

      lines[0] = @buffer
      @buffer = +rest.to_s
      lines.each do |line|
        line = line.delete_suffix("\r").force_encoding(Encoding::UTF_8)
        next field(line) unless line.empty?

        event = @event || ("message" unless @data.empty?)
        data = @data.join("\n")
        @event = nil
        @data = []
        block.call(event, data) if event
      end
    end

    private

    # Comments, which start with a colon, and the id and retry fields are of no use here.
    #: (String line) -> void
    def field(line)
      name, value = line.split(":", 2)
      value = value.to_s.delete_prefix(" ")
      case name
      when "event" then @event = value
      when "data" then @data << value
      end
    end
  end
end
