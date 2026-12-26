# typed: strict
# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "zlib"

module GraphqlRbs
  # Subclass it and implement post to send operations another way. The private methods are there for clients that talk
  # GraphQL over HTTP.
  class Client
    HEADERS = {
      "Content-Type" => "application/json", "Accept" => "application/graphql-response+json, application/json"
    }.freeze #: Hash[String, String]
    # Servers refuse a multipart request without one of these, because a form on any web site can send one.
    UPLOAD_HEADERS = {
      "GraphQL-Require-Preflight" => "true", "Apollo-Require-Preflight" => "true"
    }.freeze #: Hash[String, String]

    # What the standard library raises for a connection that fails, or that carries something else than HTTP.
    NETWORK_ERRORS = [
      IOError, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError,
      Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Zlib::Error
    ].freeze #: Array[singleton(StandardError)]

    # persisted_queries sends the SHA-256 of a document first, and the document only to a server that does not know it.
    #: (?persisted_queries: bool) -> void
    def initialize(persisted_queries: false)
      @persisted_queries = persisted_queries
    end

    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      raise NotImplementedError, "#{self.class}#post"
    end

    # Yields every response of a subscription, and returns when the server completes it.
    #: (
    #|   String document, String operation_name, Hash[String, untyped] variables
    #| ) { (Hash[String, untyped]) -> void } -> void
    def stream(document, operation_name, variables, &)
      raise NotImplementedError, "#{self.class}#stream"
    end

    # Returns what the block returns for every item. HTTP and Faraday send the operations that the blocks execute with
    # the client they get in one request. Here they go to post one by one, but the blocks take turns in the same way.
    #: [T, R] (Enumerable[T] items) { (Client, T) -> R } -> Array[R]
    def batch(items, &block)
      rounds = Rounds.new(lambda do |calls|
        calls.map do |document, operation_name, variables|
          post(document, operation_name, variables)
        rescue StandardError => e
          e
        end
      end)
      client = Batched.new(->(document, name, variables) { rounds.ask([document, name, variables]) })
      rounds.run(items) { |item| block.call(client, item) }
    end

    # What batch gives to its blocks.
    class Batched < Client
      #: (^(String, String, Hash[String, untyped]) -> Hash[String, untyped] post) -> void
      def initialize(post)
        super()
        @post = post
      end

      #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
      def post(document, operation_name, variables) = @post.call(document, operation_name, variables)
    end
    private_constant :Batched

    private

    # A batch that sends the payloads of a round together. The block transfers them.
    #: [T, R] (
    #|   Enumerable[T] items, ^(Client, T) -> R receiver
    #| ) { (Array[Hash[String, untyped]]) -> [Integer, String, Hash[String, String]] } -> Array[R]
    def batched(items, receiver, &)
      rounds = Rounds.new(lambda do |payloads|
        deliver(payloads, &)
      rescue StandardError => e
        Array.new(payloads.size, e)
      end)
      client = Batched.new(lambda do |document, operation_name, variables|
        exchange(payload(document, operation_name, variables)) { |payload| rounds.ask(payload) }
      end)
      rounds.run(items) { |item| receiver.call(client, item) }
    end

    # Returns the response to a payload, or the responses to an array of them. The block transfers it. Publishes an
    # event when ActiveSupport::Notifications is loaded.
    #: (untyped payload) { (untyped) -> [Integer, String, Hash[String, String]] } -> untyped
    def deliver(payload, &)
      one = payload.is_a?(Hash)
      payloads = one ? [payload] : payload #: Array[Hash[String, untyped]]
      instrument({ operations: payloads.map { |sent| sent["operationName"] } }) do |event|
        status, body, headers = yield(payload)
        event[:status] = status
        next parse(status, body, headers).tap { |response| event[:errors] = (response["errors"] || []).size } if one

        parse_batch(payloads.size, status, body, headers).tap do |responses|
          event[:errors] = responses.sum { |response| (response["errors"] || []).size }
        end
      end
    end

    #: (Hash[Symbol, untyped] event) { (Hash[Symbol, untyped]) -> untyped } -> untyped
    def instrument(event, &)
      return yield(event) unless defined?(::ActiveSupport::Notifications)

      ::ActiveSupport::Notifications.instrument("request.graphql_rbs", event, &)
    end

    #: (Integer size, Integer status, String body, Hash[String, String] headers) -> Array[Hash[String, untyped]]
    def parse_batch(size, status, body, headers)
      json = parse_json(body)
      return json if json.is_a?(Array) && json.size == size && json.all? { |response| graphql?(response) }

      raise HTTPError.new(status, body, headers)
    end

    #: [T] () { () -> T } -> T
    def connecting(&)
      yield
    rescue *NETWORK_ERRORS => e
      raise ConnectionError, e.message
    end

    # For stream: raises StreamInterrupted when the connection fails while its block runs. The block gets a proc to call
    # with every response. An error that the caller's own block raises there stays as it is, although Net::HTTP takes an
    # EOFError for the end of the response.
    #: (String operation_name, ^(Hash[String, untyped]) -> void) { (^(Hash[String, untyped]) -> void) -> void } -> void
    def interruptible(operation_name, receiver, &)
      failure = nil #: StandardError?
      yield(lambda do |response|
        receiver.call(response)
      rescue StandardError => e
        failure = e
        raise
      end)
    rescue *NETWORK_ERRORS, StreamInterrupted => e
      raise failure if failure
      raise if e.is_a?(StreamInterrupted)

      raise StreamInterrupted, "the connection of #{operation_name} was lost: #{e.message}"
    end

    # What a browser or curl sends for a URL with a user and a password.
    #: (URI::Generic uri) -> Hash[String, String]
    def credentials(uri)
      userinfo = uri.userinfo or return {}
      decoder = URI #: untyped # Sorbet does not know the method
      { "Authorization" => "Basic #{[decoder.decode_uri_component(userinfo)].pack("m0")}" }
    end

    # The request body. Override it for a server that takes another shape, such as persisted documents.
    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def payload(document, operation_name, variables)
      { "query" => document, "operationName" => operation_name, "variables" => variables }
    end

    # Yields the payloads to send, in the form of Apollo's automatic persisted queries if the client uses them. The
    # block returns the response. A server that answers with one of these two errors has not run the operation.
    #: (Hash[String, untyped] payload) { (Hash[String, untyped]) -> Hash[String, untyped] } -> Hash[String, untyped]
    def exchange(payload, &)
      return yield(payload) unless @persisted_queries && (document = payload["query"])

      persisted = { "version" => 1, "sha256Hash" => Digest::SHA256.hexdigest(document) }
      named = payload.merge("extensions" => { **payload["extensions"].to_h, "persistedQuery" => persisted })
      return yield(named) if form(payload) # some files can be read only once

      response = yield(named.except("query"))
      case (response["errors"] || []).first&.fetch("message")
      when "PersistedQueryNotFound" then yield(named)
      when "PersistedQueryNotSupported", "No query string was present" # the latter from graphql-ruby on its own
        @persisted_queries = false
        yield(payload)
      else response
      end
    end

    # The fields of the GraphQL multipart request specification, in order, or nil when there is no file to send.
    #: (Hash[String, untyped] | Array[Hash[String, untyped]] payload) -> Hash[String, String | Upload]?
    def form(payload)
      paths = {} #: Hash[Upload, Array[String]]
      operations = take_uploads(payload, [], paths.compare_by_identity)
      return if paths.empty?

      # The second one would be empty, because the first one has read the IO to its end.
      if paths.keys.uniq { |upload| upload.io.object_id }.size < paths.size
        raise ArgumentError, "two uploads of one request share an IO; use one GraphqlRbs::Upload in both places"
      end

      paths.each_key(&:rewind)
      map = paths.values.each_with_index.to_h { |places, i| [i.to_s, places] }
      files = paths.keys.each_with_index.to_h { |upload, i| [i.to_s, upload] }
      { "operations" => JSON.generate(operations), "map" => JSON.generate(map), **files }
    end

    # Returns value with null in place of every Upload, and notes in paths where each one was.
    #: (untyped value, Array[String | Integer] path, Hash[Upload, Array[String]] paths) -> untyped
    def take_uploads(value, path, paths)
      case value
      when Upload
        (paths[value] ||= []) << path.join(".")
        nil
      when Hash then value.to_h { |key, v| [key, take_uploads(v, [*path, key], paths)] }
      when Array then value.each_with_index.map { |v, i| take_uploads(v, [*path, i], paths) }
      else value
      end
    end

    # A GraphQL-over-HTTP server may answer 4xx with a well-formed GraphQL body; that body is the result.
    #: (Integer status, String body, ?Hash[String, String] headers) -> Hash[String, untyped]
    def parse(status, body, headers = {})
      json = parse_json(body)
      return json if graphql?(json)

      raise HTTPError.new(status, body, headers)
    end

    #: (String body) -> untyped
    def parse_json(body)
      JSON.parse(body)
    rescue JSON::ParserError
      nil
    end

    # Gateways and REST APIs also answer with data or errors, but in other shapes, such as {"errors":"Not signed in"}.
    #: (untyped json) -> bool
    def graphql?(json)
      return false unless json.is_a?(Hash) && (json.key?("data") || json["errors"])

      errors = json["errors"] || []
      return false unless (json["data"] || {}).is_a?(Hash) && errors.is_a?(Array)

      errors.all? { |error| error.is_a?(Hash) && error.key?("message") }
    end
  end
end
