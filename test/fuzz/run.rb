# frozen_string_literal: true

# Generates a client for random schemas and operations, and checks it against graphql-ruby:
# - every value of a response comes back from the generated reader and has the type its RBS declares
# - the variables sent are the ones given, and graphql-ruby accepts them
# - Sorbet accepts the code
# SEEDS=1..200 chooses the schemas. A failing one is kept in tmp/fuzz/<seed>.
require "fileutils"
require "json"
require "open3"
require "rbs"
require "rbs/test"
require "stringio"
require "yaml"
require "graphql_rbs"
require "graphql_rbs/codegen"
require_relative "random_operation"

# A scalar that is an array in Ruby.
module PairCoder
  def self.encode(value) = value.join(":")
  def self.decode(raw) = raw.split(":").map { |part| Integer(part) }
end

class FuzzCase
  ROOT = File.expand_path("../..", __dir__)
  TMP = File.join(ROOT, "tmp/fuzz")
  SORBET = File.join(Gem::Specification.find_by_name("sorbet-static").full_gem_path, "libexec", "sorbet")
  class Refused < StandardError; end

  # Sends the operation to graphql-ruby, which resolves every field at random.
  class Client < GraphqlRbs::Client
    attr_reader :sent, :response

    def initialize(schema)
      super()
      @schema = schema
    end

    def post(document, name, variables)
      @sent = JSON.parse(JSON.generate(variables))
      @response = JSON.parse(JSON.generate(@schema.execute(document, operation_name: name, variables: @sent).to_h))
    end
  end

  # The same for every seed, and slow to load.
  def self.environment
    @environment ||= begin
      loader = RBS::EnvironmentLoader.new
      %w[date time bigdecimal uri].each { |library| loader.add(library:) }
      loader.add(path: Pathname(File.join(ROOT, "sig")))
      RBS::Environment.from_loader(loader)
    end
  end

  def initialize(seed)
    @seed = seed
    @operation = RandomOperation.new(Random.new(seed))
    @dir = File.join(TMP, seed.to_s)
    @namespace = "Fuzz#{seed}"
  end

  def run
    generate
    require File.join(@dir, "ruby/index")
    @types = type_checker
    client = Client.new(@operation.executable_schema)
    8.times { check(client) }
  end

  # The namespaces differ, so that Sorbet can check all the clients at once. Returns the seeds of those it refuses.
  def self.refused_by_sorbet(seeds)
    files = File.join(TMP, "files.txt")
    coder = File.join(TMP, "pair_coder.rb")
    File.write(coder, <<~RUBY)
      # typed: true
      module PairCoder
        def self.encode(value) = value
        def self.decode(raw) = raw
      end
    RUBY
    clients = seeds.flat_map { |seed| Dir["#{TMP}/#{seed}/ruby/*.rb"] }
    File.write(files, [coder, File.join(ROOT, "rbi/graphql_rbs.rbi"), *clients].join("\n"))
    options = %w[--parser=prism --enable-experimental-rbs-comments --no-config]
    out, status = Open3.capture2e(SORBET, *options, "@#{files}")
    return [] if status.success?

    puts out
    refused = out.scan(%r{^\S*fuzz/(\d+)/\S+: }).flatten.map { |seed| Integer(seed) }.uniq
    refused.empty? ? seeds : refused
  end

  private

  def check(client)
    arguments, expected = @operation.arguments(Object.const_get(@namespace))
    result = Object.const_get(@namespace)::Op.execute(client, **arguments)
    raise "sent #{client.sent}, not #{expected}" unless client.sent == expected
    raise "graphql-ruby refused #{client.sent}: #{client.response["errors"]}" if client.response.key?("errors")

    compare(result.data!, client.response["data"], "data")
  end

  def generate
    FileUtils.rm_rf(@dir)
    FileUtils.mkdir_p(@dir)
    File.write(File.join(@dir, "schema.graphql"), @operation.schema)
    File.write(File.join(@dir, "op.graphql"), @operation.document)
    File.write(File.join(@dir, "graphql_rbs.yml"), config.to_yaml)
    err = StringIO.new
    status = GraphqlRbs::Codegen::CLI.new(out: StringIO.new, err:).run(["generate", "-c", "#{@dir}/graphql_rbs.yml"])
    raise Refused, err.string unless status.zero?
  end

  def config
    { "schema" => "schema.graphql", "documents" => ["op.graphql"], "namespace" => @namespace,
      "output" => { "ruby" => "ruby", "rbs" => "rbs" },
      "scalars" => { "Pair" => { "coder" => "PairCoder", "type" => "Array[Integer]" },
                     "JSON" => { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => "untyped" } } }
  end

  def compare(value, json, path)
    return if value == json # a JSON scalar passes through as it is

    case json
    when Hash then compare_object(value, json, path)
    when Array then compare_list(value, json, path)
    else
      raw = value.is_a?(GraphqlRbs::Enum) ? value.value : value
      raw = PairCoder.encode(raw) if json.is_a?(String) && raw.is_a?(Array)
      raise "#{path} is #{value.inspect}, not #{json.inspect}" unless raw == json
    end
  end

  def compare_list(list, json, path)
    same = list.is_a?(Array) && list.size == json.size
    raise "#{path} is #{list.inspect}, not a list of #{json.size}" unless same

    json.each_with_index { |item, i| compare(list[i], item, "#{path}[#{i}]") }
  end

  def compare_object(object, json, path)
    raise "#{path} is #{object.inspect}, not an object" unless object.is_a?(GraphqlRbs::Object)

    readers = json.keys.to_h { |key| [RandomOperation.reader(key), key] }
    object.to_h.each_key do |name|
      value = object.public_send(name)
      check_type(object.class, name, value, path)
      next compare(value, json[readers.delete(name.to_s)], "#{path}.#{name}") if readers.key?(name.to_s)

      raise "#{path}.#{name} is #{value.inspect}, but the response has no such key" unless value.nil?
    end
    missing = readers.values - ["__typename"] # the generator adds it to some selections, for itself
    raise "#{path} has no reader for #{missing}" if missing.any?
  end

  def check_type(klass, reader, value, path)
    @definitions ||= Hash.new { |h, k| h[k] = @types.builder.build_instance(RBS::TypeName.parse("::#{k.name}")) }
    type = @definitions[klass].methods.fetch(reader.to_sym).method_types.first.type.return_type
    raise "#{path}.#{reader} is #{value.inspect}, not #{type}" unless @types.value(value, type)
  end

  def type_checker
    loader = RBS::EnvironmentLoader.new(core_root: nil)
    loader.add(path: Pathname(File.join(@dir, "rbs")))
    env = self.class.environment.dup
    loader.load(env:)
    builder = RBS::DefinitionBuilder.new(env: env.resolve_type_names)
    RBS::Test::TypeCheck.new(self_class: Object, builder:, sample_size: nil, unchecked_classes: [],
                             instance_class: Object, class_class: Class)
  end
end

first, last = ENV.fetch("SEEDS", "1..200").split("..").map { |seed| Integer(seed) }
counts = Hash.new(0)
passed = []
(first..(last || first)).each do |seed|
  FuzzCase.new(seed).run
  passed << seed
rescue FuzzCase::Refused => e
  # The generator may refuse an operation only for these reasons.
  raise "seed #{seed}: #{e.message}" unless e.message.match?(/conflict|is under @include or @skip/)

  counts[:refused] += 1
rescue StandardError, ScriptError => e
  counts[:failed] += 1
  puts "seed #{seed}: #{e.class}: #{e.message.lines.first}"
end
refused = FuzzCase.refused_by_sorbet(passed)
counts[:failed] += refused.size
counts[:passed] = passed.size - refused.size
(passed - refused).each { |seed| FileUtils.rm_rf(File.join(FuzzCase::TMP, seed.to_s)) }
puts "#{counts[:passed]} passed, #{counts[:refused]} refused, #{counts[:failed]} failed"
exit 1 if counts[:failed].positive? || counts[:passed].zero?
