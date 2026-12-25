# frozen_string_literal: true

require "digest"
require "graphql"
require "json"
require "prism"
require "rbs"
require "graphql_rbs"
require_relative "codegen/config"
require_relative "codegen/schema_loader"
require_relative "codegen/document_loader"
require_relative "codegen/validator"
require_relative "codegen/deprecations"
require_relative "codegen/transformer"
require_relative "codegen/naming"
require_relative "codegen/ir"
require_relative "codegen/ruby_emitter"
require_relative "codegen/rbs_emitter"
require_relative "codegen/rbi_emitter"
require_relative "codegen/testing_emitter"
require_relative "codegen/writer"
require_relative "codegen/cli"

module GraphqlRbs
  module Codegen
    class Error < StandardError; end

    Output = Data.define(:files, :warnings)

    # Returns every generated file as { "ruby" => { "name.rb" => source }, "rbs" => { "name.rbs" => source } }, plus
    # { "rbi" => { "name.rbi" => source } } { "persisted" => { path => json } } and
    # { "testing" => { path => source } } when the config asks for them.
    def self.generate(config)
      schema = SchemaLoader.load(File.expand_path(config.schema, config.root))
      sources = DocumentLoader.load(config.root, config.documents)
      document = GraphQL::Language::Nodes::Document.new(definitions: sources.flat_map { |s| s.document.definitions })
      Validator.validate!(schema, document, config)
      naming = Naming.new(config)
      program = IR.build(schema, document, Transformer.new(schema).call(document), config, naming)
      warnings = unknown_scalars(schema, config) + Deprecations.warnings(schema, document) + naming.warnings
      Output.new(files: emit(program, config), warnings: warnings)
    end

    def self.unknown_scalars(schema, config)
      names = config.scalars.keys.reject { |name| schema.get_type(name)&.kind&.scalar? }
      names.map { |name| "scalars.#{name} in the config is not a scalar of the schema" }
    end

    def self.emit(program, config)
      files = { "ruby" => RubyEmitter.new(config).emit(program), "rbs" => RbsEmitter.new(config).emit(program) }
      verify_syntax!(files)
      files["rbi"] = RbiEmitter.new(config).emit(program) if config.rbi_out
      files["persisted"] = { config.persisted_documents => persisted(program) } if config.persisted_documents
      files["testing"] = { config.testing => TestingEmitter.new(config).emit(program) } if config.testing
      files
    end

    # Maps the SHA-256 of each operation's DOCUMENT to the document, in the shape servers import.
    def self.persisted(program)
      documents = program.operations.map(&:document)
      "#{JSON.pretty_generate(documents.to_h { |d| [Digest::SHA256.hexdigest(d), d] })}\n"
    end

    # A syntax error here is a generator bug; fail before anything is written.
    def self.verify_syntax!(files)
      files["ruby"].each do |name, source|
        result = Prism.parse(source)
        raise Error, "generated #{name} is not valid Ruby: #{result.errors.first.message}" if result.failure?
      end
      files["rbs"].each do |name, source|
        RBS::Parser.parse_signature(source)
      rescue RBS::ParsingError => e
        raise Error, "generated #{name} is not valid RBS: #{e.message}"
      end
    end
  end
end
