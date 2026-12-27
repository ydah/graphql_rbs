# typed: true
# frozen_string_literal: true

client = FakeClient.new({ "data" => { "postUpdated" => { "post" => { "title" => "Hello" } } } })
titles = [] #: Array[String]
Blog::PostUpdated.subscribe(client, id: "1") do |result|
  titles << result.data!.post_updated.post.title
end

raise titles.inspect unless titles == ["Hello"]
raise client.last_variables.inspect unless client.last_variables == { "id" => "1" }

GraphqlRbs::HTTP.new("https://example.com/", headers: { "X-Token" => "t" })
GraphqlRbs::HTTP.new("https://example.com/", headers: -> { { "X-Token" => "t" } }, persisted_queries: true)
GraphqlRbs::WebSocket.new("wss://example.com/", headers: { "X-Token" => "t" }, connection_params: { "token" => 1 })
GraphqlRbs::WebSocket.new("wss://example.com/", headers: -> { { "X-Token" => "t" } }, connection_params: -> {})

puts(GraphqlRbs.reconnect(max_wait: 5) do |error|
  warn error.message if error
  Blog::PostUpdated.subscribe(client, id: "1") { |result| puts result.data!.post_updated.post.title }
  "completed"
end.upcase)
