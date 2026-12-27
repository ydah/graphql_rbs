# frozen_string_literal: true

require "fileutils"
require "open3"
require "tempfile"

module GraphqlRbs
  module Codegen
    # Writes generated files (or compares them with what is on disk). Files under the output directories that carry
    # the generated-code header but are no longer produced count as stale.
    class Writer
      # A new version of the generator or of the schema can change every file, and nobody reads that many differences.
      MAX_DIFFS = 10

      def initialize(config)
        @config = config
      end

      def write(output)
        planned = plan(output)
        changed = planned.reject { |path, content| File.exist?(path) && File.read(path, encoding: "UTF-8") == content }
        verify_syntax!(changed)
        changed.each do |path, content|
          FileUtils.mkdir_p(File.dirname(path))
          tmp = "#{path}.#{Process.pid}.tmp"
          File.write(tmp, content)
          File.rename(tmp, path)
        end
        stale(planned).each { |path| File.delete(path) }
      end

      # Returns a human-readable report of differences; empty when everything is up to date.
      def check(output)
        planned = plan(output)
        missing, present = planned.partition { |path, _| !File.exist?(path) }
        changed = present.reject { |path, content| File.read(path, encoding: "UTF-8") == content }
        [
          *changed.first(MAX_DIFFS).map { |path, content| diff(path, content) },
          *changed.drop(MAX_DIFFS).map { |path, _| "differs: #{relative(path)}\n" },
          *missing.map { |path, _| "missing: #{relative(path)}\n" },
          *stale(planned).map { |path| "stale: #{relative(path)}\n" }
        ].join
      end

      private

      # A syntax error here is a generator bug; fail before anything is written.
      def verify_syntax!(files)
        files.each do |path, content|
          message = File.extname(path) == ".rbs" ? rbs_error(content) : ruby_error(path, content)
          raise Error, "generated #{relative(path)} is not valid: #{message}" if message
        end
      end

      def ruby_error(path, content)
        Prism.parse(content).errors.first.message if path.end_with?(".rb", ".rbi") && Prism.parse_failure?(content)
      end

      def rbs_error(content)
        RBS::Parser.parse_signature(content)
        nil
      rescue RBS::ParsingError => e
        e.message
      end

      def plan(output)
        dirs = { "ruby" => @config.ruby_out, "rbs" => @config.rbs_out, "rbi" => @config.rbi_out, "persisted" => "",
                 "testing" => "" }
        output.files.flat_map do |kind, files|
          dir = File.expand_path(dirs.fetch(kind), @config.root)
          files.map { |name, content| [File.expand_path(name, dir), content] }
        end.to_h
      end

      def stale(planned)
        dirs = { "rb" => @config.ruby_out, "rbs" => @config.rbs_out, "rbi" => @config.rbi_out }.compact
        dirs.flat_map do |ext, dir|
          Dir[File.join(File.expand_path(dir, @config.root), "*.#{ext}")].select do |path|
            !planned.key?(path) && File.foreach(path).first(4).any? { |l| l.include?(RubyEmitter::HEADER) }
          end
        end.sort
      end

      def diff(path, content)
        Tempfile.create(["graphql_rbs", File.extname(path)]) do |tmp|
          tmp.write(content)
          tmp.flush
          out, = Open3.capture2("diff", "-u", "--label", "#{relative(path)} (on disk)", "--label",
                                "#{relative(path)} (generated)", path, tmp.path)
          out
        end
      rescue Errno::ENOENT
        "differs: #{relative(path)}\n"
      end

      def relative(path) = path.delete_prefix("#{@config.root}/")
    end
  end
end
