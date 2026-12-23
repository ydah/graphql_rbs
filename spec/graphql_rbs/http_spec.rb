# frozen_string_literal: true

require "json"
require "socket"

RSpec.describe GraphqlRbs::HTTP do
  def serve(*responses, host: "127.0.0.1")
    server = TCPServer.new(host, 0)
    requests = []
    thread = Thread.new do
      responses.each do |status, body|
        socket = server.accept
        head = socket.gets("\r\n\r\n")
        requests << [head, socket.read(head[/^content-length: (\d+)/i, 1].to_i)]
        socket.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
        socket.close
      end
    end
    yield "http://#{host.include?(":") ? "[#{host}]" : host}:#{server.addr[1]}/graphql", requests
  ensure
    thread&.join(5)
    server&.close
  end

  it "posts the operation as JSON and builds headers on every request" do
    tokens = %w[t1 t2].each
    serve(["200 OK", '{"data":{"a":1}}'], ["200 OK", '{"data":{"a":2}}']) do |url, requests|
      client = described_class.new(url, headers: -> { { "Authorization" => "Bearer #{tokens.next}" } })
      expect(client.post("query Q { a }", "Q", { "x" => nil })).to eq({ "data" => { "a" => 1 } })
      expect(client.post("query Q { a }", "Q", {})).to eq({ "data" => { "a" => 2 } })

      head, body = requests.first
      expect(JSON.parse(body)).to eq({ "query" => "query Q { a }", "operationName" => "Q",
                                       "variables" => { "x" => nil } })
      expect(head).to match(%r{^accept: application/graphql-response\+json, application/json\r$}i)
      expect(head).to match(%r{^content-type: application/json\r$}i)
      expect(requests.map { |h, _| h[/^authorization: (.*)\r$/i, 1] }).to eq(["Bearer t1", "Bearer t2"])
    end
  end

  it "connects to an IPv6 literal" do
    skip "no IPv6 loopback" unless Socket.ip_address_list.any?(&:ipv6_loopback?)

    serve(["200 OK", '{"data":{"a":1}}'], host: "::1") do |url, _|
      expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "data" => { "a" => 1 } })
    end
  end

  it "returns a GraphQL body even when the status is 4xx" do
    serve(["400 Bad Request", '{"errors":[{"message":"bad"}]}']) do |url, _|
      expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "errors" => [{ "message" => "bad" }] })
    end
  end

  it "raises HTTPError when the body is not a GraphQL response" do
    serve(["502 Bad Gateway", "<html>oops</html>"]) do |url, _|
      expect { described_class.new(url).post("{ a }", "Q", {}) }
        .to raise_error(GraphqlRbs::HTTPError) { |e| expect([e.status, e.body]).to eq([502, "<html>oops</html>"]) }
    end
  end
end
