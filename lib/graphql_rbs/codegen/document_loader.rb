# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    Source = Data.define(:path, :document)

    module DocumentLoader
      module_function

      def load(root, patterns)
        directory = patterns.find { |pattern| File.directory?(File.expand_path(pattern, root)) }
        raise Error, "documents: #{directory} is a directory; use #{directory.chomp("/")}/**/*.graphql" if directory

        paths = patterns.flat_map { |pattern| Dir.glob(pattern, base: root) }.uniq.sort
        paths = paths.select { |path| File.file?(File.expand_path(path, root)) }
        raise Error, "no .graphql documents match #{patterns.join(", ")}" if paths.empty?

        paths.map do |path|
          text = File.read(File.expand_path(path, root), encoding: "UTF-8")
          Source.new(path:, document: GraphQL.parse(text, filename: path))
        rescue GraphQL::ParseError => e
          raise Error, "#{[path, e.line, e.col].compact.join(":")}: #{e.message}"
        end
      end
    end
  end
end
