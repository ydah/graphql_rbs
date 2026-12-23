# frozen_string_literal: true

require "optparse"

module GraphqlRbs
  module Codegen
    class CLI
      USAGE = <<~TEXT
        Usage:
          graphql-rbs generate [-c graphql_rbs.yml]
          graphql-rbs check [-c graphql_rbs.yml]
          graphql-rbs schema fetch URL [-o schema.json] [-c graphql_rbs.yml] [-H "Name: value"]...
      TEXT

      def initialize(out: $stdout, err: $stderr)
        @out = out
        @err = err
      end

      # Returns the process exit status.
      def run(argv)
        args = argv.dup
        options = { config: "graphql_rbs.yml", headers: {} }
        parser(options).parse!(args)
        case args
        in ["generate"] then generate(options)
        in ["check"] then check(options)
        in ["schema", "fetch", url] then fetch(url, options)
        else
          @err.puts USAGE
          1
        end
      rescue Error, OptionParser::ParseError => e
        @err.puts "graphql-rbs: #{e.message}"
        1
      end

      private

      def parser(options)
        OptionParser.new do |o|
          o.on("-c", "--config PATH") { |v| options[:config] = v }
          o.on("-o", "--output PATH") { |v| options[:output] = v }
          o.on("-H", "--header HEADER") do |v|
            name, value = v.split(":", 2)
            options[:headers] = options[:headers].merge(name.strip => value.to_s.strip)
          end
        end
      end

      def load(options)
        config = Config.load(options[:config])
        output = Codegen.generate(config)
        output.warnings.each { |w| @err.puts "warning: #{w}" }
        [config, output]
      end

      def generate(options)
        config, output = load(options)
        Writer.new(config).write(output)
        0
      end

      def check(options)
        config, output = load(options)
        report = Writer.new(config).check(output)
        return 0 if report.empty?

        @out.puts report
        @err.puts "graphql-rbs: generated files are out of date; run graphql-rbs generate"
        1
      end

      def fetch(url, options)
        path = options[:output] || configured_schema(options[:config])
        File.write(path, SchemaLoader.fetch(url, options[:headers]))
        0
      end

      def configured_schema(config_path)
        raise Error, "schema fetch needs -o PATH or a config file" unless File.exist?(config_path)

        config = Config.load(config_path)
        return File.join(config.root, config.schema) if config.schema.end_with?(".json")

        raise Error, "schema fetch writes JSON, but #{config_path} names #{config.schema}; pass -o PATH"
      end
    end
  end
end
