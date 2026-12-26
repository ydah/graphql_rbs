# frozen_string_literal: true

require "faraday"
require "faraday/multipart"
require "json"

RSpec.describe GraphqlRbs::Faraday do
  def client(status, body, content_type: "application/json", &middleware)
    @requests = []
    connection = Faraday.new("https://api.example/graphql?v=1", headers: { "Authorization" => "Bearer t" }) do |builder|
      middleware&.call(builder)
      builder.adapter(:test) do |stub|
        stub.post("/graphql?v=1") do |env|
          @requests << env.dup # Faraday puts the response into the same object
          [status, { "Content-Type" => content_type }, body]
        end
      end
    end
    described_class.new(connection)
  end

  it "posts the operation to the connection's URL and keeps the connection's headers" do
    response = client(200, '{"data":{"a":"é"}}'.b).post("query Q { a }", "Q", { "x" => nil })
    expect(response).to eq({ "data" => { "a" => "é" } })

    request = @requests.first
    expect(JSON.parse(request.body)).to eq({ "query" => "query Q { a }", "operationName" => "Q",
                                             "variables" => { "x" => nil } })
    expect(request.request_headers).to include("Authorization" => "Bearer t", "Content-Type" => "application/json",
                                               "Accept" => "application/graphql-response+json, application/json")
  end

  it "names the clients to use for a subscription" do
    expect { client(200, "").stream("subscription { a }", "PostUpdated", {}) { nil } }
      .to raise_error(ArgumentError, /does not run subscriptions, subscribe to PostUpdated with a GraphqlRbs::HTTP/)
  end

  it "sends the operations of a batch in one request" do
    faraday = client(200, '[{"data":{"a":1}},{"data":{"a":2}}]')
    results = faraday.batch(%w[x y]) { |batch, id| batch.post("query Q { a }", "Q", { "id" => id })["data"]["a"] }
    expect(results).to eq([1, 2])
    expect(@requests.map { |request| JSON.parse(request.body).map { |o| o["variables"]["id"] } }).to eq([%w[x y]])
  end

  it "sends files through faraday-multipart, next to a connection's own JSON middleware" do
    uploads = client(200, '{"data":{"a":1}}') do |builder|
      builder.request(:multipart)
      builder.request(:json)
    end
    file = GraphqlRbs::Upload.new(StringIO.new("x"), filename: "é\"\r\nX: 1.txt", content_type: "text/plain")
    expect(uploads.post("{ a }", "Q", { "files" => [file, nil] })).to eq({ "data" => { "a" => 1 } })

    request = @requests.first
    expect(request.request_headers).to include("GraphQL-Require-Preflight" => "true")
    boundary = request.request_headers["Content-Type"][%r{\Amultipart/form-data; boundary=(.+)\z}, 1]
    parts = request.body.read.split("--#{boundary}")[1..-2].map { |part| part.split("\r\n\r\n", 2) }
    expect(parts.map { |head, _| head[/ name="(\w+)"/, 1] }).to eq(%w[operations map 0])
    expect(JSON.parse(parts[0].last)["variables"]).to eq({ "files" => [nil, nil] })
    expect(JSON.parse(parts[1].last)).to eq({ "0" => ["variables.files.0"] })
    expect(parts[2].first).to include('filename="é%22%0D%0AX: 1.txt"'.b, "Content-Type: text/plain")
    expect(parts[2].last).to eq("x\r\n")
  end

  it "sends the hash first with persisted_queries, and then the document" do
    @requests = []
    connection = Faraday.new("https://api.example/") do |builder|
      builder.adapter(:test) do |stub|
        stub.post("/") do |env|
          @requests << JSON.parse(env.body)
          message = '{"errors":[{"message":"PersistedQueryNotFound"}]}'
          [200, { "Content-Type" => "application/json" }, env.body.include?("query Q") ? '{"data":{"a":1}}' : message]
        end
      end
    end
    expect(described_class.new(connection, persisted_queries: true).post("query Q { a }", "Q", {}))
      .to eq({ "data" => { "a" => 1 } })
    expect(@requests.map(&:keys)).to eq([%w[operationName variables extensions],
                                         %w[query operationName variables extensions]])
  end

  it "refuses to send a file without that middleware" do
    file = GraphqlRbs::Upload.new(StringIO.new("x"), filename: "a.txt")
    expect { client(200, "").post("{ a }", "Q", { "files" => [file] }) }
      .to raise_error(ArgumentError, /add the faraday-multipart gem and `request :multipart`/)
    expect(@requests).to be_empty
  end

  it "works with a connection that encodes and parses JSON itself" do
    json = client(200, '{"data":{"a":1}}') do |builder|
      builder.request(:json)
      builder.response(:json)
    end
    expect(json.post("{ a }", "Q", {})).to eq({ "data" => { "a" => 1 } })
    expect(JSON.parse(@requests.first.body)).to include("query" => "{ a }")
  end

  it "raises ConnectionError when the network fails, which the middleware sees as Faraday's error" do
    [Faraday::ConnectionFailed, Faraday::TimeoutError, Faraday::SSLError].each do |error|
      seen = []
      watcher = Class.new(Faraday::Middleware) { define_method(:on_error) { |e| seen << e.class } }
      connection = Faraday.new("https://api.example/") do |builder|
        builder.use(watcher)
        builder.adapter(:test) { |stub| stub.post("/") { raise error, "no" } }
      end
      expect { described_class.new(connection).post("{ a }", "Q", {}) }
        .to raise_error(GraphqlRbs::ConnectionError, "no") { |e| expect(e.cause).to be_a(error) }
      expect(seen).to eq([error])
    end
  end

  it "returns a GraphQL body whatever the status is, and raises HTTPError for any other body" do
    expect(client(400, '{"errors":[{"message":"bad"}]}').post("{ a }", "Q", {}))
      .to eq({ "errors" => [{ "message" => "bad" }] })
    expect { client(502, "<html>", content_type: "text/html").post("{ a }", "Q", {}) }
      .to raise_error(GraphqlRbs::HTTPError) { |e|
        expect([e.status, e.body, e.headers]).to eq([502, "<html>", { "content-type" => "text/html" }])
      }
  end
end
