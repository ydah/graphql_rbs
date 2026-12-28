# frozen_string_literal: true

require "active_support"
require "active_support/notifications"
require "faraday"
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

  it "authenticates with the user and password of the URL, unless headers has something else" do
    serve(*[["200 OK", '{"data":{}}']] * 2) do |url, requests|
      url = url.sub("//", "//me:p%40s+s@")
      described_class.new(url).post("{ a }", "Q", {})
      described_class.new(url, headers: { "authorization" => "Bearer t" }).post("{ a }", "Q", {})
      sent = requests.map { |head, _| head.scan(/^authorization: (.*)\r$/i).flatten }
      expect(sent).to eq([["Basic #{["me:p@s+s"].pack("m0")}"], ["Bearer t"]])
    end
  end

  describe "request.graphql_rbs" do
    ok = ["200 OK", '{"data":{"a":1}}']

    # Returns the payloads of the events, without the objects of the errors.
    def events(*responses)
      seen = []
      record = ->(_name, _start, _finish, _id, payload) { seen << payload.except(:exception_object) }
      serve(*responses) do |url, _|
        ActiveSupport::Notifications.subscribed(record, "request.graphql_rbs") { yield url }
      end
      seen
    end

    it "is published for a request, whichever client sends it" do
      failed = ["400 Bad Request", '{"errors":[{"message":"x"},{"message":"y"}]}']
      seen = events(ok, failed) do |url|
        described_class.new(url).post("query Q { a }", "Q", { "secret" => 1 })
        GraphqlRbs::Faraday.new(Faraday.new(url)).post("query R { a }", "R", {})
      end
      expect(seen).to eq([{ operations: ["Q"], status: 200, errors: 0 }, { operations: ["R"], status: 400, errors: 2 }])
    end

    it "has no errors for a server that sends false for them" do
      answer = ["200 OK", '{"data":{"a":1},"errors":false}']
      seen = events(answer, answer) do |url|
        [false, true].each do |persisted_queries|
          response = described_class.new(url, persisted_queries: persisted_queries).post("query Q { a }", "Q", {})
          expect([response["data"], GraphqlRbs::Error.list(response["errors"])]).to eq([{ "a" => 1 }, []])
        end
      end
      expect(seen.map { |event| event[:errors] }).to eq([0, 0])
    end

    it "is published once for a batch, and for each request that a persisted query takes" do
      batch = ["200 OK", '[{"data":{"a":1}},{"errors":[{"message":"x"}]}]']
      unknown = ["200 OK", '{"errors":[{"message":"PersistedQueryNotFound"}]}']
      seen = events(batch, unknown, ok) do |url|
        described_class.new(url).batch(%w[A B]) { |client, name| client.post("query #{name} { a }", name, {}) }
        described_class.new(url, persisted_queries: true).post("query Q { a }", "Q", {})
      end
      expect(seen).to eq([{ operations: %w[A B], status: 200, errors: 1 },
                          { operations: ["Q"], status: 200, errors: 1 }, { operations: ["Q"], status: 200, errors: 0 }])
    end

    it "has the error of a request that raised" do
      seen = events(["502 Bad Gateway", "oops"]) do |url|
        expect { described_class.new(url).post("query Q { a }", "Q", {}) }.to raise_error(GraphqlRbs::HTTPError)
      end
      expect(seen).to eq([{ operations: ["Q"], status: 502, exception: ["GraphqlRbs::HTTPError", "HTTP 502: oops"] }])
    end

    it "does not need ActiveSupport" do
      hide_const("ActiveSupport")
      serve(ok) { |url, _| expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "data" => { "a" => 1 } }) }
    end
  end

  describe "persisted_queries" do
    document = "query Q { a }"
    hash = Digest::SHA256.hexdigest(document)
    ok = ["200 OK", '{"data":{"a":1}}']
    apollo = { "persistedQuery" => { "version" => 1, "sha256Hash" => hash } }
    plain = { "query" => document, "operationName" => "Q", "variables" => { "x" => 1 } }
    named = plain.merge("extensions" => apollo)
    error = ->(message) { ["400 Bad Request", JSON.generate({ errors: [{ message: message }] })] }

    # Returns the bodies of the requests that so many calls made.
    def sent(*responses, calls: 1, document: "query Q { a }")
      serve(*responses) do |url, requests|
        client = described_class.new(url, persisted_queries: true)
        answers = Array.new(calls) { client.post(document, "Q", { "x" => 1 }) }
        yield answers if block_given?
        return requests.map { |_, body| JSON.parse(body) }
      end
    end

    it "sends the hash, and the document to a server that does not know it" do
      bodies = sent(error["PersistedQueryNotFound"], ok, ok, calls: 2) do |answers|
        expect(answers).to eq([{ "data" => { "a" => 1 } }] * 2)
      end
      expect(bodies).to eq([named.except("query"), named, named.except("query")])
    end

    it "stops for a server that does not support it" do
      ["PersistedQueryNotSupported", "No query string was present"].each do |message|
        expect(sent(error[message], ok, ok, calls: 2)).to eq([named.except("query"), plain, plain])
      end
    end

    it "keeps the extensions of a payload that a subclass makes" do
      traced = Class.new(described_class) { def payload(*) = super.merge("extensions" => { "trace" => 1 }) }
      serve(ok) do |url, requests|
        traced.new(url, persisted_queries: true).post(document, "Q", {})
        expect(JSON.parse(requests.first.last)["extensions"]).to match("trace" => 1, "persistedQuery" => Hash)
      end
    end

    it "does not send an operation again that has other errors" do
      expect(sent(error["x"]) { |answers| expect(answers).to eq([{ "errors" => [{ "message" => "x" }] }]) })
        .to eq([named.except("query")])
      unknown = error["PersistedQueryNotFound"]
      expect(sent(unknown, unknown)).to eq([named.except("query"), named])
    end

    it "sends a file once, with the document" do
      serve(ok) do |url, requests|
        file = GraphqlRbs::Upload.new(StringIO.new("content"), filename: "a.txt")
        described_class.new(url, persisted_queries: true).post(document, "Q", { "file" => file })
        expect(requests.size).to eq(1)
        expect(requests.first.last).to include(JSON.generate("extensions" => apollo)[1..-2], "query Q { a }", "content")
      end
    end
  end

  it "takes headers that never change as a Hash" do
    serve(["200 OK", '{"data":{"a":1}}']) do |url, requests|
      described_class.new(url, headers: { "Authorization" => "Bearer t" }).post("{ a }", "Q", {})
      expect(requests.first.first).to match(/^authorization: Bearer t\r$/i)
    end
  end

  it "sends the payload a subclass builds" do
    persisted = Class.new(described_class) do
      private

      def payload(document, _operation_name, variables) = { "documentId" => document.size, "variables" => variables }
    end
    serve(["200 OK", '{"data":{"a":1}}']) do |url, requests|
      persisted.new(url).post("{ a }", "Q", { "x" => 1 })
      expect(JSON.parse(requests.first.last)).to eq({ "documentId" => 5, "variables" => { "x" => 1 } })
    end
  end

  it "sends files as the GraphQL multipart request specification says" do
    file = GraphqlRbs::Upload.new(File.open(__FILE__), content_type: "text/x-ruby")
    image = GraphqlRbs::Upload.new(StringIO.new("\x89PNG\r\n".b), filename: "é.png")
    variables = { "file" => file, "input" => { "files" => [image, nil, file], "name" => "n" } }
    serve(["200 OK", '{"data":{"a":1}}']) do |url, requests|
      client = described_class.new(url, headers: -> { { "Apollo-Require-Preflight" => "mine" } })
      expect(client.post("{ a }", "Q", variables)).to eq({ "data" => { "a" => 1 } })

      head, body = requests.first
      expect(head).to match(/^apollo-require-preflight: mine\r$/i).and match(/^graphql-require-preflight: true\r$/i)
      boundary = head[%r{^content-type: multipart/form-data; boundary=(.*)\r$}i, 1].delete('"')
      parts = body.split("--#{boundary}")[1..-2].map { |part| part.delete_prefix("\r\n").split("\r\n\r\n", 2) }
      expect(parts.map { |part_head, _| part_head.b[/name="(\w+)"/, 1] }).to eq(%w[operations map 0 1])
      operations, map = parts.first(2).map { |_, json| JSON.parse(json) }
      expect(operations).to eq({ "query" => "{ a }", "operationName" => "Q", "variables" => {
                                 "file" => nil, "input" => { "files" => [nil, nil, nil], "name" => "n" }
                               } })
      expect(map).to eq({ "0" => ["variables.file", "variables.input.files.2"], "1" => ["variables.input.files.0"] })
      expect(parts[2].first).to include('filename="http_spec.rb"', "Content-Type: text/x-ruby")
      expect(parts[2].last).to eq("#{File.binread(__FILE__)}\r\n")
      expect(parts[3].first.b).to include('filename="é.png"'.b, "Content-Type: application/octet-stream")
      expect(parts[3].last).to eq("\x89PNG\r\n\r\n".b)
    end
  end

  it "sends a whole file again, whatever was read of it before" do
    io = StringIO.new("content")
    file = GraphqlRbs::Upload.new(io, filename: "a.txt")
    io.read(3)
    serve(["200 OK", '{"data":{"a":1}}'], ["200 OK", '{"data":{"a":1}}']) do |url, requests|
      client = described_class.new(url)
      [file, GraphqlRbs::Upload.new(io, filename: "a.txt")].each { |upload| client.post("{ a }", "Q", { "f" => upload }) }
      expect(requests.map(&:last)).to all(include("\r\n\r\ncontent\r\n"))
    end
  end

  it "refuses two uploads of one IO, the second of which would be empty" do
    io = StringIO.new("content")
    files = %w[a b].map { |name| GraphqlRbs::Upload.new(io, filename: name) }
    expect { described_class.new("http://127.0.0.1:1").post("{ a }", "Q", { "f" => files }) }
      .to raise_error(ArgumentError, /share an IO/)
  end

  it "sends what a pipe has, which cannot be rewound" do
    reader, writer = IO.pipe
    writer << "content"
    writer.close
    serve(["200 OK", '{"data":{"a":1}}']) do |url, requests|
      described_class.new(url).post("{ a }", "Q", { "f" => GraphqlRbs::Upload.new(reader, filename: "a.txt") })
      expect(requests.first.last).to include("\r\n\r\ncontent\r\n")
    end
  end

  it "sends a file that only has what Net::HTTP reads it with" do
    io = Class.new do
      def initialize(text) = @text = StringIO.new(text)
      def read(...) = @text.read(...)
      def readpartial(...) = @text.readpartial(...)
    end
    serve(["200 OK", '{"data":{"a":1}}']) do |url, requests|
      described_class.new(url).post("{ a }", "Q", { "f" => GraphqlRbs::Upload.new(io.new("content"), filename: "a") })
      expect(requests.first.last).to include("\r\n\r\ncontent\r\n")
    end
  end

  it "does not take a file that cannot be read for a failed connection" do
    Dir.mktmpdir do |dir|
      upload = GraphqlRbs::Upload.new(File.new(dir))
      expect { described_class.new("http://127.0.0.1:1").post("{ a }", "Q", { "f" => upload }) }
        .to raise_error(Errno::EISDIR)
    end
  end

  it "asks for the name of a file without a path" do
    expect { GraphqlRbs::Upload.new(StringIO.new) }
      .to raise_error(ArgumentError, "give filename:, because the StringIO has no path")
  end

  it "takes no content type that would add a header to the file's part" do
    expect { GraphqlRbs::Upload.new(StringIO.new, filename: "a", content_type: "text/plain\r\nX-A: 1") }
      .to raise_error(ArgumentError, /line break/)
  end

  it "rejects a URL without a scheme it can use" do
    expect { described_class.new("localhost:3000/graphql") }
      .to raise_error(ArgumentError, "not an HTTP or HTTPS URL: localhost:3000/graphql")
  end

  it "connects to an IPv6 literal" do
    skip "no IPv6 loopback" unless Socket.ip_address_list.any?(&:ipv6_loopback?)

    serve(["200 OK", '{"data":{"a":1}}'], host: "::1") do |url, requests|
      expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "data" => { "a" => 1 } })
      expect(requests.first.first).to match(%r{\APOST /graphql HTTP/1.1\r$}).and match(/^host: \[::1\]:\d+\r$/i)
    end
  end

  it "returns a GraphQL body even when the status is 4xx" do
    serve(["400 Bad Request", '{"errors":[{"message":"bad"}]}']) do |url, _|
      expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "errors" => [{ "message" => "bad" }] })
    end
  end

  it "raises ConnectionError when the connection ends within the body" do
    server = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      socket = server.accept
      socket.gets("{ a }")
      socket.write("HTTP/1.1 200 OK\r\nContent-Length: 14\r\n\r\n{\"data\":")
      socket.close
    end
    client = described_class.new("http://127.0.0.1:#{server.addr[1]}/")
    expect { client.post("{ a }", "Q", {}) }
      .to raise_error(GraphqlRbs::ConnectionError) { |e| expect(e.cause).to be_a(EOFError) }
  ensure
    thread.join
    server.close
  end

  it "raises HTTPError when the body is not a GraphQL response" do
    serve(["429 Too Many Requests\r\nRetry-After: 60", "<html>oops</html>"]) do |url, _|
      expect { described_class.new(url).post("{ a }", "Q", {}) }.to raise_error(GraphqlRbs::HTTPError) { |e|
        expect([e.status, e.body, e.headers["retry-after"]]).to eq([429, "<html>oops</html>", "60"])
      }
    end
    serve(["401 Unauthorized", '{"message":"Bad credentials"}']) do |url, _|
      expect { described_class.new(url).post("{ a }", "Q", {}) }
        .to raise_error(GraphqlRbs::HTTPError, /Bad credentials/)
    end
  end

  it "raises HTTPError for data and errors that are not those of GraphQL" do
    ['{"errors":"Invalid API key"}', '{"errors":["Not signed in"]}', '{"errors":{"name":["is blank"]}}',
     '{"errors":[{"code":1}]}', '{"data":[{"id":1}]}', '{"data":"x"}'].each do |body|
      serve(["401 Unauthorized", body]) do |url, _|
        expect { described_class.new(url).post("{ a }", "Q", {}) }
          .to raise_error(GraphqlRbs::HTTPError) { |e| expect([e.status, e.body]).to eq([401, body]) }
      end
    end
    serve(["200 OK", '{"data":null,"errors":null}']) do |url, _|
      expect(described_class.new(url).post("{ a }", "Q", {})).to eq({ "data" => nil, "errors" => nil })
    end
  end

  it "raises an error whose text can be joined with other text" do
    ["<h1>メンテナンス中です</h1>", "メンテナンス中です".encode("Shift_JIS")].each do |body|
      serve(["503 Service Unavailable", body]) do |url, _|
        expect { described_class.new(url).post("{ a }", "Q", {}) }.to raise_error(GraphqlRbs::HTTPError) { |e|
          expect("失敗: #{e.message}").to start_with("失敗: HTTP 503: ").and(be_valid_encoding)
          expect(e.body.b).to eq(body.b)
        }
      end
    end
    expect(GraphqlRbs::HTTPError.new(503, "メンテナンス中です".b).body).to eq("メンテナンス中です")
  end

  it "says what an HTML error page says" do
    page = <<~HTML
      <!DOCTYPE html>
      <html><head><title>Exception caught</title><style>#{"a { color: red } " * 50}</style></head>
      <body><!-- layout --><script>go("<b>")</script>
        <h1>InvalidAuthenticityToken\n in GraphqlController#execute</h1><p>Can&#39;t verify CSRF token</p></body></html>
    HTML
    error = GraphqlRbs::HTTPError.new(422, page)
    expect(error.message)
      .to eq("HTTP 422: InvalidAuthenticityToken in GraphqlController#execute Can't verify CSRF token")
    expect(error.body).to eq(page)
    empty = "<html><head><title>App</title></head><body></body></html>"
    expect(GraphqlRbs::HTTPError.new(500, empty).message).to eq("HTTP 500: #{empty}")
  end

  it "shows only the start of a long answer, and leaves a text that is not HTML as it is" do
    text = "a < b and c > d "
    long = ("a".."z").cycle.first(300).join
    {
      text => text, long => long[0, 200], "<p>#{long}</p>" => long[0, 200],
      # Only so much of a page is searched for its text.
      "<p>#{" " * 99_996}ab" => "a"
    }.each { |body, message| expect(GraphqlRbs::HTTPError.new(500, body).message).to eq("HTTP 500: #{message}") }
  end

  it "raises ConnectionError for whatever else fails on the way" do
    {
      "hello\r\n\r\n" => Net::HTTPBadResponse,
      "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: 4\r\n\r\nabcd" => Zlib::Error
    }.each do |response, cause|
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        socket = server.accept
        socket.gets("{ a }")
        socket.write(response)
        socket.close
      end
      expect { described_class.new("http://127.0.0.1:#{server.addr[1]}/").post("{ a }", "Q", {}) }
        .to raise_error(GraphqlRbs::ConnectionError) { |e| expect(e.cause).to be_a(cause) }
      thread.join
      server.close
    end
    refused = described_class.new("https://127.0.0.1:1/")
    [-> { refused.post("{ a }", "Q", {}) }, -> { refused.stream("subscription { a }", "S", {}) { nil } }].each do |call|
      expect(&call).to raise_error(GraphqlRbs::OperationError) { |e| expect(e.cause).to be_a(Errno::ECONNREFUSED) }
    end
  end

  it "leaves an error of the headers as it is" do
    client = described_class.new("http://127.0.0.1:1/", headers: -> { raise IOError, "no token file" })
    expect { client.post("{ a }", "Q", {}) }.to raise_error(IOError, "no token file")
  end

  it "raises when the server stays silent for longer than the timeout" do
    server = TCPServer.new("127.0.0.1", 0)
    client = described_class.new("http://127.0.0.1:#{server.addr[1]}/", timeout: 0.1)
    expect { client.post("{ a }", "Q", {}) }
      .to raise_error(GraphqlRbs::ConnectionError, /ReadTimeout/)
  ensure
    server.close
  end

  describe "batch" do
    # Answers every request with what the block returns for its operations.
    def serve_batches(**)
      server = TCPServer.new("127.0.0.1", 0)
      batches = []
      thread = Thread.new do
        loop do
          socket = server.accept
          batches << JSON.parse(socket.read(socket.gets("\r\n\r\n")[/^content-length: (\d+)/i, 1].to_i))
          status, answer = yield(batches.last)
          body = JSON.generate(answer)
          socket.write("HTTP/1.1 #{status}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          socket.close
        end
      rescue IOError
        nil
      end
      (@servers ||= []) << [server, thread]
      [described_class.new("http://127.0.0.1:#{server.addr[1]}/", **), batches]
    end

    after do
      @servers&.each do |server, thread|
        server.close
        thread.join(5)
      end
    end

    double = ->(batch) { ["200 OK", batch.map { |o| { "data" => { "n" => o["variables"]["n"] * 2 } } }] }
    number = ->(client, n) { client.post("query Q { n }", "Q", { "n" => n }).dig("data", "n") }

    it "sends the operations of all items together and returns the blocks' results in order" do
      client, batches = serve_batches(&double)
      expect(client.batch(1..3) { |batch, n| "#{n}: #{number.call(batch, n)}" }).to eq(["1: 2", "2: 4", "3: 6"])
      expect(batches).to eq([[1, 2, 3].map do |n|
        { "query" => "query Q { n }", "operationName" => "Q", "variables" => { "n" => n } }
      end])
      expect(client.batch([]) { raise "not called" }).to eq([])
      expect(client.batch([1]) { |_batch, n| n }).to eq([1])
      expect(batches.size).to eq(1)
    end

    it "runs the blocks in fibers that a scheduler leaves alone" do
      expect(GraphqlRbs::Client.new.batch([1]) { Fiber.current.blocking? }).to eq([true])
    end

    it "gives the blocks all that an enumerator yields, such as an index" do
      client, = serve_batches(&double)
      [client, GraphqlRbs::Client.new].each do |any|
        expect(any.batch(%w[a b].each_with_index) { |_batch, (item, index)| [item, index] }).to eq([["a", 0], ["b", 1]])
      end
    end

    # Both clients have to behave in the same way, or a test with StubClient would hide what happens with HTTP.
    [["HTTP", ->(url) { described_class.new(url) }],
     ["a client that sends one by one", lambda { |url|
       Class.new(GraphqlRbs::Client) { define_method(:post) { |*call| GraphqlRbs::HTTP.new(url).post(*call) } }.new
     }]].each do |name, build|
      it "raises a failed request where the blocks of #{name} wait for it, so that they can roll back" do
        client = build.call("http://127.0.0.1:1/")
        ended = []
        block = lambda do |batch, n|
          number.call(batch, n)
          ended << [n, :committed]
        rescue GraphqlRbs::ConnectionError
          ended << [n, :rolled_back]
          raise if n == 3

          "rescued #{n}"
        end
        expect(client.batch([1, 2], &block)).to eq(["rescued 1", "rescued 2"])
        expect { client.batch([3, 4], &block) }.to raise_error(GraphqlRbs::ConnectionError)
        expect(ended).to eq((1..4).map { |n| [n, :rolled_back] })
      end

      it "raises an error of one block in the others, for #{name}" do
        ended = []
        expect do
          build.call("http://127.0.0.1:1/").batch([1, 2]) do |batch, n|
            raise ArgumentError, "no 2" if n == 2

            number.call(batch, n)
            ended << :committed
          rescue ArgumentError => e
            ended << [n, e.message]
            n == 1 ? number.call(batch, n) : raise # the operation is not sent any more
          ensure
            ended << [n, :released]
          end
        end.to raise_error(ArgumentError, "no 2")
        expect(ended).to eq([[2, "no 2"], [2, :released], [1, "no 2"], [1, :released]])
      end
    end

    it "answers an operation that a block runs in a fiber or a thread of its own" do
      client, batches = serve_batches(&double)
      results = client.batch([1, 2].lazy) do |batch, n|
        [Enumerator.new { |y| y << number.call(batch, n) }.next, Thread.new { number.call(batch, n * 10) }.value]
      end
      expect(results).to eq([[2, 20], [4, 40]])
      expect(batches.map(&:size)).to eq([1] * 4)
    end

    it "sends one request for each round when blocks go on with what they got" do
      client, batches = serve_batches(&double)
      results = client.batch([1, 2, 3]) do |batch, n|
        first = number.call(batch, n)
        n == 2 ? first : number.call(batch, first)
      end
      expect(results).to eq([4, 4, 12])
      expect(batches.map { |batch| batch.map { |o| o["variables"]["n"] } }).to eq([[1, 2, 3], [2, 6]])
    end

    it "sends again only the documents that the server does not know" do
      known = []
      client, batches = serve_batches(persisted_queries: true) do |batch|
        ["200 OK", batch.map do |operation|
          hash = operation["extensions"]["persistedQuery"]["sha256Hash"]
          known << hash if operation["query"]
          known.include?(hash) ? { "data" => {} } : { "errors" => [{ "message" => "PersistedQueryNotFound" }] }
        end]
      end
      [["{ b }", "{ c }"], ["{ b }", "{ d }"]].each do |documents|
        responses = client.batch(documents) { |batch, document| batch.post(document, "Q", {}) }
        expect(responses).to eq([{ "data" => {} }] * 2)
      end
      expect(batches.map { |batch| batch.map { |o| o["query"] } })
        .to eq([[nil, nil], ["{ b }", "{ c }"], [nil, nil], ["{ d }"]])
    end

    it "raises what a block raises, after the other blocks' ensure clauses" do
      client, batches = serve_batches(&double)
      ended = []
      expect do
        client.batch([1, 2]) do |batch, n|
          raise "no 2" if n == 2

          number.call(batch, n)
        ensure
          ended << n
        end
      end.to raise_error("no 2")
      expect([ended, batches]).to eq([[2, 1], []])
    end

    it "raises an HTTPError for an answer that is not one response for each operation" do
      refusal = { "errors" => [{ "message" => "At most 1 operations per request" }] }
      [["400 Bad Request", refusal], ["200 OK", [{ "data" => {} }]], ["200 OK", [{ "data" => {} }, 1]]].each do |answer|
        client, = serve_batches { answer }
        expect { client.batch([1, 2], &number) }.to raise_error(GraphqlRbs::HTTPError) { |error|
          expect(JSON.parse(error.body)).to eq(answer.last)
        }
      end
    end
  end

  describe "keep_alive" do
    # Answers every request with the number of the connection it came on and the operation name.
    def serve_connections(requests_per_connection: nil)
      server = TCPServer.new("127.0.0.1", 0)
      thread = Thread.new do
        (1..).each do |number|
          socket = server.accept
          Thread.new { answer(socket, number, requests_per_connection) }
        end
      rescue IOError
        nil
      end
      yield "http://127.0.0.1:#{server.addr[1]}/graphql"
    ensure
      server&.close
      thread&.join(5)
    end

    def answer(socket, number, limit)
      (@open ||= []) << number
      served = 0
      while (head = socket.gets("\r\n\r\n"))
        name = JSON.parse(socket.read(head[/^content-length: (\d+)/i, 1].to_i))["operationName"]
        break if name == "Drop"

        sleep 0.05 if name == "Slow"
        body = JSON.generate({ "data" => { "connection" => number, "name" => name } })
        socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}")
        break if (served += 1) == limit
      end
    rescue IOError, SystemCallError
      nil
    ensure
      socket.close
      @open -= [number]
    end

    def connection(client, name = "Q") = client.post("{ a }", name, {}).dig("data", "connection")

    it "opens a connection per request by default and reuses it when set" do
      serve_connections do |url|
        fresh = described_class.new(url)
        expect(Array.new(3) { connection(fresh) }).to eq([1, 2, 3])
        sleep 0.05
        expect(@open).to eq([])
        reused = described_class.new(url, keep_alive: 5)
        expect(Array.new(3) { connection(reused) }).to eq([4, 4, 4])
      end
    end

    it "reconnects when the connection has been idle too long or the server closed it" do
      serve_connections(requests_per_connection: 2) do |url|
        client = described_class.new(url, keep_alive: 0.2)
        expect(connection(client)).to eq(1)
        sleep 0.3
        expect(connection(client)).to eq(2)
        expect(connection(client)).to eq(2)
        sleep 0.05
        expect(connection(client)).to eq(3)
      end
    end

    it "keeps a connection until it has been idle for longer than keep_alive" do
      serve_connections do |url|
        now = 0.0
        allow(Process).to receive(:clock_gettime) { now }
        client = described_class.new(url, keep_alive: 0)
        expect(Array.new(2) { connection(client) }).to eq([1, 1])
        now = 1.0
        expect(connection(client)).to eq(2)
      end
    end

    it "does not send an operation again after a failure, nor reuse the failed connection" do
      serve_connections do |url|
        client = described_class.new(url, keep_alive: 5)
        connection(client)
        expect { client.post("{ a }", "Drop", {}) }.to raise_error(GraphqlRbs::ConnectionError)
        expect(connection(client)).to eq(2)
      end
    end

    it "gives concurrent threads connections of their own" do
      serve_connections do |url|
        client = described_class.new(url, keep_alive: 5)
        names = Array.new(4) do
          Thread.new { Array.new(5) { client.post("{ a }", "Slow", {}).fetch("data") } }
        end.flat_map(&:value)
        expect(names.map { |data| data["name"] }.uniq).to eq(["Slow"])
        expect(names.map { |data| data["connection"] }.uniq.size).to eq(4)
      end
    end

    it "closes the connections that a busy moment left behind" do
      serve_connections do |url|
        client = described_class.new(url, keep_alive: 0.2)
        Array.new(4) { Thread.new { connection(client, "Slow") } }.each(&:join)
        expect(@open.size).to eq(4)
        sleep 0.3
        connection(client)
        connection(client)
        sleep 0.05
        expect(@open.size).to eq(1)
      end
    end

    it "does not share a connection with a forked child" do
      serve_connections do |url|
        client = described_class.new(url, keep_alive: 5)
        connection(client)
        child = IO.popen("-") { |io| io ? io.read : print(connection(client)) }
        expect([child, connection(client)]).to eq(["2", 1])
        allow(Process).to receive(:pid).and_return(0) # what the child does, but where a test can see it
        expect(Array.new(2) { connection(client) }).to eq([3, 3])
      end
    end
  end
end
