# frozen_string_literal: true

# For each case under cases/: the generator must reproduce expected/, Steep and Sorbet must accept the generated code
# and good.rb (Sorbet once with the RBS comments and once with the RBI files), bad.rb must report exactly
# expected_errors.yml (an entry may name one checker only, as Sorbet reports some mistakes once per union component),
# good.rb must run, and the sample data must decode. The runtime is type-checked too.
require "open3"
require "yaml"

module Typecheck
  ROOT = File.expand_path("../..", __dir__)
  CASES = File.join(__dir__, "cases")
  SORBET = File.join(Gem::Specification.find_by_name("sorbet-static").full_gem_path, "libexec", "sorbet")
  SORBET_FLAGS = %w[--parser=prism --enable-experimental-rbs-comments --no-config].freeze
  Diagnostic = Data.define(:file, :line, :message)

  module_function

  def run(names)
    names = Dir.children(CASES).sort if names.empty?
    checks = { "runtime" => method(:check_runtime) }
    names.each { |name| checks[name] = -> { check_case(File.join(CASES, name)) } }
    failures = checks.map { |name, check| Thread.new { check.call.map { |f| "#{name}: #{f}" } } }.flat_map(&:value)
    failures.each { |f| warn f }
    puts "#{names.size} cases, #{failures.size} failures"
    failures
  end

  def check_runtime
    files = Dir[File.join(ROOT, "lib/graphql_rbs{,/**/*}.rb")].grep_v(/codegen/) +
            [File.join(__dir__, "support/optional_gems.rbi")]
    compare("steep", steep(ROOT), []) + compare("sorbet", sorbet(ROOT, files), [])
  end

  def check_case(dir)
    expected = YAML.load_file(File.join(dir, "expected_errors.yml"))
    files = [File.join(ROOT, "rbi/graphql_rbs.rbi"), File.join(__dir__, "support/fake_client.rb"),
             File.join(dir, "good.rb"), File.join(dir, "bad.rb")]
    generated(dir) + compare("steep", steep(dir), expected) +
      %w[ruby/*.rb rbi/*.rbi].flat_map do |types|
        failures = compare("sorbet", sorbet(dir, Dir[File.join(dir, "expected", types)] + files), expected)
        failures.map { |f| "with #{types}: #{f}" }
      end + run_good(dir)
  end

  def generated(dir)
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(ROOT, "lib"), File.join(ROOT, "exe/graphql-rbs"),
                                  "check", chdir: dir)
    status.success? ? [] : ["graphql-rbs check failed:\n#{out}"]
  end

  def run_good(dir)
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(ROOT, "lib"), "-r", "./expected/ruby/index",
                                  "-r", File.join(__dir__, "support/fake_client"), "good.rb", chdir: dir)
    (status.success? ? [] : ["ruby good.rb failed:\n#{out}"]) + decode_samples(File.join(dir, "expected"))
  end

  def decode_samples(dir)
    out, status = Open3.capture2e(RbConfig.ruby, "-I", File.join(ROOT, "lib"), "-r", File.join(dir, "ruby/index"),
                                  "-r", File.join(dir, "testing"), File.join(__dir__, "support/decode_samples.rb"))
    status.success? ? [] : ["decoding the sample data failed:\n#{out}"]
  end

  def steep(dir)
    out = capture(%w[bundle exec steep check], dir)
    found = out.scan(/^(\S+):(\d+):\d+: \[\w+\] (.*)$/).map { |f, l, m| Diagnostic.new(f, l.to_i, m) }
    total = out[/Detected (\d+) problems?/, 1]&.to_i || (out.include?("No type error detected") ? 0 : nil)
    verify_total("steep", out, found, total)
  end

  def sorbet(dir, files)
    out = capture([SORBET, *SORBET_FLAGS, *files], dir)
    found = out.scan(/^(\S+):(\d+): (.*?)(?: https:\S+)?$/).map do |f, l, m|
      Diagnostic.new(f.delete_prefix("#{dir}/"), l.to_i, m)
    end
    total = out[/^Errors: (\d+)/, 1]&.to_i || (out.include?("No errors!") ? 0 : nil)
    verify_total("sorbet", out, found, total)
  end

  def verify_total(checker, out, found, total)
    return found if total == found.size

    [Diagnostic.new("(#{checker})", 0, "parsed #{found.size} diagnostics, summary says #{total.inspect}:\n#{out}")]
  end

  def capture(cmd, dir)
    out, = Open3.capture2e(*cmd, chdir: dir)
    out
  end

  def compare(checker, actual, expected)
    bad, stray = actual.partition { |d| d.file == "bad.rb" }
    missing = expected.select { |e| e.key?(checker) }.reject do |e|
      hit = bad.index { |d| d.line == e.fetch("line") && d.message.include?(e.fetch(checker)) }
      bad = bad.reject.with_index { |_, i| i == hit } if hit
      hit
    end
    report(checker, stray, missing, bad)
  end

  def report(checker, stray, missing, unexpected)
    stray.map { |d| "#{checker} #{d.file}:#{d.line}: #{d.message}" } +
      missing.map { |e| "#{checker} missing bad.rb:#{e["line"]}: #{e[checker]}" } +
      unexpected.map { |d| "#{checker} unexpected bad.rb:#{d.line}: #{d.message}" }
  end
end

exit(Typecheck.run(ARGV).empty? ? 0 : 1) if $PROGRAM_NAME == __FILE__
