# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Reads Server-Sent Events from chunks that may end anywhere, even inside a character.
  class EventStream
    #: -> void
    def initialize
      @buffer = "".b #: String
      @first_line = true #: bool
      @after_cr = false #: bool
      @event = nil #: String?
      @data = [] #: Array[String]
    end

    # Yields the type and data of every event that the chunk completes. Unlike a browser it also yields an event that
    # has a type and no data, because some servers send "complete" that way.
    #: (String chunk) { (String, String) -> void } -> void
    def feed(chunk, &block)
      # Only the new chunk is searched, so that the time for a large event grows with its size and not its square.
      *lines, rest = with_lf(chunk.b).split("\n", -1)
      @buffer << (lines.first || rest.to_s)
      return if lines.empty?

      lines[0] = @buffer
      @buffer = +rest.to_s
      lines.each { |line| end_line(line.force_encoding(Encoding::UTF_8), &block) }
    end

    private

    # A line may end with CRLF, LF or CR. The LF of a CRLF can come with the next chunk.
    #: (String chunk) -> String
    def with_lf(chunk)
      chunk = chunk.delete_prefix("\n") if @after_cr
      @after_cr = chunk.end_with?("\r")
      chunk.include?("\r") ? chunk.gsub(/\r\n?/n, "\n") : chunk
    end

    #: (String line) { (String, String) -> void } -> void
    def end_line(line, &block)
      line = line.delete_prefix("\uFEFF") if @first_line
      @first_line = false
      return field(line) unless line.empty?

      event = @event || ("message" unless @data.empty?)
      data = @data.join("\n")
      @event = nil
      @data = []
      block.call(event, data) if event
    end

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
