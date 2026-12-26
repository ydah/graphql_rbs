# frozen_string_literal: true

require "optparse"

module GraphqlRbs
  module Codegen
    class CLI
      USAGE = <<~TEXT
        Usage:
          graphql-rbs generate [-c graphql_rbs.yml] [--watch]
          graphql-rbs check [-c graphql_rbs.yml]
          graphql-rbs schema fetch URL [-o schema.graphql] [-c graphql_rbs.yml] [-H "Name: value"]...
      TEXT

      WATCH_INTERVAL = 0.3 # seconds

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
        in ["generate"] then options[:watch] ? watch(options[:config]) : generate(options)
        in ["check"] unless options[:watch] then check(options)
        in ["schema", "fetch", url] then fetch(url, options)
        else
          @err.puts USAGE
          1
        end
      rescue Error, OptionParser::ParseError, SystemCallError => e
        @err.puts "graphql-rbs: #{e.message}"
        1
      end

      private

      def parser(options)
        OptionParser.new(USAGE) do |o|
          o.version = VERSION
          o.on("-c", "--config PATH", "The config file, graphql_rbs.yml by default") { |v| options[:config] = v }
          o.on("-w", "--watch", "Generate again whenever an input changes") { options[:watch] = true }
          o.on("-o", "--output PATH", "The schema file, by default that of the config") { |v| options[:output] = v }
          o.on("-H", "--header HEADER", "A header of the request for the schema") do |v|
            name, value = v.split(":", 2)
            raise OptionParser::InvalidArgument, "expected \"Name: value\"" unless value

            options[:headers] = options[:headers].merge(name.strip => value.strip)
          end
        end
      end

      def load(options)
        config = Config.load(options[:config])
        output = Codegen.generate(config)
        warn_about(output)
        [config, output]
      end

      def warn_about(output) = output.warnings.each { |w| @err.puts "warning: #{w}" }

      def generate(options)
        config, output = load(options)
        Writer.new(config).write(output)
        0
      end

      # Loading the schema takes most of the time, so it is kept until its file or the config changes.
      def watch(config_path)
        before = schema = nil
        loop do
          inputs = inputs(config_path)
          if inputs != before
            schema = nil if inputs.first(2) != before&.first(2)
            before = inputs
            schema = regenerate(config_path, schema)
          end
          sleep WATCH_INTERVAL
        end
      rescue Interrupt
        0
      end

      # [[path, time of the last change, size], ...], first of the config and of the schema.
      def inputs(config_path)
        paths = [config_path]
        begin
          config = Config.load(config_path)
          documents = config.documents.flat_map { |pattern| Dir.glob(pattern, base: config.root) }.sort
          paths += [config.schema_path, *documents.map { |path| File.join(config.root, path) }]
        rescue Error
          nil # which #regenerate reports
        end
        paths.map do |path|
          stat = File.stat(path)
          [path, stat.mtime, stat.size]
        rescue SystemCallError
          [path]
        end
      end

      # Returns the schema for the next time.
      def regenerate(config_path, schema)
        config = Config.load(config_path)
        schema ||= SchemaLoader.load(config.schema_path)
        output = Codegen.generate(config, schema)
        warn_about(output)
        Writer.new(config).write(output)
        @out.puts "graphql-rbs: generated at #{Time.now.strftime("%T")}"
        schema
      rescue Error, SystemCallError => e
        @err.puts "graphql-rbs: #{e.message}"
        schema
      ensure
        [@out, @err].each(&:flush)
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
        schema = SchemaLoader.fetch(url, options[:headers], path)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, schema)
        0
      end

      def configured_schema(config_path)
        raise Error, "schema fetch needs -o PATH or a config file" unless File.exist?(config_path)

        Config.load(config_path).schema_path
      end
    end
  end
end
