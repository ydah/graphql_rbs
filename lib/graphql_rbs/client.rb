# typed: strict
# frozen_string_literal: true

require "json"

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

    private

    # The request body. Override it for a server that takes another shape, such as persisted documents.
    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def payload(document, operation_name, variables)
      { "query" => document, "operationName" => operation_name, "variables" => variables }
    end

    # The fields of the GraphQL multipart request specification, in order, or nil when there is no file to send.
    #: (Hash[String, untyped] payload) -> Hash[String, String | Upload]?
    def form(payload)
      paths = {} #: Hash[Upload, Array[String]]
      operations = take_uploads(payload, [], paths.compare_by_identity)
      return if paths.empty?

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
      json = begin
        JSON.parse(body)
      rescue JSON::ParserError
        nil
      end
      return json if json.is_a?(Hash) && (json.key?("data") || json.key?("errors"))

      raise HTTPError.new(status, body, headers)
    end
  end
end
