# frozen_string_literal: true

# Generates the operations under operations/ against GitHub's public schema, then type-checks and runs good.rb.
# The 1.6 MB schema is downloaded into tmp/github/ rather than committed.
require "net/http"
require_relative "../typecheck/run"
require "graphql_rbs/codegen"

module RealSchema
  DIR = __dir__
  SCHEMA_URL = "https://docs.github.com/public/fpt/schema.docs.graphql"
  SCHEMA = File.join(Typecheck::ROOT, "tmp/github/schema.docs.graphql")

  module_function

  def run
    download unless File.exist?(SCHEMA)
    config = GraphqlRbs::Codegen::Config.load(File.join(DIR, "graphql_rbs.yml"))
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    output = GraphqlRbs::Codegen.generate(config)
    GraphqlRbs::Codegen::Writer.new(config).write(output)
    puts format("generated %<n>d files in %<s>.2fs", n: output.files.values.sum(&:size),
                                                     s: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started)
    failures = Typecheck.compare("steep", Typecheck.steep(DIR), []) +
               %w[ruby/*.rb rbi/*.rbi].flat_map do |types|
                 Typecheck.compare("sorbet", Typecheck.sorbet(DIR, sorbet_files(types)), [])
               end + run_good
    failures.each { |f| warn f }
    failures
  end

  def download
    FileUtils.mkdir_p(File.dirname(SCHEMA))
    File.write(SCHEMA, Net::HTTP.get_response(URI(SCHEMA_URL)).tap(&:value).body)
  end

  def sorbet_files(types)
    [File.join(Typecheck::ROOT, "rbi/graphql_rbs.rbi"),
     File.join(Typecheck::ROOT, "test/typecheck/support/fake_client.rb"),
     *Dir[File.join(Typecheck::ROOT, "tmp/github", types)], File.join(DIR, "good.rb")]
  end

  def run_good
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(Typecheck::ROOT, "lib"),
                                  "-r", File.join(Typecheck::ROOT, "tmp/github/ruby/index"),
                                  "-r", File.join(Typecheck::ROOT, "test/typecheck/support/fake_client"), "good.rb",
                                  chdir: DIR)
    (status.success? ? [] : ["ruby good.rb failed:\n#{out}"]) +
      Typecheck.decode_samples(File.join(Typecheck::ROOT, "tmp/github"))
  end
end

exit(RealSchema.run.empty? ? 0 : 1) if $PROGRAM_NAME == __FILE__
