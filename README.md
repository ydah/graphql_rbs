# graphql_rbs

graphql_rbs generates a typed Ruby GraphQL client from your `.graphql` operations. The generated code type-checks with both Steep and Sorbet:

- Ruby classes carry Sorbet's RBS comments (`#: String`).
- Matching `.rbs` files describe the same classes for Steep.

Both come from one intermediate representation, so they cannot drift apart.

The project ships two gems:

| Gem | Purpose | Dependencies |
|---|---|---|
| `graphql_rbs` | Runtime the generated code calls: base classes, `Net::HTTP` client, scalar coders | Ruby standard library only |
| `graphql_rbs-codegen` | The `graphql-rbs` command that validates operations and writes the code | `graphql`, `rbs`, and the same version of `graphql_rbs` |

Production only needs `graphql_rbs`.

## Installation

```ruby
# Gemfile
gem "graphql_rbs"
gem "graphql_rbs-codegen", group: :development
```

## Usage

### 1. Write a config file

```yaml
# graphql_rbs.yml
schema: schema/github.graphql        # SDL, or an introspection result ending in .json
documents:
  - app/graphql/github/**/*.graphql
namespace: GitHubClient              # required
output:
  ruby: generated/github_client      # in Rails, not in a directory that it autoloads; see Call the generated code
  rbs: sig/generated/github_client
  rbi: sorbet/rbi/github_client      # optional; see Sorbet
autoload: true                       # optional; load an operation when it is first used. See Call the generated code
sorbet_sigil: "true"                 # the `# typed:` sigil of generated Ruby files; "ignore" when output.rbi is set
enum_unknown: value                  # value (default) or raise
persisted_documents: config/persisted.json   # optional; see Persisted documents
testing: spec/support/github_client.rb       # optional; see Test code that calls an operation
scalars:
  DateTime: { coder: "GraphqlRbs::Scalars::ISO8601Time", type: "Time" }
  URI: { coder: "GraphqlRbs::Scalars::Passthrough", type: "String" }
```

A misspelled key is an error, so that no setting is silently left at its default.

Every custom scalar that an operation uses needs a coder. The generator stops on a scalar without one instead of typing it as `untyped`. A quoted name with `*` stands for every custom scalar that it matches and that has no entry of its own:

```yaml
scalars:
  "*ID": { coder: "GraphqlRbs::Scalars::Passthrough", type: "String" }   # UserID, ProjectID, ...
```

The runtime includes these coders. Each one loads the library it needs on first use.

| Coder | Ruby type |
|---|---|
| `GraphqlRbs::Scalars::ISO8601Time` | `Time`, with the fraction of a second if there is one |
| `GraphqlRbs::Scalars::ISO8601Date` | `Date` |
| `GraphqlRbs::Scalars::BigDecimal` | `BigDecimal` (add `bigdecimal` to your Gemfile on Ruby 3.4 and later) |
| `GraphqlRbs::Scalars::Passthrough` | the JSON value as is |

A coder of your own is any class with `self.decode(json_value)` and `self.encode(value)`. For Steep, write signatures of the class and of the type it decodes to, as for the rest of your code.

### 2. Generate, and check in CI

```sh
bundle exec graphql-rbs generate        # writes the files
bundle exec graphql-rbs generate --watch   # writes them again whenever an operation, the schema or the config changes
bundle exec graphql-rbs check           # exits 1 when files are out of date, with the diff of the first 10
bundle exec graphql-rbs schema fetch https://api.github.com/graphql \
  -H "Authorization: bearer $GITHUB_TOKEN"
```

`generate` validates every operation against the schema and reports errors as `file:line:column: message`. The output is deterministic: the same inputs always produce the same bytes.

Both commands also print a warning for every deprecated field, argument and enum value in your operations, with the reason from the schema, and for every fragment that no operation uses. Run `schema fetch` and `check` regularly to hear about them before the server removes them.

`schema fetch` writes to the `schema` file named in the config, or to the path after `-o`: JSON when the name ends in `.json`, SDL otherwise. A server that only runs persisted documents refuses it; write the schema to a file on the server instead, with graphql-ruby's `AppSchema.to_definition` for example. It asks for deprecated arguments, `@oneOf` and the other newer parts of introspection when the server knows them.

While you work on operations, let `--watch` run in a terminal of its own, or in the `Procfile.dev` of a Rails app. It reports mistakes in an operation and goes on. It loads the schema only once, which is most of the work: with a schema of 4.4 MB and 40 operations, generating again took 0.04 seconds instead of 0.9 in our measurement.

In a Rails app the codegen gem adds the same commands as Rake tasks. Elsewhere, put `require "graphql_rbs/codegen/tasks"` in the Rakefile.

```sh
bin/rails graphql_rbs:generate
bin/rails graphql_rbs:check
bin/rails "graphql_rbs:schema:fetch[https://api.github.com/graphql]" HEADER="Authorization: bearer $GITHUB_TOKEN"
```

For a config file other than `graphql_rbs.yml`, pass `-c PATH` to the commands, or set `CONFIG` for the Rake tasks.

### 3. Call the generated code

Load the generated code through its `index.rb`:

```ruby
require_relative "generated/github_client/index"
```

It loads every operation, which took 360 ms and 86 MB for 1,000 operations in our measurement. With `autoload: true` in the config it loads each one when it is first used, which suits tests, consoles and command-line tools. A server that forks can load them all before it does, so that its processes share the memory: `GitHubClient.constants.each { |name| GitHubClient.const_get(name) }`.

A Rails app can load the files by itself instead. In development it then loads only the operations it uses, and takes new code without a restart. Give the directory the name that Rails expects for the namespace, and leave out `index.rb`:

```yaml
output:
  ruby: app/clients/git_hub_client     # GitHubClient
```

```ruby
# config/initializers/github_client.rb
Rails.autoloaders.main.ignore(Rails.root.join("app/clients/git_hub_client/index.rb"))
```

`bin/rails zeitwerk:check` names an operation that needs an inflection, such as `HTMLPage`, or `String_`, which `generate` warns that it renamed. Scalar coders may live in `app` too. If you use `index.rb` in a Rails app, keep the files out of `app`, and out of `lib` unless `config.autoload_lib` ignores their directory. Otherwise the app does not boot in production.

Then call an operation:

```graphql
query ActorQuery($id: ID!) {
  actor(id: $id) {
    ... on User { ...UserFields role joinedAt }
    ... on Bot { id name owner { ...UserFields } }
  }
}
fragment UserFields on User { id name }
```

```ruby
client = GraphqlRbs::HTTP.new("https://example.com/graphql",
                              headers: -> { { "Authorization" => "Bearer #{token}" } })

result = GitHubClient::ActorQuery.execute(client, id: "1")
case (actor = result.data!.actor)
when GitHubClient::ActorQuery::Actor::User then actor.role == GitHubClient::Types::Role::ADMIN
when GitHubClient::ActorQuery::Actor::Bot then actor.owner&.name
when nil then :not_found
end
```

The generated code follows these rules:

- Each operation becomes a class with `execute`. Its variables become keyword arguments.
- `result.data` may be nil, and `result.errors` holds the GraphQL errors. `data!` raises `GraphqlRbs::ResponseError` when there are errors or no data.
- A union or interface selection becomes one class per concrete type you selected fields on, plus `Other` for any remaining types. What you select for all of them has one class, which each of them has a constant for.
- The schema's descriptions of fields, enum values, enums and input objects become comments in the Ruby, RBS and RBI files, where editors look for them. `check` therefore also reports a description that changed in the schema.
- Enums are classes with constants. A value added on the server after generation decodes to an instance with `unknown?` true, unless you set `enum_unknown: raise`.
- A named fragment becomes a module under `<namespace>::Fragments`, so methods can accept any object that selected it:

  ```ruby
  #: (GitHubClient::Fragments::UserFields user) -> String
  def display_name(user) = "#{user.name} (#{user.id})"
  ```

- Results are frozen value objects with `==`, `to_h`, and pattern matching. `<Operation>::Data.from_h(hash)` builds one from a hash, which is useful in tests. A missing non-null field, or a value a scalar coder rejects, raises `GraphqlRbs::DecodeError` with its path, such as `actor.owner.name`.
- `to_json` writes the attributes under their Ruby names, and an enum as its value.
- `<Enum>.decode("OPEN")` turns text, such as a request parameter, into the enum. Check `unknown?` on the result.
- `<Enum>.values` lists the values that the schema had at generation, in its order, for example for the options of a form.
- A nullable variable or input field accepts nil to omit it, or `GraphqlRbs::NULL` to send an explicit `null`.
- An input object with `@oneOf` raises an `ArgumentError` unless exactly one of its fields is given.
- A field whose Ruby name clashes with a method every object has (`hash`, `class`, `then`, ...) or with a Ruby keyword gets a trailing underscore (`hash_`). The generator prints a warning when it does this. So does an enum value that differs from another one only in case, such as GitLab's `created_asc` next to `CREATED_ASC`.

`GraphqlRbs.pages` loads a connection page by page. Its block gets the cursor to load after, and returns the connection, which has to select `pageInfo { hasNextPage endCursor }`:

```ruby
pages = GraphqlRbs.pages do |after|
  GitHubClient::RepositoryIssues.execute(client, owner: "ruby", name: "ruby", after: after).data!.repository&.issues
end
pages.each { |issues| import(issues.nodes) }
```

It returns an `Enumerator` that sends a request only when the next page is needed, so `pages.first(3)` sends three.

The connections of graphql-ruby may hold nulls, and `nodes` may be null itself, so typed code needs `(issues.nodes || []).compact`. If the server is yours, call `edges_nullable(false)`, `edge_nullable(false)` and `node_nullable(false)` in the base class of its connection types, and `nodes` becomes a plain `Array`. Keep `node_nullable` if `authorized?` hides single nodes, since a null then fails the whole list.

`GraphqlRbs::HTTP` sends one POST per operation and calls the `headers` proc on every request, so a token can rotate. Headers that never change can be a Hash instead. A user and a password in the URL are sent as HTTP Basic authentication, unless `headers` has an `Authorization`. It does not retry. By default it opens a connection for every request; pass `keep_alive: 5` to reuse connections that have been idle for at most 5 seconds, which saves the TCP and TLS handshakes. Connections idle for longer are closed when a later request ends. Choose a number below the server's own idle timeout: a request the server drops while closing the connection raises an error. The client is safe to share between threads and across `fork`.

A response that is not a GraphQL response raises `GraphqlRbs::HTTPError` with its `status`, `body` and `headers`, whose names are in lower case. For example, to wait as long as a rate limit asks:

```ruby
rescue GraphqlRbs::HTTPError => e
  raise unless [403, 429].include?(e.status) && (seconds = e.headers["retry-after"])
  retry_job(wait: Integer(seconds))
```

A network that fails raises `GraphqlRbs::ConnectionError`, whose `cause` is the error of the standard library, such as `Errno::ECONNREFUSED` or `Net::ReadTimeout`. The server may have run the operation all the same, so think twice before you send a mutation again. These two, `ResponseError`, `DecodeError` and `StreamInterrupted` are all a `GraphqlRbs::OperationError`:

```ruby
def open_issues
  GitHubClient::OpenIssues.execute(client, owner: "ruby").data!
rescue GraphqlRbs::OperationError => e
  Rails.logger.warn("GitHub: #{e.class}: #{e.message}")
  nil
end
```

When ActiveSupport::Notifications is loaded, as in Rails, `HTTP` and `Faraday` publish `request.graphql_rbs` for every request, for logs and metrics:

```ruby
ActiveSupport::Notifications.subscribe("request.graphql_rbs") do |event|
  Rails.logger.info("#{event.payload[:operations].join(", ")}: #{event.payload[:status]} in #{event.duration.round} ms")
end
```

Its payload has the names of the `operations` (several for a [batch](#batches)), the HTTP `status`, and the number of GraphQL `errors` in the response. A request that raised, such as a `ConnectionError`, has the `exception` of ActiveSupport too, and lacks what it did not get to. Documents and variables are not in it. Subscriptions publish nothing.

To use Faraday's middleware and adapters, pass a connection whose URL is the endpoint:

```ruby
connection = Faraday.new("https://api.github.com/graphql") { |f| f.request(:authorization, "Bearer", -> { token }) }
client = GraphqlRbs::Faraday.new(connection)
```

The middleware sees Faraday's own errors, such as `Faraday::ConnectionFailed`, and your code gets a `GraphqlRbs::ConnectionError` with that error as its `cause`. Leave out `response :raise_error`: it raises Faraday's errors for a status that `HTTPError` stands for, and also when the body holds GraphQL errors. faraday-retry does not retry a `POST` unless its `methods:` option includes `:post`, and then it also sends mutations again.

For any other transport, subclass `GraphqlRbs::Client` and implement `post(document, operation_name, variables)`.

#### Batches

`batch` sends the operations for all items of a list in one request, and returns what the block returns for each, in order:

```ruby
users = client.batch(ids) do |batch, id|
  GitHubClient::UserQuery.execute(batch, id: id).data!.user
end
```

Execute the operations with the client that the block gets, not with your own. The server has to accept an array of operations: [graphql-transport](https://github.com/ydah/graphql-transport) does with `max_batch_size:`, and Apollo Server with `allowBatchedHttpRequests`. For more items than it takes at once, use `ids.each_slice(50).flat_map { |slice| client.batch(slice) { ... } }`. A server that refuses the batch raises an `HTTPError`. A batch can have [files](#file-uploads) if the server takes them there, as graphql-transport does.

A block may execute a second operation with the result of the first: the second ones go together in another request. When a request fails, `execute` raises in every block that waits for it. An error that a block does not rescue ends the whole batch: it is raised in the other blocks too, whose operations are not sent any more. So use `data` instead of `data!` to go on after GraphQL errors.

The blocks take turns, each in a fiber of its own:

- Do not execute an operation inside a database transaction. By default all blocks in Rails share one connection, and so one transaction. Collect the results, and write them after the batch.
- Leave a block with `next`. `break`, `return` and `throw` raise an error.
- With `isolation_level = :fiber` in Rails, read `Current.user` and the like before the batch.
- In a server that runs requests in fibers, such as Falcon, what else a block waits for, such as a query, holds up the other requests of the process.

`GraphqlRbs::HTTP` and `GraphqlRbs::Faraday` send batches, without calling their `post`. Any other client, such as `StubClient` in tests, sends the operations one after another, but its blocks take turns in the same way.

#### File uploads

`GraphqlRbs::HTTP` and `GraphqlRbs::Faraday` send files to servers that implement the [GraphQL multipart request specification](https://github.com/jaydenseric/graphql-multipart-request-spec). Map the server's upload scalar to `GraphqlRbs::Upload`:

```yaml
scalars:
  Upload: { coder: "GraphqlRbs::Scalars::Passthrough", type: "GraphqlRbs::Upload" }
```

```ruby
File.open("cat.png", "rb") do |file|
  GitHubClient::AddImage.execute(client, image: GraphqlRbs::Upload.new(file, content_type: "image/png"))
end
```

Give `filename:` for an IO without a path, such as a `StringIO`. Every request sends the whole file from its start, whatever was read of it before. Put `f.request :retry` of faraday-retry before `f.request :multipart`, or it sends an empty file the second time. The request has the headers `GraphQL-Require-Preflight` and `Apollo-Require-Preflight`, which graphql-transport and Apollo Server ask for. If your server asks for another one, set it in `headers`. A Faraday connection needs the faraday-multipart gem and its middleware, `f.request :multipart`.

#### Subscriptions

A subscription gets a `subscribe` method that yields a `Result` per event. `GraphqlRbs::HTTP` receives them over Server-Sent Events, from any server that implements the "distinct connections mode" of the [graphql-sse protocol](https://github.com/enisdenjo/graphql-sse/blob/master/PROTOCOL.md), such as [graphql-transport](https://github.com/ydah/graphql-transport):

```ruby
client = GraphqlRbs::HTTP.new("https://example.com/graphql/stream", timeout: 60)

GitHubClient::PostUpdated.subscribe(client, id: "1") do |result|
  puts result.data!.post_updated.post.title
end
```

`subscribe` blocks until the server completes the subscription; `break` ends it earlier. If the connection is lost first, or the server sends nothing for `timeout` seconds, it raises `GraphqlRbs::StreamInterrupted`, whose `cause` is the network error if there was one. A server that cannot be reached at all raises `GraphqlRbs::ConnectionError`. Set `timeout` above the server's keep-alive interval. `GraphqlRbs::Faraday` does not support subscriptions. For another transport, implement `stream` in your `Client`.

For a server that sends them over WebSocket with the [graphql-transport-ws protocol](https://github.com/enisdenjo/graphql-ws/blob/master/PROTOCOL.md), add `websocket-driver` to your Gemfile and pass a `GraphqlRbs::WebSocket` to `subscribe` instead. It only runs subscriptions, so keep a `GraphqlRbs::HTTP` for queries and mutations:

```ruby
client = GraphqlRbs::WebSocket.new("wss://example.com/graphql/ws", timeout: 60, connection_params: -> { { token: token } })
```

`connection_params` is what the server receives with `connection_init`, and like `headers` it can be a Hash or a proc. A server that refuses the client closes the connection, so `subscribe` raises `StreamInterrupted` for that too. Its `code` is the WebSocket close code, such as 4403 for "Forbidden" (`nil` when the connection was lost without one). Look at it before you subscribe again. Every subscription opens a connection of its own. While your block runs, the client does not answer the server's pings, and a server may close the connection for that, so hand slow work to a queue or another thread.

`subscribe` does not connect again by itself, because the events sent meanwhile are lost. In a process that has to go on, such as a worker, load the current state again and subscribe again in `GraphqlRbs.reconnect`:

```ruby
GraphqlRbs.reconnect do |error|
  logger.warn("posts: #{error.message}") if error # nil the first time
  import(GitHubClient::Post.execute(http, id: "1").data!.post)
  GitHubClient::PostUpdated.subscribe(client, id: "1") { |result| import(result.data!.post_updated.post) }
end
```

It runs the block again when the connection is lost, the server cannot be reached or restarts, or the status is 408, 429 or 5xx. It waits for up to a second first, then up to twice as long every time, but no more than `max_wait: 30` seconds. An error that would only come again, such as a refused token (4403 or 401), is raised, and so is whatever else your block raises. When the server completes the subscription, `reconnect` returns.

An event between the query and the subscription is still missed. If that matters, let the server send the current state as the first event of the subscription. In graphql-ruby, that is what the `subscribe` method of the subscription class returns.

In a Rails app, start such a process with a rake task that depends on `:environment`, and not with `bin/rails runner`. The runner treats the whole script as one request, whose query cache goes on returning what it read first, although another process has changed the row. Let each event be a request of its own, so that it gives its database connection back and starts with a fresh `Current`:

```ruby
GitHubClient::PostUpdated.subscribe(client, id: "1") do |result|
  Rails.application.executor.wrap { import(result.data!.post_updated.post) }
end
```

In tests, `client.stub_events(GitHubClient::PostUpdated, { data: first }, { data: second })` registers what `subscribe` yields. An exception among the events is raised at its place, and a block answers every subscription anew. Together they test what your code does when the connection is lost. Pass `max_wait: 0` to `reconnect` there:

```ruby
lost = GraphqlRbs::StreamInterrupted.new("the connection was lost")
answers = [[{ data: first }, lost], [{ data: second }]]
client.stub_events(GitHubClient::PostUpdated) { |variables| answers.shift }
```

#### Persisted documents

With `persisted_documents` set, `generate` also writes a JSON object that maps the SHA-256 of each operation's document to the document, and `check` compares it. Register that file with your server; [graphql-transport](https://github.com/ydah/graphql-transport) takes it as `persisted_documents:`.

`persisted_queries: true` then makes the client send the SHA-256 in place of the document:

```ruby
client = GraphqlRbs::HTTP.new("https://example.com/graphql", persisted_queries: true)
client = GraphqlRbs::Faraday.new(connection, persisted_queries: true)
```

It does so in the form of Apollo's [automatic persisted queries](https://www.apollographql.com/docs/apollo-server/performance/apq), so it also works without that file, with a server that remembers the documents it gets. When the server does not know a document, the client sends the request again with the document, and it stops asking a server that does not support persisted queries, if the server says so as Apollo Server or graphql-ruby does. A request with files has both the SHA-256 and the document, because some files, such as pipes, can be read only once. Subscriptions always send the document.

For a server that wants another shape, override `payload`, which `HTTP` and `Faraday` share:

```ruby
class PersistedHTTP < GraphqlRbs::HTTP
  private

  def payload(document, operation_name, variables)
    { "documentId" => "sha256:#{Digest::SHA256.hexdigest(document)}", "operationName" => operation_name,
      "variables" => variables }
  end
end
```

### 4. Test code that calls an operation

`GraphqlRbs::Testing::StubClient` answers with the responses you register:

```ruby
require "graphql_rbs/testing"

client = GraphqlRbs::Testing::StubClient.new # the generated code has to be loaded too, through its index.rb
client.stub(GitHubClient::ActorQuery, data: { actor: { __typename: "Bot", id: "1", name: "ci", owner: nil } })

GitHubClient::ActorQuery.execute(client, id: "1").data!.actor
client.calls(GitHubClient::ActorQuery) # => [{ "id" => "1" }]
```

`stub` also takes `errors:` and `extensions:`. To answer by the variables, for example with several pages, give a block that returns these keywords as a hash: `client.stub(GitHubClient::ActorQuery) { |variables| { data: actors.fetch(variables["id"]) } }`. A block may also raise, to test what your code does when the network fails: `client.stub(GitHubClient::ActorQuery) { raise GraphqlRbs::ConnectionError }`. It raises `GraphqlRbs::DecodeError` when the operation cannot decode the data, so a fixture that no longer matches the operation fails where it is written. Calling an operation without a response raises an `ArgumentError`.

With `testing` set, `generate` also writes a file from which `GraphqlRbs::Testing.data` builds response data. Name only the fields the test is about:

```ruby
require "support/github_client"

data = GraphqlRbs::Testing.data(GitHubClient::ActorQuery, actor: { __typename: "Bot", name: "ci" })
# => { "actor" => { "__typename" => "Bot", "name" => "ci", "id" => "id", "owner" => nil } }
client.stub(GitHubClient::ActorQuery, data: data)
```

Other non-null fields get a sample value: the field's own key for a `String` or an `ID`, `1`, `1.0`, `true`, or the first value of an enum. A nullable field is nil and a list is empty unless you give them; `actor: {}` is enough to get an actor. `__typename` picks the type of a union or an interface. A field that the operation does not select raises an `ArgumentError`. For a scalar with a coder of your own, put a JSON value in the config:

```yaml
scalars:
  Money: { coder: "MoneyCoder", type: "Money", sample: "1.00 USD" }
```

#### Test a schema of your own

If the server is in the same Ruby application, run the operations against its schema without HTTP. Tests of the server then read results through typed classes, and `generate` finds a misspelled field before they run:

```ruby
class SchemaClient < GraphqlRbs::Client
  def initialize(schema, context = {})
    super()
    @schema = schema
    @context = context
  end

  def post(document, operation_name, variables)
    @schema.execute(document, operation_name:, variables:, context: @context).to_h
  end
end

client = SchemaClient.new(AppSchema, { current_user: user })
expect(AppClient::PostQuery.execute(client, id: post.id.to_s).data!.post&.title).to eq("Hello")
```

Point `schema` in the config at a file with `AppSchema.to_definition`. An exception in a resolver reaches the test as it is. Subscriptions do not work with this client.

## Type checking

### Sorbet

Sorbet can take the generated types from RBI files or from the RBS comments in the generated Ruby files.

RBI files need no Sorbet options. Set `output.rbi` to a directory that Sorbet reads. The generated Ruby files then become `# typed: ignore`, so that Sorbet reads the RBI files only. The files declare signatures without `sorbet-runtime`, which your app does not need for them.

The RBS comments need these two options. Without them, every generated type is `T.untyped`.

```
# sorbet/config
--parser=prism
--enable-experimental-rbs-comments
```

Sorbet's RBS comment support is experimental. Pin the `sorbet-static` version. The runtime ships its types for Sorbet in `rbi/graphql_rbs.rbi`.

### Steep

Add the generated signatures to your Steepfile:

```ruby
target :app do
  signature "sig"            # includes sig/generated/github_client
  check "app", "lib"
  library "graphql_rbs"        # the runtime's signatures, and the standard libraries they need
end
```

Leave the generated Ruby files out of `check`: their signatures are all that Steep needs to check your code. Under `Steep::Diagnostic::Ruby.strict` it would report `UnexpectedSuper` for the fragment modules among them.

## Supported versions

| Component | Versions tested |
|---|---|
| Ruby | 3.3, 3.4, 4.0, 4.1 |
| graphql (generator only) | 2.5.3 and the latest 2.6 (gemspec allows `>= 2.5.3, < 3`) |
| rbs (generator only) | 4.0.0 and 4.4.0 (gemspec allows `~> 4.0`) |
| Steep | 2.2.0 |
| sorbet-static | 0.6.13798. CI pins this version, and a weekly job also runs the latest version, with the latest of the other gems |

## Limitations

- `@defer` and `@stream` are not supported.
- Every operation must have a name.
- A fragment module declares only the fields that apply to every type the fragment can match. Fields under a narrower type condition, or under `@include`/`@skip`, still appear on the generated classes.

## Development

```sh
bin/setup
bundle exec rake               # specs and RuboCop
bundle exec rake typecheck     # regenerates every case under test/typecheck/cases and runs Steep, Sorbet and good.rb
bundle exec rake fuzz          # checks clients for random schemas against graphql-ruby; SEEDS=1..200 chooses them
bundle exec rake real_schema   # downloads GitHub's public schema and checks test/real_schema
bundle exec ruby benchmark/decode.rb   # times decoding a response; pass other checkouts' lib directories to compare
```

Each typecheck case contains:

- a schema and operations;
- the expected generated files;
- `good.rb`, which must type-check cleanly and run;
- `bad.rb`, whose errors must match `expected_errors.yml` line by line.

The design document is in `docs/design.md`.

## License

MIT. See [LICENSE.txt](LICENSE.txt).
