# frozen_string_literal: true

require "digest"
require "graphql"
require "json"
require "prism"
require "rbs"
require "graphql_rbs"
require_relative "codegen/config"
require_relative "codegen/parser"
require_relative "codegen/defaulted_deprecations"
require_relative "codegen/schema_loader"
require_relative "codegen/document_loader"
require_relative "codegen/validator"
require_relative "codegen/deprecations"
require_relative "codegen/transformer"
require_relative "codegen/naming"
require_relative "codegen/schema_types"
require_relative "codegen/ir"
require_relative "codegen/layout"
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
    def self.generate(config, schema = SchemaLoader.load(config.schema_path))
      sources = DocumentLoader.load(config.root, config.documents)
      document = GraphQL::Language::Nodes::Document.new(definitions: sources.flat_map { |s| s.document.definitions })
      unknown = unknown_scalars(schema, config)
      config = config.with(scalars: scalars_by_name(schema, config.scalars))
      unused = Validator.validate!(schema, document, config)
      naming = Naming.new(config)
      program = IR.build(schema, document, Transformer.new(schema).call(document), config, naming)
      warnings = unused + unknown + Deprecations.warnings(schema, document) + naming.warnings
      Output.new(files: emit(program, config), warnings: warnings)
    rescue GraphQL::Schema::DuplicateNamesError => e # which graphql-ruby finds only when it needs the definition
      raise Error, "#{config.schema}: #{e.duplicated_name} is defined twice"
    end

    def self.more_places(count)
      " (used in #{count} more place#{"s" if count > 1})" if count.positive?
    end

    def self.unknown_scalars(schema, config)
      patterns, names = config.scalars.keys.partition { |name| name.include?("*") }
      custom = custom_scalars(schema)
      patterns.reject { |pattern| custom.any? { |name| File.fnmatch?(pattern, name) } }
              .map { |pattern| "scalars.#{pattern} in the config matches no custom scalar of the schema" } +
        names.reject { |name| schema.get_type(name)&.kind&.scalar? }
             .map { |name| "scalars.#{name} in the config is not a scalar of the schema" }
    end

    # Gives each scalar that a pattern such as "*ID" matches the settings of the first such pattern.
    def self.scalars_by_name(schema, scalars)
      patterns = scalars.select { |name, _| name.include?("*") }
      matched = custom_scalars(schema).to_h do |name|
        [name, patterns.find { |pattern, _| File.fnmatch?(pattern, name) }&.last]
      end
      matched.compact.merge(scalars)
    end

    def self.custom_scalars(schema)
      schema.types.each_value.select { |type| type.kind.scalar? }.map(&:graphql_name) - Validator::BUILTIN_SCALARS
    end

    def self.emit(program, config)
      files = { "ruby" => RubyEmitter.new(config).emit(program), "rbs" => RbsEmitter.new(config).emit(program) }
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
  end
end
