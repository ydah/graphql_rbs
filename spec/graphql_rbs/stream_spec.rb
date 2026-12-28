# frozen_string_literal: true

require "socket"

RSpec.describe "GraphqlRbs::HTTP#stream" do
  # Answers one request with the head and then each chunk, and waits for the client to close when hold is true.
  def serve(head, *chunks, hold: false, timeout: 5)
    server = TCPServer.new("127.0.0.1", 0)
    requests = []
    thread = Thread.new do
      socket = server.accept
      requests << socket.gets("\r\n\r\n")
      socket.read(requests.last[/^content-length: (\d+)/i, 1].to_i)
      socket.write("HTTP/1.1 #{head}\r\nConnection: close\r\n\r\n")
      chunks.each { |chunk| socket.write(chunk) }
      requests << socket.read if hold
    rescue Errno::EPIPE, Errno::ECONNRESET
      nil # the client closes the connection as soon as the operation is complete
    ensure
      socket&.close
    end
    yield GraphqlRbs::HTTP.new("http://127.0.0.1:#{server.addr[1]}/graphql", timeout: timeout), requests
    thread.join(5)
  ensure
    server&.close
  end

  let(:sse) { "200 OK\r\nContent-Type: text/event-stream; charset=utf-8" }

  def stream(client)
    [].tap { |events| client.stream("subscription S { a }", "S", {}) { |response| events << response } }
  end

  it "yields every event until the server completes the operation" do
    body = ": ping\n\nevent: next\r\ndata: {\"data\":\r\ndata: {\"a\":\"é\"}}\r\n\r\n" \
           "id: 1\nevent:next\ndata:{\"data\":{\"a\":\"b\"}}\n\nevent: complete\n\nevent: next\ndata: {}\n\n"
    serve(sse, *body.b.each_char) do |client, requests|
      events = stream(client)
      expect(events).to eq([{ "data" => { "a" => "é" } }, { "data" => { "a" => "b" } }])
      expect(requests.first).to match(%r{^accept: text/event-stream\r$}i).and match(/^accept-encoding: identity\r$/i)
    end
  end

  it "reads events the same way however lines end and chunks are cut" do
    lines = ["\uFEFFevent: a", "data: é", "data: 2", "", ": ping", "", "data:x", "", "event: complete", "", ""]
    expected = [%W[a é\n2], %w[message x], ["complete", ""]]
    ["\n", "\r\n", "\r"].each do |ending|
      body = lines.join(ending).b
      [1, 2, 3, 7, body.size].each do |size|
        reader = GraphqlRbs::EventStream.new
        events = []
        body.scan(/.{1,#{size}}/mn) { |chunk| reader.feed(chunk) { |*event| events << event } }
        expect(events).to eq(expected), "ending #{ending.inspect}, size #{size}: #{events.inspect}"
      end
    end
  end

  it "takes a byte order mark only for one at the start of the stream" do
    {
      "\uFEFFdata: a\n\n\uFEFFdata: b\n\n" => [%w[message a]],
      "\n\uFEFFdata: a\n\ndata: b\n\n" => [%w[message b]]
    }.each do |body, expected|
      events = []
      GraphqlRbs::EventStream.new.feed(body) { |*event| events << event }
      expect(events).to eq(expected)
    end
  end

  it "raises an HTTPError for an event that is not a GraphQL response" do
    serve(sse, "event: next\ndata: {\"oops\":1}\n\n") do |client, _|
      expect { stream(client) }.to raise_error(GraphqlRbs::HTTPError) { |error|
        expect([error.status, error.body]).to eq([200, '{"oops":1}'])
      }
    end
  end

  it "raises when the connection ends before the operation completes" do
    serve(sse, "event: next\ndata: {\"data\":{}}\n\n") do |client, _|
      expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /stream of S/)
    end
  end

  it "raises the same when the connection is cut or stays silent, but not for errors of the caller's block" do
    event = "event: next\ndata: {\"data\":{}}\n\n"
    serve("#{sse}\r\nContent-Length: 999", event) do |client, _|
      expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /connection of S/) { |error|
        expect(error.cause).to be_a(EOFError)
      }
    end
    serve(sse, event, hold: true, timeout: 0.1) do |client, _|
      expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /ReadTimeout/)
    end
    serve(sse, "#{event}event: complete\n\n") do |client, _|
      expect { client.stream("subscription S { a }", "S", {}) { raise EOFError, "mine" } }
        .to raise_error(EOFError, "mine")
    end
  end

  it "yields a GraphQL error the server answers with, and raises for any other body" do
    serve("400 Bad Request\r\nContent-Type: application/json", '{"errors":[{"message":"no"}]}') do |client, _|
      expect(stream(client)).to eq([{ "errors" => [{ "message" => "no" }] }])
    end
    serve("200 OK\r\nContent-Type: application/json", '{"errors":[{"message":"no"}]}') do |client, _|
      expect(stream(client)).to eq([{ "errors" => [{ "message" => "no" }] }])
    end
    serve("502 Bad Gateway\r\nContent-Type: text/html", "<html>") do |client, _|
      expect { stream(client) }.to raise_error(GraphqlRbs::HTTPError, /502/) { |error|
        expect(error.headers).to include("content-type" => "text/html")
      }
    end
  end

  it "closes the connection when the caller breaks out" do
    serve(sse, "event: next\ndata: {\"data\":{\"a\":1}}\n\n", hold: true) do |client, requests|
      seen = client.stream("subscription S { a }", "S", {}) { |response| break response }
      expect(seen).to eq({ "data" => { "a" => 1 } })
      100.times { requests.size < 2 && sleep(0.01) }
      expect(requests.last).to eq("") # what the server read until the end of the connection
    end
  end
end
