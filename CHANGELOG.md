## [Unreleased]

### Added

- A name under `scalars` can be a pattern, such as `"*ID"` for all the scalars `UserID`, `ProjectID` and so on
- `GraphqlRbs.reconnect` runs a block that subscribes again when the connection is lost or the server restarts, after a growing wait
- `StubClient#stub_events` takes exceptions among the events, and a block that answers every subscription, to test what happens when a connection is lost
- `GraphqlRbs::HTTP` and `GraphqlRbs::Faraday` publish `request.graphql_rbs` through ActiveSupport::Notifications, with the names of the operations, the status and the number of errors
- `graphql-rbs generate --watch` generates again whenever an operation, the schema or the config changes
- `GraphqlRbs::HTTP.new(url, keep_alive: seconds)` reuses connections
- `GraphqlRbs::Faraday` sends operations through a Faraday connection
- `output.rbi` in the config writes RBI files, so that Sorbet needs no experimental options
- `autoload: true` in the config makes `index.rb` load an operation when it is first used, instead of all of them at once
- Subscriptions: a generated `subscribe` yields every event, which `GraphqlRbs::HTTP` receives over Server-Sent Events
- `GraphqlRbs::WebSocket` receives subscriptions over the graphql-transport-ws protocol
- `GraphqlRbs::Upload` sends a file with `GraphqlRbs::HTTP` or `GraphqlRbs::Faraday`, as the GraphQL multipart request specification says
- `GraphqlRbs::Testing::StubClient` answers operations with registered responses in tests
- `testing` in the config writes a file from which `GraphqlRbs::Testing.data` builds response data, given only the fields a test is about
- Rake tasks `graphql_rbs:generate`, `graphql_rbs:check` and `graphql_rbs:schema:fetch`, added to Rails apps by a Railtie
- `persisted_documents` in the config writes the documents by their SHA-256, and `payload` of `GraphqlRbs::HTTP` and `GraphqlRbs::Faraday` can be overridden to send the hash
- `persisted_queries: true` of `GraphqlRbs::HTTP` and `GraphqlRbs::Faraday` sends the SHA-256 of a document, and the document only to a server that does not know it
- `graphql-rbs schema fetch` without `-o` writes to the schema file named in the config
- `graphql-rbs schema fetch` writes SDL unless the file name ends in `.json`
- Input objects with `@oneOf` take exactly one field
- `generate` and `check` warn about the deprecated fields, arguments and enum values that the operations use
- `GraphqlRbs::StreamInterrupted#code`, the code that a WebSocket server closed the connection with
- `GraphqlRbs::HTTPError#headers`, for example to read `retry-after`
- Rails can load the generated files by itself; see the README
- `persisted_queries: true` keeps the `extensions` of an overridden `payload`, and works with a graphql-ruby server that does not know persisted queries
- `client.batch(items) { |batch, item| ... }` sends the operations of all items in one request
- `GraphqlRbs.pages` loads every page of a connection
- `values` of a generated enum lists its values in the order of the schema
- `stub` of `GraphqlRbs::Testing::StubClient` takes a block that answers by the variables
- The descriptions in the schema become comments of the generated attributes, enums and input objects
- `headers:` of `GraphqlRbs::HTTP` and `GraphqlRbs::WebSocket`, and `connection_params:`, take a Hash as well as a proc

### Changed

- The classes for the types of a union or an interface are written in the order of their names, so that a schema whose types come in another order gives the same files
- A fragment that no operation uses gives a warning. It stopped `generate`, also while `--watch` waited for the operation to be written
- The types of a union or an interface share the classes of what is selected for all of them. `Node::User::Owner` is another name of `Node::Repo::Owner`. For 505 operations of a public project the files are 56 MB, they were 194 MB, and loading them takes a third of the time
- `generate` names all the fields and variables that have the same Ruby name, with their places in the documents, and says what to do. It stopped at the first
- `generate` and `check` warn about a renamed field once, with the number of other classes that rename it. A fragment gave a line for every operation that uses it
- `generate` names a scalar without a coder once, with the number of its other uses. It wrote a line for every use, which can be a thousand in a large project
- `generate` says what to write when `documents` names a directory, all operations that would be written to one file, and the syntax errors of all documents
- `GraphqlRbs::HTTP`, `GraphqlRbs::Faraday` and `GraphqlRbs::WebSocket` raise `GraphqlRbs::ConnectionError` when the network fails, with the original error as its `cause`. They raised that error itself, which could be any of nine classes without a common parent
- The message of `GraphqlRbs::HTTPError` shows the text of an HTML error page. It showed the first tags, which are the same on every page
- `GraphqlRbs::OperationError` is the parent of all errors that an operation raises
- A subscription whose connection is lost always raises `GraphqlRbs::StreamInterrupted`. It raised `EOFError`, `Errno::ECONNRESET` or `Net::ReadTimeout`, depending on the transport and on how the connection ended
- File uploads have the headers `GraphQL-Require-Preflight` and `Apollo-Require-Preflight`. Servers such as graphql-transport and Apollo Server refused them
- A file that was read before, for example by a request that failed, is sent whole. `GraphqlRbs::HTTP` sent an empty file, and `GraphqlRbs::Faraday` waited for its timeout
- Two uploads of one IO in a request raise an `ArgumentError`. The second file was sent empty
- `GraphqlRbs::Upload.new` without a `filename:` for an IO without a path raises an `ArgumentError` that asks for it
- An operation called `Upload` keeps its name when a scalar has the type `GraphqlRbs::Upload`. It became `Upload_`, which Rails could not load in production
- A misspelled coder of `GraphqlRbs::Scalars` in the config is an error of `generate` and `check`. It failed only when a response had a value for it
- A query over `GraphqlRbs::WebSocket` and a subscription over `GraphqlRbs::Faraday` raise an `ArgumentError` that names the client to use. A `NotImplementedError` passes a `rescue => e`
- `graphql-rbs check` prints the diff of the first 10 changed files and names the others. After a change to all of 2,000 files it took most of its time to print 300,000 lines
- Decoding a response is about twice as fast: error paths are built only when decoding fails. `from_h` no longer takes a path argument
- `GraphqlRbs::Scalars::ISO8601Time` decodes a time in UTC without 13 temporary objects. A response of 100 issues with one time each decodes in about 30% less time
- `==`, `hash` and pattern matching on generated objects no longer build a hash of every attribute
- A value that a scalar coder rejects, or that has another shape than the schema says, raises `GraphqlRbs::DecodeError` with its path. `UnknownTypename` and `UnknownEnumValue` are now subclasses of `DecodeError`

### Fixed

- A fragment on an interface can select `... on Node { id }` in an object that is a `Node` in some types only. `graphql-rbs` stopped with a `NoMethodError`, or Sorbet refused the generated code
- A field that is selected both on an interface and on its only type has the type of the narrower definition. The generated reader could be nilable where the included fragment is not, or `graphql-rbs` stopped with a `NoMethodError`
- A field that a fragment selects can be named after a method of `Kernel`, such as `open`, `format` or `test`. Steep and Sorbet refused the generated code
- `graphql-rbs` takes a schema that deprecates a non-null argument or input field with a default value, as the GraphQL specification allows. It stopped with "Required arguments cannot be deprecated"
- `generate` accepts an input object with fields such as `partnerID` and `partnerId`, which have the same Ruby name. The second gets a `_` and a warning, as enum values do. An operation cannot rename an input field, so such an input could not be used at all
- An operation can have the name of a fragment, as the GraphQL specification allows
- `documents` and `output` in the config take absolute paths, as `schema` does. `generate` found no documents, and wrote to a directory inside the project
- `GraphqlRbs::Scalars::ISO8601Time` sends the fraction of a second. A time such as `12:00:00.123Z` came from the server and went back to it as `12:00:00Z`
- `GraphqlRbs::HTTP` and `schema fetch` authenticate with the user and password of a URL such as `https://user:password@example.com/graphql`. They ignored them, and `GraphqlRbs::WebSocket` sent an escaped character such as `%40` as it is. The errors of `schema fetch` no longer show the password
- Generating failed with "Timeout on validation of query" when validating all operations took 3 seconds, as in a project with thousands of fragments or on a slow machine
- `graphql-rbs --help` shows the commands, and `graphql-rbs --version` the version. They showed only the options, and an error
- `graphql-rbs` names what is wrong with a schema: the line of a directive that is not defined, such as `@key`, or of a field without a type, and a JSON file that holds errors instead of a schema. It printed a backtrace
- `graphql-rbs` warns about a scalar in the config that the schema does not have, such as a misspelled one, and refuses `-H` without a value. It ignored both
- A response such as `{"errors":"Invalid API key"}` or `{"data":[]}`, which is not a GraphQL response, raises `GraphqlRbs::HTTPError` with its status and body. It raised a `NoMethodError`, a `KeyError` or a `TypeError`
- `GraphqlRbs::WebSocket` raises `StreamInterrupted` for a message that is not one of the protocol. It raised a `NoMethodError`, a `TypeError` or a `JSON::ParserError`, and an `error` message without errors looked like the end of the subscription
- The message and the body of `GraphqlRbs::HTTPError` are in UTF-8. They were in binary, so that a log message with an error page in Japanese raised `Encoding::CompatibilityError`
- A field, an alias or a variable named `_1` to `_9` is generated as `_1_` to `_9_`. Ruby reserves these names, and the generator stopped
- A misspelled key in the config, such as `enum_unkown: raise`, is an error. It was ignored, and the setting kept its default
- `graphql-rbs` prints one line, not a backtrace, for a config that is missing, is not valid YAML, or has a value of the wrong kind, and for files it cannot read or write
- An `EOFError` raised in the block of `subscribe` reaches the caller. `Net::HTTP` could take it for the end of the response, and `StreamInterrupted` was raised instead
- `to_json` of a generated object or enum writes its values. `JSON.generate` wrote text like `#<GitHubClient::ActorQuery::Data>`, and ActiveSupport wrote an enum as `{"value":"OPEN","unknown":false}`
- A response of `GraphqlRbs::HTTP` that was cut off within its body raises `EOFError`. It raised an `HTTPError` with status 200
- `graphql-rbs schema fetch` keeps deprecated arguments and input fields. An operation that uses one was refused as invalid
- `graphql-rbs schema fetch` prints one line, not a backtrace, when the server cannot be reached or refuses the request
- `graphql-rbs schema fetch` creates the directory of the schema file. It raised `Errno::ENOENT`
- `schema` in the config may be an absolute path
- A variable whose scalar is an array in Ruby, such as a range sent as `"1..2"`, is encoded as a whole. The coder used to receive each element
- An enum whose values differ only in case, such as `created_asc` and `CREATED_ASC` in GitLab's schema, no longer stops the generator. The value that is not spelled like its constant gets a trailing underscore
- `graphql_rbs-codegen` needs graphql 2.5.3. With an older one it accepted operations whose selections cannot merge
- Types or fragments whose names differ only in the case of the first letter are an error. They were generated as one class
- `OPERATION_NAME` is the name written in the document. An operation such as `query getUser` was sent as `GetUser`, which servers reject
- Fields are nullable when a selection under `@include` or `@skip` is merged with one that is always present. Decoding such a response raised `DecodeError`. A fragment whose object can appear without the fragment's fields is now an error
- A fragment can spread, in a nested selection, a fragment that sorts after it. Loading the generated code raised `NameError`
- `__typename @include(...)` in the operation no longer keeps the generator from adding the unconditional `__typename` it decodes by
- Selections that the GraphQL spec forbids but graphql-ruby only warns about are errors
- Operations, fragments, enums, inputs and enum values named like `String` or `Time` get a trailing underscore, so the generated code type-checks
- `# steep:ignore` appears only where Steep needs it
- `GraphqlRbs::HTTP.new` raises `ArgumentError` for a URL that is not HTTP or HTTPS, such as `localhost:3000/graphql`
- `GraphqlRbs::HTTP` connects to IPv6 literal URLs such as `http://[::1]/graphql`
- Errors and warnings name the right line with graphql-ruby 2.5.3 to 2.6.11 when a file has text that is not ASCII, such as a comment in Japanese
- `graphql-rbs` reads its files as UTF-8 when the locale's encoding is not UTF-8

## [0.1.0] - 2026-12-20

- Initial release
