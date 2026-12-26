# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    # What the emitters build files from: arrays of lines, in which an array stands for indented lines. Nothing is
    # copied until the file is written, however deep the lines are nested.
    module Layout
      private

      def indent(lines) = [lines]

      # Indents the blocks, with an empty line between them.
      def body(blocks) = indent(blocks.each_with_index.flat_map { |b, i| i.zero? ? b : ["", *b] })

      # Puts the lines into the config's namespace.
      def nest(lines)
        @config.namespace.split("::").reverse.reduce(lines) { |inner, name| ["module #{name}", *indent(inner), "end"] }
      end

      def text(lines) = write(lines, "", []).join("\n")

      def write(lines, margin, written)
        lines.each do |line|
          next write(line, "#{margin}  ", written) if line.is_a?(Array)

          written << (line.empty? ? line : "#{margin}#{line}")
        end
        written
      end
    end
  end
end
