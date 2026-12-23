# frozen_string_literal: true

require "fileutils"
require "open3"
require "tempfile"

module GraphqlRbs
  module Codegen
    # Writes generated files (or compares them with what is on disk). Files under the output directories that carry
    # the generated-code header but are no longer produced count as stale.
    class Writer
      def initialize(config)
        @config = config
      end

      def write(output)
        planned = plan(output)
        planned.each do |path, content|
          next if File.exist?(path) && File.read(path, encoding: "UTF-8") == content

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
        changed = planned.filter_map do |path, content|
          current = File.exist?(path) ? File.read(path, encoding: "UTF-8") : nil
          next if current == content

          current ? diff(path, content) : "missing: #{relative(path)}\n"
        end
        changed.join + stale(planned).map { |path| "stale: #{relative(path)}\n" }.join
      end

      private

      def plan(output)
        dirs = { "ruby" => @config.ruby_out, "rbs" => @config.rbs_out, "rbi" => @config.rbi_out, "persisted" => "",
                 "testing" => "" }
        output.files.flat_map do |kind, files|
          files.map { |name, content| [File.join(*[@config.root, dirs.fetch(kind), name].reject(&:empty?)), content] }
        end.to_h
      end

      def stale(planned)
        dirs = { "rb" => @config.ruby_out, "rbs" => @config.rbs_out, "rbi" => @config.rbi_out }.compact
        dirs.flat_map do |ext, dir|
          Dir[File.join(@config.root, dir, "*.#{ext}")].select do |path|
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
