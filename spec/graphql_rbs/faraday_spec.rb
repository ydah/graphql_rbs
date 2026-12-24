# frozen_string_literal: true

require "faraday"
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

  it "refuses to send a file" do
    file = GraphqlRbs::Upload.new(StringIO.new("x"), filename: "a.txt")
    expect { client(200, "").post("{ a }", "Q", { "files" => [file] }) }
      .to raise_error(ArgumentError, /cannot send the file a.txt/)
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

  it "returns a GraphQL body whatever the status is, and raises HTTPError for any other body" do
    expect(client(400, '{"errors":[{"message":"bad"}]}').post("{ a }", "Q", {}))
      .to eq({ "errors" => [{ "message" => "bad" }] })
    expect { client(502, "<html>").post("{ a }", "Q", {}) }
      .to raise_error(GraphqlRbs::HTTPError) { |e| expect([e.status, e.body]).to eq([502, "<html>"]) }
  end
end
