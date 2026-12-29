# frozen_string_literal: true

require "graphql_rbs/codegen"
require "graphql_rbs/testing"
require "json"
require "open3"
require "rake"
require "securerandom"
require "socket"
require "stringio"
require "tmpdir"
require "zeitwerk"

RSpec.describe GraphqlRbs::Codegen do
  schema = <<~GRAPHQL
    scalar DateTime
    interface Node { id: ID! }
    type User implements Node { id: ID! name: String! fooBar: String foo_bar: String hash: String at: DateTime }
    type Query { user(id: ID!): User node(id: ID!): Node }
    type Subscription { tick: Int }
  GRAPHQL
  query = "query UserQuery($id: ID!) { user(id: $id) { id name hash } node(id: $id) { id } }\n"

  def project(dir, operations, schema_text, config = {})
    File.write(File.join(dir, "schema.graphql"), schema_text)
    FileUtils.mkdir_p(File.join(dir, "ops/admin"))
    operations.each { |name, text| File.write(File.join(dir, "ops", name), text) }
    base = { "schema" => "schema.graphql", "documents" => ["ops/*.graphql"], "namespace" => "Api",
             "output" => { "ruby" => "gen", "rbs" => "sig/gen" } }
    File.write(File.join(dir, "graphql_rbs.yml"), base.merge(config).to_yaml)
    File.join(dir, "graphql_rbs.yml")
  end

  def cli(*args)
    out = StringIO.new
    err = StringIO.new
    status = GraphqlRbs::Codegen::CLI.new(out:, err:).run(args)
    [status, out.string, err.string]
  end

  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  let(:config) { project(@dir, { "user.graphql" => query }, schema) }

  it "shows its commands and its version" do
    run = ->(flag) { IO.popen([RbConfig.ruby, "-W0", "-Ilib", "exe/graphql-rbs", flag], &:read) }
    expect(run.call("--help")).to include("graphql-rbs generate", "graphql-rbs schema fetch URL", "--header")
    expect(run.call("--version")).to eq("graphql-rbs #{GraphqlRbs::VERSION}\n")
    expect { expect { cli("--version") }.to raise_error(SystemExit) }
      .to output(/ #{Regexp.escape(GraphqlRbs::VERSION)}\n\z/o).to_stdout
  end

  it "writes only to the directories and files of the config, wherever it runs" do
    config = project(@dir, { "user.graphql" => query }, schema,
                     "output" => { "ruby" => "gen", "rbs" => "sig/gen", "rbi" => "rbi/gen" },
                     "testing" => "spec/samples.rb", "persisted_documents" => "config/persisted.json")
    tree = -> { Dir.glob("**/*", base: @dir).select { |path| File.file?(File.join(@dir, path)) } }
    before = tree.call
    Dir.mktmpdir do |other|
      Dir.chdir(other) { expect(cli("generate", "-c", config).first).to eq(0) }
      expect(Dir.children(other)).to eq([])
    end
    expect(tree.call - before)
      .to contain_exactly("config/persisted.json", "gen/index.rb", "gen/user_query.rb", "rbi/gen/user_query.rbi",
                          "sig/gen/user_query.rbs", "spec/samples.rb")
  end

  it "gives a coder the whole value of a scalar that is an array in Ruby" do
    stub_const("RangeCoder", Module.new { def self.encode(value) = value.join("..") })
    ranges = <<~GRAPHQL
      scalar Range
      input Filter { within: [Range!] }
      type Query { count(at: Range!, any: [[Range]], filter: Filter): Int }
    GRAPHQL
    count = "query Count($at: Range!, $any: [[Range]], $filter: Filter) { count(at: $at, any: $any, filter: $filter) }"
    config = project(@dir, { "count.graphql" => count }, ranges,
                     "namespace" => "RangeApi",
                     "scalars" => { "Range" => { "coder" => "RangeCoder", "type" => "Array[Integer]" } })
    expect(cli("generate", "-c", config).first).to eq(0)
    require File.join(@dir, "gen/index")
    client = Class.new(GraphqlRbs::Client) { def post(_document, _name, variables) = { "extensions" => variables } }.new
    filter = RangeApi::Types::Filter.new(within: [[5, 6]])
    sent = RangeApi::Count.execute(client, at: [1, 2], any: [[[3, 4], nil], nil], filter:).extensions
    expect(JSON.parse(JSON.generate(sent)))
      .to eq({ "at" => "1..2", "any" => [["3..4", nil], nil], "filter" => { "within" => ["5..6"] } })
  end

  it "takes the time that it needs to validate many operations" do
    allow(Timeout).to receive(:timeout).and_wrap_original do |timeout, seconds, *rest, &block|
      seconds ? raise(Timeout::Error) : timeout.call(seconds, *rest, &block)
    end
    expect(cli("generate", "-c", config)).to match([0, "", anything])
  end

  it "warns where operations use something deprecated" do
    old = <<~GRAPHQL
      scalar Json
      enum Role { ADMIN ROOT @deprecated(reason: "Use ADMIN.") }
      input Filter { role: Role, roles: [Role!], name: String @deprecated, and: Filter }
      interface Node { id: ID! key: ID @deprecated(reason: "Use\\n  id.") }
      type User implements Node { id: ID! key: ID name: String }
      type Query { users(filter: Filter, first: Int, limit: Int @deprecated(reason: "Use first."), raw: Json): [Node!] }
    GRAPHQL
    operations = <<~GRAPHQL
      query Fine($role: Role = ADMIN) { users(filter: { role: $role, roles: [ADMIN] }, first: 1) { ... on User { key } } }
      query Old($role: Role = ROOT) {
        users(limit: 1, raw: { a: ROOT }, filter: { role: $role, and: { roles: [ADMIN, ROOT], name: "a" } }) { ...F __typename }
      }
      fragment F on Node { ... { key } }
    GRAPHQL
    warnings = <<~TEXT
      warning: ops/old.graphql:2:25: Role.ROOT is deprecated: Use ADMIN.
      warning: ops/old.graphql:3:9: Query.users(limit:) is deprecated: Use first.
      warning: ops/old.graphql:3:82: Role.ROOT is deprecated: Use ADMIN.
      warning: ops/old.graphql:3:89: Filter.name is deprecated: No longer supported
      warning: ops/old.graphql:5:28: Node.key is deprecated: Use id.
    TEXT
    json = { "Json" => { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => "untyped" } }
    config = project(@dir, { "old.graphql" => operations }, old, "scalars" => json)
    expect(cli("generate", "-c", config)).to eq([0, "", warnings])
    expect(cli("check", "-c", config)).to eq([0, "", warnings])
    introspection = JSON.generate(GraphQL::Schema.from_definition(old).as_json(include_deprecated_args: true))
    config = project(@dir, { "old.graphql" => operations }, old, "scalars" => json, "schema" => "schema.json")
    File.write(File.join(@dir, "schema.json"), introspection)
    expect(cli("check", "-c", config)).to eq([0, "", warnings])
  end

  it "takes a schema that deprecates a non-null argument with a default value" do
    old = <<~GRAPHQL
      directive @tag(name: String! = "a" @deprecated(reason: "No tags."), other: Int! = 1) on FIELD
      input By { size: Int! = 1 @deprecated, name: String! = "a" }
      type Query { list(first: Int! = 1 @deprecated(reason: "Use by."), last: Int! = 2, by: By): Int }
    GRAPHQL
    operation = { "q.graphql" => "query Q { list(first: 2, by: { size: 2, name: \"b\" }) @tag(name: \"b\") }\n" }
    warnings = <<~TEXT
      warning: ops/q.graphql:1:16: Query.list(first:) is deprecated: Use by.
      warning: ops/q.graphql:1:32: By.size is deprecated: No longer supported
    TEXT
    config = project(@dir, operation, old)
    expect(cli("generate", "-c", config)).to eq([0, "", warnings])

    loaded = GraphqlRbs::Codegen::SchemaLoader.load(File.join(@dir, "schema.graphql"))
    expect(loaded.directives.fetch("tag").arguments.transform_values(&:deprecation_reason))
      .to eq({ "name" => "No tags.", "other" => nil })
    introspection = loaded.as_json(include_deprecated_args: true)
    config = project(@dir, operation, old, "schema" => "schema.json")
    File.write(File.join(@dir, "schema.json"), JSON.generate(introspection))
    expect(cli("check", "-c", config)).to eq([0, "", warnings])
    loaded = GraphqlRbs::Codegen::SchemaLoader.load(File.join(@dir, "schema.json"))
    expect(loaded.as_json(include_deprecated_args: true)).to eq(introspection)
  end

  it "refuses a schema that deprecates a required argument" do
    old = "type Query { a(b: Int! @deprecated, c: Int! = 1 @deprecated): Int }\n"
    expect(cli("generate", "-c", project(@dir, { "q.graphql" => "query Q { a(b: 1) }" }, old)))
      .to match([1, "", include("Required arguments cannot be deprecated: Query.a.b")])
  end

  it "declares in a fragment only the fields that every object of its type has" do
    types = <<~GRAPHQL
      interface Node { id: ID! }
      interface Edge { cursor: String }
      interface Page { edge: Edge }
      type Sale implements Edge & Node { id: ID! cursor: String }
      type Plain implements Edge { cursor: String }
      type Sales implements Page { edge: Sale }
      type Query { sales: Sales }
    GRAPHQL
    text = <<~GRAPHQL
      query Q { sales { ...S edge { id } } }
      fragment S on Sales { ...P edge { id } }
      fragment P on Page { edge { cursor ... on Node { id } } }
    GRAPHQL
    expect(cli("generate", "-c", project(@dir, { "q.graphql" => text }, types))).to match([0, anything, ""])
    modules = File.read(File.join(@dir, "gen/fragments.rb")).scan(/^ +module (\w+)|^ +def (\w+)/).flatten.compact
    expect(modules).to eq(%w[Fragments P Edge cursor edge S Edge id edge])
  end

  it "reads a field by the narrowest of the types that it is selected on" do
    types = <<~GRAPHQL
      interface Named { name: String }
      interface Rack { top: Named tops: [Named] }
      type User implements Named { name: String! login: String! }
      type Tag implements Named { name: String }
      type OnlyRack implements Rack { top: User tops: [User] }
      type Query { rack: Rack! }
    GRAPHQL
    text = "query Q { rack { top { name } tops { name } ... on OnlyRack { top { login } tops { login } } } }\n"
    expect(cli("generate", "-c", project(@dir, { "q.graphql" => text }, types)).first).to eq(0)
    expect(File.read(File.join(@dir, "sig/gen/q.rbs")))
      .to include("attr_reader name: String\n", "attr_reader top: Api::Q::Rack::Top?",
                  "attr_reader tops: Array[Api::Q::Rack::Tops?]?\n")
  end

  it "takes the first of the narrowest definitions of a field" do
    types = GraphqlRbs::Codegen::SchemaTypes.new(GraphQL::Schema.from_definition(<<~GRAPHQL))
      interface Any { x: Int }
      type One implements Any { x: Int }
      type Two implements Any { x: Int }
      type A { leaf: Int  object: Any  list: [Any]    deep: [Any!] }
      type B { leaf: Int! object: One  list: [One]    deep: [One]  }
      type C { leaf: Int  object: One! list: [Any!]!  deep: [Any!] }
      type Query { a: A b: B c: C }
    GRAPHQL
    narrowest = lambda do |field, *names|
      types.narrowest_field(field, names.map { |name| types.type(name) }).owner.graphql_name
    end
    expect(%w[leaf object list deep].map { |field| [narrowest.call(field, "A", "B"), narrowest.call(field, "B", "A")] })
      .to eq([%w[B B], %w[B B], %w[B B], %w[A B]])
    expect(%w[leaf object list deep].map { |field| [narrowest.call(field, "A", "C"), narrowest.call(field, "C", "A")] })
      .to eq([%w[A C], %w[C C], %w[C C], %w[A C]])
    expect(narrowest.call("list", "Query", "A")).to eq("A")
  end

  it "writes one class for a selection that several types of an interface share" do
    nodes = <<~GRAPHQL
      interface Node { id: ID! owner: User! parent: Node }
      type User implements Node { id: ID! owner: User! parent: Node name: String }
      type Repo implements Node { id: ID! owner: User! parent: Node stars: Int }
      type Query { node: Node other: Node }
    GRAPHQL
    operations = <<~GRAPHQL
      query Shared {
        node { ...Owned parent { id ... on Repo { stars } } ... on User { name } ... on Repo { stars owner { id } } }
        other { ...Owned owner { id } }
        same: other { owner { id } }
      }
      fragment Owned on Node { owner { name owner { id } } }
    GRAPHQL
    config = project(@dir, { "shared.graphql" => operations }, nodes, "namespace" => "SharedApi")
    expect(cli("generate", "-c", config)).to eq([0, "", ""])
    require File.join(@dir, "gen/index")
    node = SharedApi::Shared::Node
    expect(node::User::Parent).to equal(node::Repo::Parent)
    expect(node::User::Parent::Repo.name).to eq("SharedApi::Shared::Node::Repo::Parent::Repo")
    expect(node::User::Owner).not_to equal(node::Repo::Owner) # selects its id too
    expect(node::User::Owner::Owner).to equal(node::Repo::Owner::Owner)
    expect(SharedApi::Shared::Other::Owner).not_to equal(SharedApi::Shared::Same::Owner)
  end

  it "generates an operation that has the name of a fragment" do
    operations = "query F($id: ID!) { user(id: $id) { ...F } }\nfragment F on User { id }\n"
    config = project(@dir, { "f.graphql" => operations }, schema, "namespace" => "SameName")
    expect(cli("generate", "-c", config)).to eq([0, "", ""])
    require File.join(@dir, "gen/index")
    expect(SameName::F::DOCUMENT.lines.map(&:chomp).grep(/\A\w/)).to eq(["query F($id: ID!) {", "fragment F on User {"])
    expect(SameName::F::Data.from_h({ "user" => { "id" => "1" } }).user).to be_a(SameName::Fragments::F)
  end

  it "writes an index.rb that loads an operation when it is first used, if the config asks for it" do
    operations = <<~GRAPHQL
      query getUser($id: ID!) { user(id: $id) { ...UserBits } }
      query OAuth2Users($id: ID!) { node(id: $id) { ... on User { ...UserBits } } }
      fragment UserBits on User { id name }
    GRAPHQL
    config = project(@dir, { "user.graphql" => operations }, schema, "namespace" => "Lazy::Api", "autoload" => true)
    cli("generate", "-c", config)
    require File.join(@dir, "gen/index")
    waiting = -> { Lazy::Api.constants.select { |name| Lazy::Api.autoload?(name) } }
    expect(waiting.call).to contain_exactly(:Fragments, :GetUser, :OAuth2Users)
    user = Lazy::Api::GetUser::Data.from_h({ "user" => { "id" => "1", "name" => "a" } }).user
    expect(user).to be_a(Lazy::Api::Fragments::UserBits)
    expect(waiting.call).to eq([:OAuth2Users])
  end

  it "writes files that Zeitwerk loads and reloads, without index.rb" do
    operations = <<~GRAPHQL
      query getUser($id: ID!) { user(id: $id) { ...UserBits } }
      query OAuth2Users($id: ID!) { node(id: $id) { ... on User { ...UserBits } } }
      fragment UserBits on User { id name }
    GRAPHQL
    config = project(@dir, { "user.graphql" => operations }, schema,
                     "namespace" => "ZeitApi", "output" => { "ruby" => "clients/zeit_api", "rbs" => "sig" })
    cli("generate", "-c", config)
    loader = Zeitwerk::Loader.new
    loader.push_dir(File.join(@dir, "clients"))
    loader.ignore(File.join(@dir, "clients/zeit_api/index.rb"))
    loader.enable_reloading
    loader.setup
    loader.eager_load
    user = ZeitApi::GetUser::Data.from_h({ "user" => { "id" => "1", "name" => "a" } }).user
    expect([user, ZeitApi::OAuth2Users::Data]).to match([ZeitApi::Fragments::UserBits, Class])

    File.write(File.join(@dir, "ops/user.graphql"), operations.sub("id name }", "id hash }"))
    cli("generate", "-c", config)
    loader.reload
    expect(ZeitApi::GetUser::User.instance_methods(false)).to contain_exactly(:id, :hash_)
  ensure
    loader&.unload
    loader&.unregister
  end

  it "writes nothing when one of the files is not valid" do
    writer = GraphqlRbs::Codegen::Writer.new(GraphqlRbs::Codegen::Config.load(config))
    good = { "ruby" => { "a.rb" => "A = 1\n" }, "rbs" => { "a.rbs" => "A: Integer\n" } }
    { "ruby" => "b.rb", "rbs" => "b.rbs" }.each do |kind, name|
      files = good.merge(kind => { **good[kind], name => "class\n" })
      expect { writer.write(GraphqlRbs::Codegen::Output.new(files:, warnings: [])) }
        .to raise_error(GraphqlRbs::Codegen::Error, /\Agenerated .*#{name} is not valid: /)
    end
    expect(Dir.children(@dir)).to contain_exactly("graphql_rbs.yml", "ops", "schema.graphql")
  end

  describe "generate --watch" do
    # The program itself, so that the signal reaches it. Yields what it writes.
    def watch(config)
      command = [RbConfig.ruby, "-W0", "-Ilib", "exe/graphql-rbs", "generate", "--watch", "-c", config]
      IO.popen(command, err: %i[child out]) do |io|
        io.timeout = 20
        yield io
      ensure
        Process.kill(:INT, io.pid) # or a failed example would wait for it forever
      end
      Process.last_status.exitstatus
    end

    def generated = Dir.children(File.join(@dir, "gen")).sort - %w[index.rb types.rb fragments.rb]

    def message(io) = io.each_line.find { |line| !line.start_with?("warning: ") }

    it "follows the operations, the schema and the config, and goes on after a mistake" do
      operation = File.join(@dir, "ops/user.graphql")
      status = watch(config) do |io|
        expect(message(io)).to match(/generated at/)
        File.write(File.join(@dir, "ops/more.graphql"), "query More { user(id: 1) { id } }")
        expect(message(io)).to match(/generated at/)
        expect(generated).to eq(%w[more.rb user_query.rb])
        File.write(operation, "query UserQuery { nope }")
        expect(message(io)).to match(%r{\Agraphql-rbs: ops/user.graphql:1:19: Field 'nope' doesn't exist})
        File.write(File.join(@dir, "schema.graphql"), schema.sub("type Query {", "type Query { nope: String"))
        expect(message(io)).to match(/generated at/)
        expect(File.read(File.join(@dir, "gen/user_query.rb"))).to include("nope")
        File.write(File.join(@dir, "schema.graphql"), schema.sub("type Query {", "type Query { nope: String nope: ID"))
        expect(message(io)).to eq("graphql-rbs: schema.graphql: Query.nope is defined twice\n")
        File.write(config, "schema: *nope")
        expect(message(io)).to match(/graphql-rbs: .*graphql_rbs.yml/)
        File.write(config, "schema: [")
        expect(message(io)).to match(/graphql-rbs: .*graphql_rbs.yml/)
        project(@dir, { "user.graphql" => query }, schema, "namespace" => "Other")
        message(io) until File.read(File.join(@dir, "gen/more.rb")).include?("module Other")
      end
      expect(status).to eq(0)
    end

    # In this process. Takes a step whenever the command waits for a change, and ends it after the last one.
    def watch_steps(config, *steps)
      out = StringIO.new
      command = GraphqlRbs::Codegen::CLI.new(out:, err: out)
      allow(command).to(receive(:sleep) { steps.empty? ? raise(Interrupt) : steps.shift.call })
      [command.run(["generate", "--watch", "-c", config]), out.string]
    end

    it "generates once for each change, and loads the schema only when it or the config has changed" do
      loads = []
      allow(GraphqlRbs::Codegen::SchemaLoader).to(receive(:load).and_wrap_original do |load, path|
        loads << File.basename(path)
        load.call(path)
      end)
      write = ->(name, text) { -> { File.write(File.join(@dir, name), text) } }
      add = ->(name) { write.call("ops/#{name.downcase}.graphql", "query #{name} { user(id: 1) { id } }") }
      nothing = -> {}
      status, out = watch_steps(
        config, nothing, add.call("More"), nothing, write.call("ops/more.graphql", "query More { nope }"),
        write.call("schema.graphql", schema.sub("type Query {", "type Query { nope: Int")), nothing,
        write.call("graphql_rbs.yml", "schema: ["), nothing, add.call("Last"),
        -> { project(@dir, {}, File.read(File.join(@dir, "schema.graphql")), "namespace" => "Other") }
      )
      renamed = ->(name) { "warning: #{name}::UserQuery::User#hash: hash is reserved in Ruby; generated as hash_\n" }
      generated_at = /\Agraphql-rbs: generated at \d\d:\d\d:\d\d\n\z/
      expect(out.lines).to match([*[renamed["Api"], generated_at] * 2,
                                  start_with("graphql-rbs: ops/more.graphql:1:14: Field 'nope' doesn't exist"),
                                  renamed["Api"], generated_at, match(/\Agraphql-rbs: .*graphql_rbs\.yml/),
                                  renamed["Other"], generated_at])
      expect([status, loads]).to eq([0, ["schema.graphql"] * 3])
      expect(generated).to eq(%w[last.rb more.rb user_query.rb])
      expect(File.read(File.join(@dir, "gen/more.rb"))).to include("module Other", "nope")
    end

    it "is not for other commands" do
      expect(cli("check", "--watch", "-c", config)).to match([1, "", /\AUsage:/])
    end
  end

  describe "check" do
    it "exits 0 when the generated files are current and 1 with a diff when they are not" do
      expect(cli("generate", "-c", config).first).to eq(0)
      expect(cli("check", "-c", config).first).to eq(0)

      path = File.join(@dir, "gen/user_query.rb")
      File.write(path, File.read(path).sub("attr_reader :name", "attr_reader :nom"))
      status, out, err = cli("check", "-c", config)
      expect(status).to eq(1)
      expect(out).to include("gen/user_query.rb (on disk)", "-      attr_reader :nom", "+      attr_reader :name")
      expect(err).to include("out of date")
    end

    it "names the other files when more have changed than anyone reads the differences of" do
      operations = ("a".."f").to_h { |name| ["#{name}.graphql", "query #{name} { user(id: 1) { id } }"] }
      config = project(@dir, operations, schema)
      cli("generate", "-c", config)
      Dir[File.join(@dir, "{gen/?.rb,sig/gen/?.rbs}")].each { |path| File.write(path, "#{File.read(path)}# edited\n") }
      _, out, = cli("check", "-c", config)
      expect(out.scan("-# edited").size).to eq(10)
      expect(out).to start_with("--- gen/a.rb (on disk)")
        .and end_with("\ndiffers: sig/gen/e.rbs\ndiffers: sig/gen/f.rbs\n")
    end

    Dir[File.expand_path("../../test/typecheck/cases/*", __dir__)].each do |dir|
      it "finds the files that the type checkers accept for #{File.basename(dir)}" do
        expect(cli("check", "-c", File.join(dir, "graphql_rbs.yml")).first(2)).to eq([0, ""])
      end
    end

    it "reports missing and stale generated files, and generate removes only stale generated files" do
      cli("generate", "-c", config)
      File.delete(File.join(@dir, "sig/gen/user_query.rbs"))
      File.write(File.join(@dir, "gen/old.rb"),
                 "# typed: true\n# Code generated by graphql_rbs-codegen. DO NOT EDIT.\n")
      File.write(File.join(@dir, "gen/mine.rb"), "# hand written\n")

      status, out, = cli("check", "-c", config)
      expect([status, out]).to eq([1, "missing: sig/gen/user_query.rbs\nstale: gen/old.rb\n"])

      cli("generate", "-c", config)
      expect(Dir.children(File.join(@dir, "gen")).sort).to eq(%w[index.rb mine.rb user_query.rb])
      expect(cli("check", "-c", config).first).to eq(0)
    end

    it "takes a file for a generated one only when one of its first four lines says so" do
      cli("generate", "-c", config)
      { 3 => "old.rb", 4 => "mine.rb" }.each do |lines, name|
        File.write(File.join(@dir, "gen", name),
                   "#{"#\n" * lines}# Code generated by graphql_rbs-codegen. DO NOT EDIT.\n")
      end
      expect(cli("check", "-c", config).first(2)).to eq([1, "stale: gen/old.rb\n"])
    end
  end

  it "does not touch files that are current, so that nothing reloads them" do
    cli("generate", "-c", config)
    paths = Dir[File.join(@dir, "{gen,sig}/**/*.rb*")]
    paths.each { |path| File.utime(0, 0, path) }
    expect(cli("generate", "-c", config).first).to eq(0)
    expect(paths.map { |path| File.mtime(path).to_i }).to eq([0, 0, 0])
  end

  it "produces the same bytes in another directory, with no absolute paths" do
    cli("generate", "-c", config)
    Dir.mktmpdir do |other|
      cli("generate", "-c", project(other, { "user.graphql" => query }, schema))
      files = Dir.glob("{gen,sig/gen}/**/*", base: @dir).sort
      expect(Dir.glob("{gen,sig/gen}/**/*", base: other).sort).to eq(files)
      files.each do |f|
        expect(File.read(File.join(other, f))).to eq(File.read(File.join(@dir, f)))
        expect(File.read(File.join(@dir, f))).not_to include(@dir, other)
      end
    end
  end

  it "writes the same files whatever the order of the types in the schema" do
    types = ["interface Node { id: ID! }", "type User implements Node { id: ID! name: String }",
             "type Team implements Node { id: ID! name: String }", "type Query { node: Node }"]
    node = { "node.graphql" => "query NodeQuery { node { ... on User { name } ... on Team { name } } }" }
    files = [types, types.reverse].map do |order|
      described_class.generate(GraphqlRbs::Codegen::Config.load(project(@dir, node, order.join("\n")))).files
    end
    expect(files.first).to eq(files.last)
  end

  it "reads an introspection JSON schema the same way as SDL" do
    sdl = described_class.generate(GraphqlRbs::Codegen::Config.load(config)).files
    introspection = GraphQL::Schema.from_definition(schema).execute(GraphQL::Introspection::INTROSPECTION_QUERY).to_h
    File.write(File.join(@dir, "schema.json"), JSON.generate(introspection))
    json_config = project(@dir, { "user.graphql" => query }, schema, "schema" => "schema.json")
    expect(described_class.generate(GraphqlRbs::Codegen::Config.load(json_config)).files).to eq(sdl)
  end

  it "reads UTF-8 files whatever the locale's encoding is" do
    text = schema.sub("type User", "\"利用者\" type User")
    introspection = GraphQL::Schema.from_definition(text).execute(GraphQL::Introspection::INTROSPECTION_QUERY).to_h
    File.write(File.join(@dir, "schema.json"), JSON.generate(introspection))
    operation = 'query UserQuery { user(id: "利用者") { name } }'
    config = project(@dir, { "user.graphql" => operation }, text, "schema" => "schema.json")
    expect(cli("generate", "-c", config).first).to eq(0)

    out, status = Open3.capture2e(RbConfig.ruby, "-E", "US-ASCII", "-I", File.expand_path("../../lib", __dir__),
                                  File.expand_path("../../exe/graphql-rbs", __dir__), "check", "-c", config)
    expect([status.exitstatus, out]).to eq([0, ""])
  end

  it "warns once about a name that several classes rename" do
    users = "type Query { user: User users: [User] }\ntype User { hash: Int alias: Int owner: User }"
    operations = { "a.graphql" => "query A { user { ...F alias owner { ...F } } }\nfragment F on User { hash }",
                   "b.graphql" => "query B { users { ...F alias } }" }
    expect(cli("generate", "-c", project(@dir, operations, users)).last.lines(chomp: true)).to eq(
      ["warning: Api::A::User#hash: hash is reserved in Ruby; generated as hash_ (used in 3 more places)",
       "warning: Api::A::User#alias: alias is reserved in Ruby; generated as alias_ (used in 1 more place)"]
    )
  end

  it "renames readers that collide with Ruby methods and warns" do
    status, _, err = cli("generate", "-c", config)
    expect(status).to eq(0)
    expect(err).to include("warning: Api::UserQuery::User#hash: hash is reserved in Ruby; generated as hash_")
    expect(File.read(File.join(@dir, "gen/user_query.rb"))).to include("attr_reader :hash_", 'hash_: h["hash"]')
  end

  it "keeps the methods that every generated object has" do
    names = %w[to_h toJson as_json deconstructKeys to_graphql initialize]
    config = project(@dir, { "q.graphql" => "query Q { #{names.join(" ")} }" },
                     "type Query { #{names.map { |name| "#{name}: Int" }.join(" ")} }")
    expect(cli("generate", "-c", config).last.scan(/generated as (\w+)/).flatten)
      .to eq(%w[to_h_ to_json_ as_json_ deconstruct_keys_ to_graphql_ initialize_])
  end

  it "keeps apart enum values whose names differ only in case, as in GitLab's schema" do
    sorts = "type Query { x(sort: Sort): Sort }\nenum Sort { created_asc CREATED_ASC Created_asc other }\n"
    config = project(@dir, { "q.graphql" => "query Q($sort: Sort) { x(sort: $sort) }" }, sorts)
    status, _, err = cli("generate", "-c", config)
    expect(status).to eq(0)
    expect(err).to include("warning: Api::Types::Sort: created_asc and another value are both CREATED_ASC; " \
                           "generated as CREATED_ASC_")
    types = File.read(File.join(@dir, "gen/types.rb"))
    expect(types.scan(/(\w+) = new\("(\w+)"\)/)).to eq([%w[CREATED_ASC_ created_asc], %w[CREATED_ASC CREATED_ASC],
                                                        %w[Created_asc Created_asc], %w[OTHER other]])
    expect(types).to include('when "created_asc" then CREATED_ASC_', 'when "CREATED_ASC" then CREATED_ASC')
    expect(types).to include("def self.values = [CREATED_ASC_, CREATED_ASC, Created_asc, OTHER]")
  end

  it "keeps apart input fields whose names differ only in case, as in Artsy's schema" do
    inputs = "input By { partnerID: Int, partner_id: Int, partnerId: Int!, hash: Int }\ntype Query { x(by: By): Int }\n"
    config = project(@dir, { "q.graphql" => "query Q($by: By) { x(by: $by) }" }, inputs, "namespace" => "InputCase")
    expect(cli("generate", "-c", config)).to eq([0, "", <<~TEXT])
      warning: InputCase::Types::By#hash: hash is reserved in Ruby; generated as hash_
      warning: InputCase::Types::By: partnerID and another field are both partner_id; generated as partner_id_
      warning: InputCase::Types::By: partnerId and another field are both partner_id; generated as partner_id__
    TEXT
    require File.join(@dir, "gen/index")
    expect(InputCase::Types::By.new(partner_id: 1, partner_id_: 2, partner_id__: 3, hash_: 4).to_graphql)
      .to eq({ "partner_id" => 1, "partnerID" => 2, "partnerId" => 3, "hash" => 4 })
  end

  it "adds __typename to abstract selections once" do
    document = described_class.generate(GraphqlRbs::Codegen::Config.load(config)).files["ruby"]["user_query.rb"]
    expect(document).to include("node(id: $id) {\n          __typename\n          id\n")
    expect(document.scan("__typename").size).to eq(1)

    explicit = project(@dir, { "user.graphql" => query.sub("node(id: $id) { id }", "node(id: $id) { __typename id }") },
                       schema)
    document = described_class.generate(GraphqlRbs::Codegen::Config.load(explicit)).files["ruby"]["user_query.rb"]
    expect(document[/DOCUMENT.*GRAPHQL\n/m].scan("__typename").size).to eq(1)
  end

  # Generates the operations under a namespace of their own, loads them and returns the namespace.
  define_method(:load_generated) do |operations, schema_text = schema|
    namespace = "Generated#{SecureRandom.hex(4)}"
    project = project(@dir, operations, schema_text, "namespace" => namespace)
    expect(cli("generate", "-c", project)).to eq([0, "", ""])
    require File.join(@dir, "gen/index")
    Object.const_get(namespace)
  end

  it "takes names that are an underscore, or start with one before a digit" do
    text = "query _q($_1: _E) { _1: user(id: 1) { id } _: node(id: 1) { id } x(a: $_1) }\n"
    config = project(@dir, { "q.graphql" => text }, "#{schema}enum _E { _1 on }\nextend type Query { x(a: _E): Int }\n")
    warnings = %w[Api::T_q::Data#_1 Api::T_q.execute].map do |place|
      "warning: #{place}: _1 is reserved in Ruby; generated as _1_\n"
    end
    expect(cli("generate", "-c", config)).to eq([0, "", warnings.join])
    code = Dir[File.join(@dir, "gen/*.rb")].map { |path| File.read(path) }.join
    expect(code).to match(/class T_E .*V_1 = new\("_1"\).*ON = new\("on"\)/m)
    expect(code).to match(/class T_q.*class T1 .*class T /m)
  end

  it "renames an operation only when it would hide a constant that the signatures use" do
    config = project(@dir, { "q.graphql" => "query Upload { a: x }\n", "s.graphql" => "query String { a: x }\n" },
                     "scalar File\ntype Query { x: File }\n",
                     "scalars" => { "File" => { "coder" => "GraphqlRbs::Scalars::Passthrough",
                                                "type" => "GraphqlRbs::Upload" } })
    status, _, err = cli("generate", "-c", config)
    expect([status, err.scan(/^warning: .*/)])
      .to eq([0, ["warning: Api: String would hide a constant that the generated code uses; generated as String_"]])
    expect(File.read(File.join(@dir, "gen/upload.rb"))).to match(/class Upload\b/)
  end

  it "renames an operation that would hide the class of a scalar" do
    money = { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => "Money" }
    config = project(@dir, { "q.graphql" => "query Money { a: x }\n" }, "scalar Cash\ntype Query { x: Cash }\n",
                     "scalars" => { "Cash" => money })
    expect(cli("generate", "-c", config))
      .to eq([0, "", "warning: Api: Money would hide a constant that the generated code uses; generated as Money_\n"])
  end

  it "sends the operation's own name when the class name differs" do
    api = load_generated({ "q.graphql" => "query getUser { user(id: 1) { id } }\n" })
    expect(api::GetUser::OPERATION_NAME).to eq("getUser")
    expect(api::GetUser::DOCUMENT).to start_with("query getUser")
  end

  it "keeps a document whole that has a line like the end of its heredoc" do
    text = "query Q {\n  GRAPHQL\n  GRAPHQL_\n}\n"
    api = load_generated({ "q.graphql" => text }, "type Query { GRAPHQL: Int GRAPHQL_: Int }")
    expect(api::Q::DOCUMENT).to eq(text)
  end

  it "defines a fragment before the fragments that spread it in a nested selection" do
    api = load_generated({ "q.graphql" => <<~GRAPHQL }, "type Query { user: User }\ntype User { id: ID! best: User }\n")
      query Q { user { ...A } }
      fragment A on User { best { ...B } }
      fragment B on User { id }
    GRAPHQL
    expect(api::Q::Data.from_h({ "user" => { "best" => { "id" => "1" } } }).user.best).to be_a(api::Fragments::B)
  end

  it "gives a fragment only the fields that every object it is for has" do
    api = load_generated({ "q.graphql" => <<~GRAPHQL }, "#{schema}type Team implements Node { id: ID! }\n")
      query Q { user(id: 1) { ...OnUser } node(id: 1) { ...OnNode ...OnUser } }
      fragment OnUser on User { name ... on Node { id } }
      fragment OnNode on Node { id ... on User { name } }
    GRAPHQL
    expect(api::Fragments::OnUser.instance_methods).to contain_exactly(:id, :name)
    expect(api::Fragments::OnNode.instance_methods).to eq([:id])
    node = ->(type, **rest) { api::Q::Data.from_h({ "node" => { "__typename" => type, "id" => "1", **rest } }).node }
    expect(node.call("User", "name" => "a").to_h).to eq({ id: "1", name: "a" })
    expect(node.call("Team").to_h).to eq({ id: "1" })
  end

  it "does not give an object the module of a fragment that may be absent" do
    api = load_generated({ "q.graphql" => <<~GRAPHQL })
      query Q($x: Boolean!) { user(id: 1) { ...F ...F ...G @include(if: $x) } }
      fragment F on User { id }
      fragment G on User { name }
    GRAPHQL
    user = api::Q::Data.from_h({ "user" => { "id" => "1" } }).user
    expect([user.to_h, user.is_a?(api::Fragments::F), user.is_a?(api::Fragments::G)])
      .to eq([{ id: "1", name: nil }, true, false])
    expect(File.read(File.join(@dir, "gen/q.rb")).scan(/include .*/)).to eq(["include #{api}::Fragments::F"])
  end

  describe "errors" do
    def error_for(operations, schema_text, config = {})
      described_class.generate(GraphqlRbs::Codegen::Config.load(project(@dir, operations, schema_text, config)))
      nil
    rescue GraphqlRbs::Codegen::Error => e
      e.message
    end

    it "reports schema validation errors with file and line" do
      message = error_for({ "bad.graphql" => "query Q {\n  user(id: 1) { nope }\n}\n" }, schema)
      expect(message).to eq("ops/bad.graphql:2:17: Field 'nope' doesn't exist on type 'User'")
    end

    it "warns about a fragment that nothing uses, and still checks it" do
      operations = { "q.graphql" => "query Q { user(id: 1) { id } }\n", "f.graphql" => "fragment F on User { name }\n" }
      config = GraphqlRbs::Codegen::Config.load(project(@dir, operations, schema))
      output = described_class.generate(config)
      expect(output.warnings).to include("ops/f.graphql:1:1: Fragment F was defined, but not used")
      expect(output.files["ruby"]["q.rb"]).not_to include("fragment F")
      expect(error_for({ "f.graphql" => "fragment F on User { nope }\n" }, schema)).to include("Field 'nope'")
      expect(error_for({ "q.graphql" => "query Q { user(id: 1) { ...G } }\n" }, schema)).to include("G was used, but")
    end

    it "reports parse errors of every file with file and line" do
      message = error_for({ "bad.graphql" => "query Q {\n  user(\n", "worse.graphql" => "<<<<<<< HEAD\n" }, schema)
      expect(message.lines)
        .to match([start_with("ops/bad.graphql:2:7: Expected NAME"), start_with("ops/worse.graphql:1:1")])
    end

    it "rejects selections the spec cannot merge, which graphql-ruby only warns about" do
      text = "type Query { node: Node }\nunion Node = A | B\ntype A { x: Int }\ntype B { y: String }\n"
      message = error_for({ "q.graphql" => "query Q { node { ... on A { v: x } ... on B { v: y } } }\n" }, text)
      expect(message).to include("ops/q.graphql:1:29: Field 'v' has a return_type conflict")
    end

    it "enforces the generator's own rules" do
      expect(error_for({ "a.graphql" => "{ user(id: 1) { id } }\n" }, schema))
        .to eq("ops/a.graphql:1:1: operation must be named")
    end

    it "names every scalar without a coder once" do
      types = "scalar Time\nscalar Url\nscalar Json\ninput By { at: Time, till: Time }\n" \
              "type Page { json: Json }\ntype Query { at(by: By): Time urls: [Url] page: Page }\n"
      operations = { "a.graphql" => "query A($by: By) { at(by: $by) page { json } }\n",
                     "b.graphql" => "query B { urls u: urls at }\n" }
      advice = "has no coder; add it under scalars: in the config"
      expect(error_for(operations, types).lines.map(&:chomp)).to eq(
        ["ops/a.graphql:1:9: custom scalar Time #{advice} (used in 2 more places)",
         "ops/a.graphql:1:39: custom scalar Json #{advice}",
         "ops/b.graphql:1:11: custom scalar Url #{advice} (used in 1 more place)"]
      )
    end

    it "finds a scalar without a coder in an input object that contains itself" do
      types = "scalar Time\ninput By { and: By at: Time }\ntype Query { x(by: By): Int }\n"
      expect(error_for({ "q.graphql" => "query Q($by: By) { x(by: $by) }\n" }, types))
        .to eq("ops/q.graphql:1:9: custom scalar Time has no coder; add it under scalars: in the config")
    end

    it "rejects a fragment's conditional object that another selection makes appear without the fragment's fields" do
      operations = { "q.graphql" => "query Q($x: Boolean!) { user { ...F best { id } } }\n" \
                                    "fragment F on User { best @include(if: $x) { name } }\n" }
      message = error_for(operations, "type Query { user: User }\ntype User { id: ID! name: String! best: User }\n")
      expect(message).to start_with("ops/q.graphql:2:22: best is under @include or @skip in a fragment")
    end

    it "takes objects under different conditions when they are all in one fragment, or none is" do
      types = "type Query { user: User }\ntype User { id: ID! name: String! best: User }\n"
      [
        "query Q($x: Boolean!, $y: Boolean!) { user { ...F } }\n" \
        "fragment F on User { best @include(if: $x) { name } best @skip(if: $y) { id } }\n",
        "query Q($x: Boolean!) { user { ...F best @include(if: $x) { id } } }\nfragment F on User { best { name } }\n"
      ].each { |text| expect(error_for({ "q.graphql" => text }, types)).to be_nil }
    end

    it "rejects two response keys that map to the same Ruby name" do
      message = error_for({ "q.graphql" => "query Q { user(id: 1) { fooBar foo_bar } }\n" }, schema)
      expect(message)
        .to eq("ops/q.graphql:1:32: fooBar and foo_bar have the Ruby name foo_bar; give one of them an alias")
      operations = { "q.graphql" => query, "f.graphql" => "fragment F on User { fooBar foo_bar }\n" }
      expect(error_for(operations, schema))
        .to eq("ops/f.graphql:1:29: fooBar and foo_bar have the Ruby name foo_bar; give one of them an alias")
    end

    it "lists all the names that clash, and each place once" do
      operations = {
        "f.graphql" => "fragment F on User { fooBar foo_bar }\n",
        "q.graphql" => "query Q { user(id: 1) { ...F id Id: name } }\nquery index { user(id: 1) { ...F } }\n"
      }
      expect(error_for(operations, schema).lines.map { |line| line[/\A\S+: |\A\w+ \(/] })
        .to eq(["ops/f.graphql:1:29: ", "ops/q.graphql:1:33: ", "index ("])
    end

    it "rejects fragments and types whose names differ only in the first letter's case" do
      spreads = "query Q { user(id: 1) { ...f ...F } }\nfragment f on User { id }\nfragment F on User { name }\n"
      expect(error_for({ "q.graphql" => spreads }, schema)).to start_with("Api::Fragments::F: more than one type or")
      message = error_for({ "q.graphql" => "query Q($a: state, $b: State) { x(a: $a, b: $b) }\n" },
                          "type Query { x(a: state, b: State): Int }\nenum state { ON }\nenum State { OFF }\n")
      expect(message).to eq("Api::Types::State: more than one type or fragment maps to this name")
      twice = "query Q { user(id: 1) { ...f ...F ...g ...G } }\n" \
              "#{%w[f F g G].map { |name| "fragment #{name} on User { id }\n" }.join}"
      expect(error_for({ "q.graphql" => twice }, schema).lines.size).to eq(2)
    end

    it "rejects operations that would be written to one file, or to one of the generator's own" do
      two = "query getUser { user(id: 1) { id } }\nquery GetUser { user(id: 1) { id } }\n"
      expect(error_for({ "q.graphql" => two }, schema))
        .to eq("getUser (ops/q.graphql) and GetUser (ops/q.graphql) would be written to get_user.rb")
      expect(error_for({ "q.graphql" => "query Index { user(id: 1) { id } }\n" }, schema))
        .to eq("Index (ops/q.graphql) would be written to index.rb, which the generator uses")
      expect(error_for({ "q.graphql" => "#{two}query Index { user(id: 1) { id } }\n" }, schema).lines.size).to eq(2)
    end

    it "rejects two variables that map to the same Ruby name" do
      sdl = "type Query { x(a: Int, b: Int): Int }\n"
      expect(error_for({ "q.graphql" => "query Q($aB: Int, $a_b: Int) { x(a: $aB, b: $a_b) }\n" }, sdl))
        .to eq("ops/q.graphql:1:19: aB and a_b have the Ruby name a_b; rename one of the variables")
    end

    it "says which file is missing or cannot be read" do
      expect(error_for({}, schema)).to eq("no .graphql documents match ops/*.graphql")
      expect(error_for({ "user.graphql" => query }, schema, "documents" => "ops/"))
        .to eq("documents: ops/ is a directory; use ops/**/*.graphql")
      expect(error_for({ "user.graphql" => query }, schema, "documents" => "ops/**/*")).to be_nil
      expect(error_for({ "user.graphql" => query }, schema, "schema" => "none.graphql"))
        .to eq("schema not found: #{@dir}/none.graphql")
      config = project(@dir, { "user.graphql" => query }, schema, "schema" => "ops")
      expect(cli("check", "-c", config)).to match([1, "", /\Agraphql-rbs: Is a directory/])
      expect(error_for({ "user.graphql" => query }, "type Query {")).to start_with("#{@dir}/schema.graphql: ")
      expect(cli("check", "-c", "none.yml")).to eq([1, "", "graphql-rbs: config not found: none.yml\n"])
    end

    it "takes absolute paths" do
      Dir.mktmpdir do |other|
        other = File.realpath(other)
        File.write("#{other}/user.graphql", query)
        config = project(@dir, {}, schema, "documents" => "#{other}/*.graphql",
                                           "output" => { "ruby" => "#{other}/gen", "rbs" => "#{other}/sig" })
        expect(cli("generate", "-c", config).first).to eq(0)
        expect(File).to exist("#{other}/gen/index.rb")
        expect(cli("check", "-c", config).first(2)).to eq([0, ""])
        File.write("#{other}/gen/old.rb", File.read("#{other}/gen/index.rb"))
        expect(cli("check", "-c", config).first(2)).to eq([1, "stale: #{other}/gen/old.rb\n"])
      end
    end

    it "says where the schema is wrong" do
      {
        "type Query { a: }" => /\A:1:14: field a has no type\z/,
        "type Query { a(b: ): Int }" => /\A:1:16: b has no type\z/,
        'type Query { a: Int @deprecated(reason: "old") b: }' => /\A:1:\d+: field b has no type\z/,
        "type Query { a(b: Int @nope): Int }" => /\A:1:\d+: directive @nope is not defined\z/,
        # Older versions of graphql-ruby count the column from the start of the file.
        "type Query { a: Int }\ntype User @key(id: 1) { id: ID }" => /\A:2:\d+: directive @key is not defined\z/,
        "type Query { a(b: Query): Int }" => /\A: invalid schema: Invalid input type for Query.a.b/
      }.each do |sdl, message|
        error = error_for({ "user.graphql" => query }, sdl)
        expect(error).to start_with("#{@dir}/schema.graphql:")
        expect(error.delete_prefix("#{@dir}/schema.graphql")).to match(message)
      end
    end

    it "says why a JSON file is not a schema" do
      no_schema = "not the result of an introspection query, it has no __schema"
      {
        "[]" => no_schema, "{}" => no_schema, '{"data":null}' => no_schema,
        '{"errors":[{"message":"no"}]}' => "#{no_schema} but errors: [{\"message\":\"no\"}]",
        '{"__schema":{"types":[{}]}}' => "invalid introspection result: key not found: \"name\""
      }.each do |json, message|
        config = { "schema" => "schema.json" }
        File.write(File.join(@dir, "schema.json"), json)
        expect(error_for({ "user.graphql" => query }, schema, config)).to eq("#{@dir}/schema.json: #{message}")
      end
    end

    it "names an empty document" do
      expect(error_for({ "empty.graphql" => "# todo\n" }, schema))
        .to eq("ops/empty.graphql: Unexpected end of document")
    end

    it "warns about a scalar in the config that the schema does not have" do
      coder = { "coder" => "GraphqlRbs::Scalars::ISO8601Date", "type" => "Date" }
      operation = { "q.graphql" => "query Q { user(id: 1) { id } }" }
      config = project(@dir, operation, schema, "scalars" => { "Dat" => coder, "User" => coder })
      expect(cli("generate", "-c", config)).to eq([0, "", <<~TEXT])
        warning: scalars.Dat in the config is not a scalar of the schema
        warning: scalars.User in the config is not a scalar of the schema
      TEXT
    end

    it "gives the settings of a pattern to the custom scalars it matches, unless one has its own" do
      text = "scalar UserID scalar PostID scalar Time type Query { a: UserID! b: PostID! c: Time! d: ID! }"
      coder = ->(type) { { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => type } }
      scalars = { "*ID" => coder["String"], "*" => coder["untyped"], "PostID" => coder["Integer"], "I*" => coder["A"] }
      config = project(@dir, { "q.graphql" => "query Q { a b c d }" }, text, "scalars" => scalars)
      expect(cli("generate", "-c", config))
        .to eq([0, "", "warning: scalars.I* in the config matches no custom scalar of the schema\n"])
      types = File.read(File.join(@dir, "sig/gen/q.rbs")).scan(/attr_reader ([a-d]): (\S+)/).to_h
      expect(types).to eq("a" => "String", "b" => "Integer", "c" => "untyped", "d" => "String")
    end

    it "rejects a config with a misspelled key or a value of the wrong kind" do
      coder = "GraphqlRbs::Scalars::ISO8601Date"
      out = { "ruby" => "gen", "rbs" => "sig" }
      {
        { "enum_unkown" => "raise" } => "unknown key(s): enum_unkown",
        { "output" => out.merge("rbl" => "rbi") } => "unknown key(s): output.rbl",
        { "scalars" => { "Date" => { "coder" => coder, "type" => "Date", "smaple" => 1 } } } =>
          "unknown key(s): scalars.Date.smaple",
        { "scalars" => { "Date" => { "coder" => coder } } } => "scalars.Date needs both coder and type",
        { "scalars" => { "Date" => { "type" => "Date" } } } => "scalars.Date needs both coder and type",
        { "scalars" => { "Date" => coder } } => "scalars.Date needs both coder and type",
        { "scalars" => { "Date" => { "coder" => "GraphqlRbs::Scalars::ISO8601DateTime", "type" => "Time" } } } =>
          "scalars.Date.coder: there is no GraphqlRbs::Scalars::ISO8601DateTime, " \
          "only BigDecimal, ISO8601Date, ISO8601Time, Passthrough",
        { "scalars" => { "Date" => { "coder" => coder, "type" => "Array[" } } } =>
          "scalars.Date.type: Array[ is not an RBS type",
        { "scalars" => { "Date" => { "coder" => coder, "type" => "Date Time" } } } =>
          "scalars.Date.type: Date Time is not an RBS type",
        { "scalars" => ["Date"] } => "scalars must be a mapping",
        { "output" => "gen" } => "output must be a mapping",
        { "output" => out.merge("rbi" => 1) } => "output.rbi must be a path",
        { "schema" => ["schema.graphql"] } => "schema must be a path",
        { "documents" => [1] } => "documents must be a path",
        { "testing" => true } => "testing must be a path",
        { "namespace" => "api" } => "namespace must be a constant path",
        { "namespace" => 1 } => "namespace must be a constant path",
        { "enum_unknown" => "ignore" } => "enum_unknown must be value or raise",
        { "autoload" => "lazy" } => "autoload must be false or true",
        { "sorbet_sigil" => "strickt" } => "sorbet_sigil must be ignore or false or true or strict or strong"
      }.each do |change, message|
        expect(error_for({ "user.graphql" => query }, schema, change)).to eq("#{@dir}/graphql_rbs.yml: #{message}")
      end
    end

    it "reports a config that is not a YAML mapping" do
      path = File.join(@dir, "graphql_rbs.yml")
      { "" => "missing required key(s)", "- a" => "expected a mapping", "a: [" => "did not find expected" }
        .each do |text, message|
          File.write(path, text)
          expect(cli("check", "-c",
                     path)).to match([1, "", /\Agraphql-rbs: .*#{Regexp.escape(path)}.*#{Regexp.escape(message)}/])
        end
    end

    it "takes YAML aliases, and an unquoted true for the sigil" do
      config = project(@dir, { "user.graphql" => query }, schema)
      File.write(config,
                 "#{File.read(config)}sorbet_sigil: true\nscalars:\n  A: &time { coder: A, type: B }\n  B: *time\n")
      expect(cli("generate", "-c", config)).to match([0, "", anything])
      expect(File.read(File.join(@dir, "gen/user_query.rb"))).to start_with("# typed: true\n")
    end

    it "shows the usage for an unknown command, and names an unknown option" do
      expect(cli("generat")).to match([1, "", /\AUsage:/])
      expect(cli("check", "--conf")).to match([1, "", /\Agraphql-rbs: .*--conf/])
      Dir.chdir(@dir) do
        expect(cli("schema", "fetch", "http://127.0.0.1:1/"))
          .to eq([1, "", "graphql-rbs: schema fetch needs -o PATH or a config file\n"])
      end
    end

    it "names the missing config keys" do
      File.write(File.join(@dir, "graphql_rbs.yml"), { "schema" => "s.graphql", "output" => { "ruby" => "x" } }.to_yaml)
      status, _, err = cli("check", "-c", File.join(@dir, "graphql_rbs.yml"))
      expect(status).to eq(1)
      expect(err).to include("missing required key(s): documents, namespace, output.rbs")
    end
  end

  describe "RBI files" do
    let(:config) do
      project(@dir, { "user.graphql" => query.sub("UserQuery", "T") }, schema,
              "output" => { "ruby" => "gen", "rbs" => "sig/gen", "rbi" => "rbi/gen" })
    end

    it "are written, checked and removed like the others, and leave the Ruby files to them" do
      expect(cli("generate", "-c", config).first).to eq(0)
      expect(File.read(File.join(@dir, "gen/t.rb"))).to start_with("# typed: ignore\n")
      path = File.join(@dir, "rbi/gen/t.rbi")
      expect(Prism.parse(File.read(path))).to be_success

      File.write(path.sub("t.rbi", "old.rbi"), File.read(path))
      File.write(path, "")
      status, out, = cli("check", "-c", config)
      expect([status, out]).to match([1, %r{\A--- rbi/gen/t.rbi.*^stale: rbi/gen/old.rbi$}m])
      cli("generate", "-c", config)
      expect(Dir.children(File.dirname(path))).to eq(["t.rbi"])
    end

    it "keep generated constants from shadowing Sorbet's T" do
      expect(cli("generate", "-c", config).last).to include("T_")
      expect(File.read(File.join(@dir, "rbi/gen/t.rbi"))).to include("class T_\n")
    end

    it "translate every RBS type a scalar may be configured with" do
      {
        "Array[String?]" => "T::Array[T.nilable(String)]", "Hash[Symbol, bool]" => "T::Hash[Symbol, T::Boolean]",
        "(Integer | Float)?" => "T.nilable(T.any(Integer, Float))", "untyped?" => "T.untyped",
        "[String, Foo::Bar]" => "[String, Foo::Bar]", "Money[Integer]" => "Money[Integer]", "nil" => "NilClass",
        "Comparable & _Each[String]" => "T.all(Comparable, T.untyped)", "singleton(Foo)" => "T.class_of(Foo)",
        '"a" | "b"' => "String", "true | false" => "T.any(TrueClass, FalseClass)",
        '"a" | "b" | 1' => "T.any(String, Integer)", "true" => "TrueClass", "^() -> void" => "T.untyped"
      }.each { |rbs, sorbet| expect(GraphqlRbs::Codegen::RbiEmitter.type(rbs)).to eq(sorbet) }
    end
  end

  describe "test data" do
    let(:operation) do
      operations = { "q.graphql" => @document || <<~GRAPHQL }
        query Q { user(id: 1) { id at money } users { name } node(id: 1) { id ... on User { name } } thing { id } }
      GRAPHQL
      types = <<~GRAPHQL
        scalar DateTime scalar Money
        interface Node { id: ID! }
        type User implements Node { id: ID! name: String! at: DateTime! money: Money! }
        type Org implements Node { id: ID! }
        type Query { user(id: ID!): User users: [User!]! node(id: ID!): Node! thing: Node! }
      GRAPHQL
      namespace = "Sample#{SecureRandom.hex(4)}"
      money = { "coder" => "GraphqlRbs::Scalars::BigDecimal", "type" => "BigDecimal" }
      time = { "coder" => "GraphqlRbs::Scalars::ISO8601Time", "type" => "Time" }
      path = project(@dir, operations, types, "namespace" => namespace, "testing" => "spec/samples.rb",
                                              "scalars" => { "DateTime" => time, "Money" => money.merge(@money.to_h) })
      expect(cli("generate", "-c", path).first).to eq(0)
      require File.join(@dir, "gen/index")
      require File.join(@dir, "spec/samples")
      Object.const_get(namespace).const_get(@document ? :K : :Q)
    end

    def data(...) = GraphqlRbs::Testing.data(operation, ...)

    it "leaves an override of the wrong kind to the operation, which cannot decode it" do
      wrong = { users: "x", node: 1, thing: nil }
      expect(data(wrong)).to eq({ "user" => nil, **wrong.transform_keys(&:to_s) })
      expect(data(user: "x", users: [1])).to include("user" => "x", "users" => [1])
    end

    { "String" => "money", "Integer" => 1, "Float" => 1.0, "bool" => true, "untyped" => {} }.each do |type, sample|
      it "takes #{sample.inspect} for a scalar of the type #{type} that has no coder" do
        @money = { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => type }
        expect(data(user: {})["user"]["money"]).to eq(sample)
      end
    end

    it "fills in what the overrides leave out" do
      expect(data).to eq({ "user" => nil, "users" => [], "thing" => { "id" => "id" },
                           "node" => { "__typename" => "User", "id" => "id", "name" => "name" } })
      expect(data(user: { id: "7" }, users: [{}, { name: "b" }], node: { __typename: "Org" }))
        .to eq({ "user" => { "id" => "7", "at" => "2000-01-01T00:00:00Z", "money" => "1.0" },
                 "users" => [{ "name" => "name" }, { "name" => "b" }], "thing" => { "id" => "id" },
                 "node" => { "__typename" => "Org", "id" => "id" } })
      stub = GraphqlRbs::Testing::StubClient.new
      stub.stub(operation, data: data(user: {}, thing: { __typename: "Org", id: "9" }))
      result = operation.execute(stub).data!
      expect([result.user.money, result.thing.id]).to eq([1, "9"])
    end

    it "gives data! only when the response has data and no errors" do
      stub = GraphqlRbs::Testing::StubClient.new
      stub.stub(operation, data: data, errors: [{ message: "slow", path: ["users"] }, { message: "late" }])
      result = operation.execute(stub)
      expect(result.data.users).to eq([])
      expect { result.data! }.to raise_error(GraphqlRbs::ResponseError, "slow, late") { |error|
        expect(error.errors.map(&:path)).to eq([["users"], nil])
      }
      stub.stub(operation, extensions: { cost: 1 })
      expect { operation.execute(stub).data! }.to raise_error(GraphqlRbs::ResponseError, "response has no data")
    end

    it "gives an aliased __typename the type that the overrides choose" do
      kind = "query K { node(id: 1) { id kind: __typename ... on User { name } } thing { id kind: __typename } }"
      @document = kind
      expect(data(node: { __typename: "Org" }, thing: { __typename: "User" }))
        .to eq({ "node" => { "__typename" => "Org", "id" => "id", "kind" => "Org" },
                 "thing" => { "__typename" => "User", "id" => "id", "kind" => "User" } })
      expect(data["node"]).to include("__typename" => "User", "kind" => "User")
    end

    it "names the file with an unknown YAML alias" do
      File.write(File.join(@dir, "alias.yml"), "scalars: *nope\n")
      expect { GraphqlRbs::Codegen::Config.load(File.join(@dir, "alias.yml")) }
        .to raise_error(GraphqlRbs::Codegen::Error, /alias.yml: .*nope/)
    end

    it "asks to quote a sample that YAML reads as a date" do
      File.write(File.join(@dir, "date.yml"), "scalars:\n  Date: { sample: 2026-01-02 }\n")
      expect { GraphqlRbs::Codegen::Config.load(File.join(@dir, "date.yml")) }
        .to raise_error(GraphqlRbs::Codegen::Error, /class: Date; put the value in quotes/)
    end

    it "rejects a __typename the selection cannot have" do
      @document = "query K { thing { ... on User { name } ... on Org { id } } }"
      expect(data(thing: { __typename: "Org" })["thing"]).to eq({ "__typename" => "Org", "id" => "id" })
      expect { data(thing: { __typename: "Orc" }) }.to raise_error(ArgumentError, "thing cannot be a Orc")
    end

    it "rejects an override the operation does not select" do
      expect { data(users: [{ nam: "b" }]) }
        .to raise_error(ArgumentError, "the operation does not select users.0.nam; it selects name")
      expect { data(node: { __typename: "Org", name: "b" }) }.to raise_error(ArgumentError, /node.name; it selects id/)
      expect { GraphqlRbs::Testing.data(String) }.to raise_error(ArgumentError, /String is not registered/)
    end

    it "takes the sample of a scalar from the config, and asks for one it cannot guess" do
      @money = { "coder" => "GraphqlRbs::Scalars::Passthrough", "sample" => { "cents" => 5 } }
      expect(data(user: {})["user"]["money"]).to eq({ "cents" => 5 })
    end

    it "asks for one of a type that it does not know, too" do
      @money = { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => "Money" }
      expect { data(user: {}) }.to raise_error(ArgumentError, /\Agive user.money/)
    end

    it "asks for a value when a custom coder has no sample" do
      @money = { "coder" => "MoneyCoder", "type" => "String" }
      expect(data["user"]).to be_nil
      expect { data(user: {}) }
        .to raise_error(ArgumentError, "give user.money, or set scalars.Money.sample in the config")
    end
  end

  it "writes each field on a line of its own, and nothing for an object without fields" do
    types = <<~GRAPHQL
      scalar Money
      interface Node { id: ID! }
      type User implements Node { id: ID! name: String! money: [Money!] }
      type Org implements Node { id: ID! }
      type Query { node: Node! }
    GRAPHQL
    money = { "coder" => "GraphqlRbs::Scalars::Passthrough", "type" => "untyped", "sample" => [] }
    config = project(@dir, { "q.graphql" => "query Q { node { ... on User { name money } } }" }, types,
                     "testing" => "samples.rb", "scalars" => { "Money" => money })
    expect(cli("generate", "-c", config)).to eq([0, "", ""])
    expect(File.read(File.join(@dir, "samples.rb"))).to end_with(<<~RUBY)
      GraphqlRbs::Testing.register("Api::Q", {
        "node" => [:union, {
          "User" => {
            "name" => [:value, "name"],
            "money" => [:null, [:list, [:value, []]]],
          },
        }, {}],
      })
    RUBY
    expect(File.read(File.join(@dir, "gen/q.rb"))).to include(<<~RUBY.gsub(/^/, "      "))
      class Other < GraphqlRbs::Object
        #: -> void
        def initialize
          freeze
        end
    RUBY
  end

  it "writes and checks the persisted documents by the SHA-256 of DOCUMENT" do
    namespace = "Persisted#{SecureRandom.hex(4)}"
    config = project(@dir, { "user.graphql" => query }, schema, "namespace" => namespace,
                                                                "persisted_documents" => "config/persisted.json")
    expect(cli("generate", "-c", config).first).to eq(0)
    require File.join(@dir, "gen/index")
    document = Object.const_get(namespace)::UserQuery::DOCUMENT
    path = File.join(@dir, "config/persisted.json")
    expect(JSON.parse(File.read(path))).to eq({ Digest::SHA256.hexdigest(document) => document })
    expect(cli("check", "-c", config).first).to eq(0)

    File.write(path, "{}\n")
    status, out, = cli("check", "-c", config)
    expect([status, out]).to match([1, %r{\A--- config/persisted.json \(on disk\)}])
  end

  describe "the Rake tasks" do
    def rake(rakefile, *args)
      File.write(File.join(@dir, "Rakefile"), rakefile)
      Open3.capture2e({ "CONFIG" => nil, "HEADER" => nil }, RbConfig.ruby, "-I", File.expand_path("../../lib", __dir__),
                      Gem.bin_path("rake", "rake"), *args, chdir: @dir)
    end

    # In this process. Returns the exit status and what the task writes.
    def task(name, *args, **env)
      out = StringIO.new
      stub_const("ENV", ENV.to_h.except("CONFIG", "HEADER").merge(env.transform_keys(&:to_s)))
      allow(GraphqlRbs::Codegen::CLI).to(receive(:new).and_wrap_original { |create| create.call(out:, err: out) })
      Rake.with_application do
        load File.expand_path("../../lib/graphql_rbs/codegen/tasks.rb", __dir__)
        Rake::Task[name].invoke(*args)
      end
      [0, out.string]
    rescue SystemExit => e
      [e.status, out.string]
    end

    it "take the config and a header from the environment, and fail with the command" do
      expect(task("graphql_rbs:check", CONFIG: config)).to match([1, /missing: gen/])
      expect(task("graphql_rbs:generate", CONFIG: config)).to match([0, /\Awarning: /])
      expect(task("graphql_rbs:check", CONFIG: config)).to match([0, /\Awarning: /])
      expect(Dir.chdir(@dir) { task("graphql_rbs:check") }).to match([0, /\Awarning: /])
      expect(task("graphql_rbs:schema:fetch", "http://127.0.0.1:1/", CONFIG: config)).to match([1, /refused/i])
      expect(task("graphql_rbs:schema:fetch", "http://127.0.0.1:1/", CONFIG: config, HEADER: "token"))
        .to match([1, /-H expected "Name: value"/])
    end

    it "load the generator when they run" do
      main = TOPLEVEL_BINDING.receiver
      allow(main).to receive(:require).and_call_original
      task("graphql_rbs:check", CONFIG: config)
      expect(main).to have_received(:require).with("graphql_rbs/codegen")
    end

    it "are not for an app without Rails, which can load the gem all the same" do
      expect(load(File.expand_path("../../lib/graphql_rbs-codegen.rb", __dir__))).to be(true)
      expect(defined?(GraphqlRbs::Codegen::Railtie)).to be_nil
    end

    it "run the command with the project's config" do
      config
      rakefile = 'require "graphql_rbs/codegen/tasks"'
      expect(rake(rakefile, "graphql_rbs:check").last.exitstatus).to eq(1)
      expect(rake(rakefile, "graphql_rbs:generate").last.exitstatus).to eq(0)
      expect(rake(rakefile, "graphql_rbs:check").last.exitstatus).to eq(0)
      out, status = rake(rakefile, "graphql_rbs:schema:fetch[http://127.0.0.1:1/]")
      expect([status.exitstatus, out]).to match([1, /graphql-rbs: .*refused/i])
    end

    it "come with the gem in a Rails app, without loading the generator" do
      out, = rake(<<~RUBY, "-T")
        module Rails
          class Railtie
            def self.rake_tasks(&block) = block.call
          end
        end
        require "graphql_rbs-codegen"
        puts defined?(GraphqlRbs::Codegen::CLI).inspect
      RUBY
      expect(out).to start_with("nil\n").and include("rake graphql_rbs:generate", "rake graphql_rbs:schema:fetch[url]")
    end
  end

  describe "schema fetch" do
    let(:sdl) do
      <<~GRAPHQL
        type Query {
          find(by: By!, old: Int @deprecated(reason: "x")): Node
        }

        input By @oneOf {
          id: ID
          name: String
        }

        interface Entity {
          id: ID
        }

        interface Node implements Entity {
          id: ID
        }

        type User implements Entity & Node {
          id: ID
        }

        scalar Url @specifiedBy(url: "https://example.com/url")
      GRAPHQL
    end

    # Answers over HTTP like a server with the schema and returns what it received. The block may change an answer.
    def serve(sdl)
      schema = GraphQL::Schema.from_definition(sdl)
      server = TCPServer.new("127.0.0.1", 0)
      seen = []
      thread = Thread.new do
        loop do
          socket = server.accept
          head = socket.gets("\r\n\r\n")
          document = JSON.parse(socket.read(head[/^content-length: (\d+)/i, 1].to_i))["query"]
          seen << [head, document]
          answer = schema.execute(document).to_h
          body = JSON.generate(block_given? ? yield(answer) : answer)
          socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          socket.close
        end
      end
      [server, thread, seen]
    end

    it "reports what the server answers instead of its schema, and leaves the file alone" do
      server, thread, = serve(sdl) do
        { "errors" => [{ "message" => "introspection is off" }, { "message" => "sorry" }] }
      end
      output = File.join(@dir, "schema.graphql")
      expect(cli("schema", "fetch", "http://127.0.0.1:#{server.addr[1]}/", "-o", output))
        .to eq([1, "", "graphql-rbs: introspection failed: introspection is off, sorry\n"])
      expect(File).not_to exist(output)
    ensure
      thread.kill
      server.close
    end

    it "refuses an answer without a schema, and a header without a value" do
      server, thread, = serve(sdl) { { "data" => {} } }
      url = "http://127.0.0.1:#{server.addr[1]}/"
      output = File.join(@dir, "schema.json")
      expect(cli("schema", "fetch", url, "-o", output))
        .to eq([1, "", "graphql-rbs: #{url}: not the result of an introspection query, it has no __schema\n"])
      expect(File).not_to exist(output)
      expect(cli("schema", "fetch", url, "-o", output, "-H", "token"))
        .to eq([1, "", "graphql-rbs: invalid argument: -H expected \"Name: value\"\n"])
    ensure
      thread.kill
      server.close
    end

    def fetch(sdl, *args, &)
      server, thread, seen = serve(sdl, &)
      result = cli("schema", "fetch", "http://127.0.0.1:#{server.addr[1]}/", *args)
      expect(result).to eq([0, "", ""])
      seen
    ensure
      thread.kill
      server.close
    end

    it "writes all that the server tells about its schema to the config's schema file, as SDL" do
      config = project(@dir, {}, "")
      seen = fetch(sdl, "-c", config, "-H", "Authorization: bearer x", "-H", "Origin:http://localhost:3000")
      expect(seen.map(&:first)).to all(match(/^authorization: bearer x\r$/i).and(match(%r{^origin: http://localhost:3000\r$}i)))
      expect(File.read(File.join(@dir, "schema.graphql"))).to eq(GraphQL::Schema.from_definition(sdl).to_definition)
    end

    it "keeps the password of the URL out of its errors" do
      _, _, error = cli("schema", "fetch", "http://me:secret@127.0.0.1:1/", "-o", File.join(@dir, "schema.graphql"))
      expect(error).to match(%r{\Agraphql-rbs: http://127\.0\.0\.1:1/: Failed to open TCP connection})
    end

    it "writes JSON that loads as the same schema, and creates its directory" do
      output = File.join(@dir, "db", "schema.json")
      fetch(sdl, "-o", output)
      loaded = GraphqlRbs::Codegen::SchemaLoader.load(output)
      expect(loaded.to_definition).to eq(GraphQL::Schema.from_definition(sdl).to_definition)
    end

    it "does not ask an older server for what it does not know" do
      output = File.join(@dir, "schema.graphql")
      seen = fetch(sdl, "-o", output) do |answer|
        answer["data"].each_value do |type|
          next unless type.is_a?(Hash) && type.key?("fields")

          type["fields"].reject! { |field| %w[isOneOf specifiedByURL isDeprecated].include?(field["name"]) }
        end
        answer
      end
      expect(seen.last.last).not_to match(/isOneOf|specifiedByURL|(args|inputFields)\(includeDeprecated/)
      expect(File.read(output)).to include("find(by: By!): Node")
    end
  end

  it "sends exactly one field of a @oneOf input" do
    config = project(@dir, { "find.graphql" => "query Find($by: By!) { find(by: $by) }" }, <<~GRAPHQL)
      input By @oneOf { id: ID admin: Boolean }
      type Query { find(by: By!): Int }
    GRAPHQL
    expect(cli("generate", "-c", config).first).to eq(0)
    load File.join(@dir, "gen/types.rb")
    expect(Api::Types::By.new(admin: false).to_graphql).to eq({ "admin" => false })
    expect { Api::Types::By.new }.to raise_error(ArgumentError, "By takes exactly one of id, admin")
    expect { Api::Types::By.new(id: "1", admin: true) }.to raise_error(ArgumentError)
  ensure
    Object.send(:remove_const, :Api) if defined?(Api)
  end

  it "reads a schema by its absolute path" do
    config = project(@dir, { "user.graphql" => query }, schema, "schema" => File.join(@dir, "schema.graphql"))
    expect(cli("generate", "-c", config).first).to eq(0)
  end
end
