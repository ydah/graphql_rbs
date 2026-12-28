# frozen_string_literal: true

require "openssl"
require "socket"
require "stringio"
require "tempfile"

RSpec.describe GraphqlRbs::WebSocket do
  # The server's end of one connection. It answers each message with the block's messages; :close and :drop end it.
  peer_class = Class.new do
    attr_reader :env, :received

    def initialize(socket, &answer)
      @socket = socket
      head = socket.gets("\r\n\r\n")
      @env = { "REQUEST_METHOD" => "GET" }
      head.scan(/^([\w-]+): (.*)\r$/) { |name, value| @env["HTTP_#{name.upcase.tr("-", "_")}"] = value }
      @received = []
      @driver = WebSocket::Driver.rack(self, protocols: ["graphql-transport-ws"])
      @driver.on(:message) { |event| respond(answer, JSON.parse(event.data)) }
      @driver.on(:close) { |event| @received << event.code }
    end

    def write(data) = (@replies || @socket).write(data)

    def run
      @driver.start
      @driver.parse(@socket.readpartial(4096)) until @driver.state == :closed || @socket.closed?
    rescue EOFError, Errno::EPIPE, Errno::ECONNRESET
      nil
    end

    private

    def respond(answer, message)
      @received << message
      # In one write, so that the client never closes the connection with a reply unread. That would reset it.
      @replies = StringIO.new
      [answer.call(message)].flatten.compact.each do |reply|
        case reply
        when :close then @driver.close("Forbidden", 4403)
        when :drop then return @socket.close
        else @driver.text(reply.is_a?(String) ? reply : JSON.generate(reply))
        end
      end
      @socket.write(@replies.string)
    ensure
      @replies = nil
    end
  end

  # The server closes its socket after the connection has ended, or when hold gets something.
  define_method(:serve) do |tls: nil, host: "localhost", hold: nil, **options, &answer|
    tcp = TCPServer.new("127.0.0.1", 0)
    server = tls ? OpenSSL::SSL::SSLServer.new(tcp, tls) : tcp
    thread = Thread.new do
      socket = server.accept
      peer_class.new(socket, &answer).tap(&:run).tap { hold&.pop }
    rescue OpenSSL::SSL::SSLError
      nil
    ensure
      socket&.close
    end
    client = described_class.new("#{tls ? "wss" : "ws"}://#{host}:#{tcp.addr[1]}/graphql", timeout: 5, **options)
    [client, thread]
  end

  def stream(client)
    [].tap { |events| client.stream("subscription S { a }", "S", { "x" => 1 }) { |response| events << response } }
  end

  def event(value) = { "id" => "1", "type" => "next", "payload" => { "data" => { "a" => value } } }

  let(:complete) { { "id" => "1", "type" => "complete" } }
  let(:ack) { { "type" => "connection_ack" } }

  it "subscribes after the acknowledgement and yields every event until the server completes the operation" do
    client, server = serve(headers: -> { { "X-Token" => "t" } }, connection_params: -> { { "token" => "p" } }) do |m|
      case m["type"]
      when "connection_init" then [ack, { "type" => "ping" }]
      when "pong" then [event("é"), event(2), complete, event(3)]
      end
    end
    expect(stream(client)).to eq([{ "data" => { "a" => "é" } }, { "data" => { "a" => 2 } }])

    peer = server.value
    expect(peer.env).to include("HTTP_X_TOKEN" => "t", "HTTP_SEC_WEBSOCKET_PROTOCOL" => "graphql-transport-ws")
    operation = { "query" => "subscription S { a }", "operationName" => "S", "variables" => { "x" => 1 } }
    expect(peer.received).to eq([{ "type" => "connection_init", "payload" => { "token" => "p" } },
                                 { "id" => "1", "type" => "subscribe", "payload" => operation },
                                 { "type" => "pong" }, 1000])
  end

  it "takes headers and connection_params as a Hash" do
    client, server = serve(headers: { "X-Token" => "t" }, connection_params: { "token" => "p" }) do |m|
      m["type"] == "connection_init" ? [ack, complete] : []
    end
    expect(stream(client)).to eq([])
    expect(server.value.env).to include("HTTP_X_TOKEN" => "t")
    expect(server.value.received.first).to eq({ "type" => "connection_init", "payload" => { "token" => "p" } })
  end

  it "authenticates with the user and password of the URL, unless headers has something else" do
    [[{}, "Basic #{["me:p@s+s"].pack("m0")}"],
     [{ headers: { "authorization" => "Bearer t" } }, "Bearer t"]].each do |options, expected|
      client, server = serve(host: "me:p%40s+s@localhost", **options) { [ack, complete] }
      stream(client)
      expect(server.value.env.select { |name, _| name.casecmp?("HTTP_AUTHORIZATION") }.values).to eq([expected])
    end
  end

  it "yields the errors of an operation the server rejects" do
    client, = serve do |m|
      m["type"] == "subscribe" ? { "id" => "1", "type" => "error", "payload" => [{ "message" => "no" }] } : ack
    end
    expect(stream(client)).to eq([{ "errors" => [{ "message" => "no" }] }])
  end

  it "raises when the connection ends before the operation completes" do
    client, = serve { :close }
    expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /stream of S: 4403 Forbidden/) { |error|
      expect(error.code).to eq(4403)
    }
    client, = serve { :drop }
    expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /the connection was lost/) { |error|
      expect(error.code).to be_nil
    }
  end

  it "does not wait for a server that has closed the connection to close its socket too" do
    hold = Queue.new
    client, server = serve(hold: hold) { :close }
    expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /4403 Forbidden/)
  ensure
    hold << true
    server.join
  end

  it "names the client to use for a query" do
    expect { described_class.new("ws://example.com").post("{ a }", "UserQuery", {}) }
      .to raise_error(ArgumentError, /only runs subscriptions, send UserQuery with a GraphqlRbs::HTTP/)
  end

  it "raises for a message that is not one of the protocol" do
    ["{oops", "[1]", "{}", { "type" => "next" }, { "type" => "next", "payload" => { "data" => [1] } },
     { "type" => "error" }, { "type" => "error", "payload" => { "message" => "no" } }].each do |message|
      client, = serve { |m| m["type"] == "subscribe" ? message : ack }
      expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /the server sent an invalid message: ./)
    end
    long = ("a".."z").cycle.first(300).join
    client, = serve { |m| m["type"] == "subscribe" ? long : ack }
    expect { stream(client) }.to raise_error("the server sent an invalid message: #{long[0, 200]}")
  end

  it "raises when the server stays silent for longer than the timeout" do
    client, = serve(timeout: 0.1) { nil }
    expect { stream(client) }.to raise_error(GraphqlRbs::StreamInterrupted, /ReadTimeout/)

    silent = TCPServer.new("127.0.0.1", 0)
    client = described_class.new("wss://127.0.0.1:#{silent.addr[1]}/", timeout: 0.1)
    expect { stream(client) }.to raise_error(GraphqlRbs::ConnectionError, /ReadTimeout/)

    allow(Socket).to receive(:tcp) { |_host, _port, connect_timeout:| raise Errno::ETIMEDOUT, "#{connect_timeout} s" }
    expect { stream(client) }.to raise_error(GraphqlRbs::ConnectionError, /0\.1 s/)
  end

  it "raises HTTPError when the server refuses the upgrade" do
    tcp = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      socket = tcp.accept
      socket.gets("\r\n\r\n")
      socket.write("HTTP/1.1 429 Too Many Requests\r\nRetry-After: 60\r\nContent-Length: 0\r\n\r\n")
      socket.close
    end
    expect { stream(described_class.new("ws://127.0.0.1:#{tcp.addr[1]}/", timeout: 5)) }
      .to raise_error(GraphqlRbs::HTTPError) { |e| expect([e.status, e.headers["retry-after"]]).to eq([429, "60"]) }
    thread.join(5)
  end

  it "closes the connection when the caller breaks out" do
    client, server = serve { |m| m["type"] == "subscribe" ? event(1) : ack }
    expect(client.stream("subscription S { a }", "S", {}) { |response| break response }).to eq(event(1)["payload"])
    expect(server.value.received.last).to eq(1000)
  end

  it "accepts only certificates it can verify" do
    key = OpenSSL::PKey::EC.generate("prime256v1")
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=localhost")
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 60
    extensions = OpenSSL::X509::ExtensionFactory.new(certificate, certificate)
    certificate.add_extension(extensions.create_extension("subjectAltName", "DNS:localhost"))
    certificate.sign(key, "SHA256")
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate
    context.key = key

    sockets = []
    allow(Socket).to(receive(:tcp).and_wrap_original { |tcp, *to, **o| tcp.call(*to, **o).tap { sockets << _1 } })
    client, = serve(tls: context) { ack }
    expect { stream(client) }.to raise_error(GraphqlRbs::ConnectionError, /certificate verify failed/)

    Tempfile.create("ca") do |file|
      File.write(file.path, certificate.to_pem)
      store = OpenSSL::X509::Store.new.tap { |s| s.add_file(file.path) }
      stub_const("OpenSSL::SSL::SSLContext::DEFAULT_CERT_STORE", store)
      client, = serve(tls: context) { |m| m["type"] == "subscribe" ? [event(1), complete] : ack }
      expect(stream(client)).to eq([{ "data" => { "a" => 1 } }])

      allow(OpenSSL::SSL::SSLSocket).to(receive(:new).and_wrap_original do |create, *args|
        create.call(*args).tap do |tls|
          full = [:wait_writable] # what a handshake returns while the socket takes nothing more
          allow(tls).to(receive(:connect_nonblock).and_wrap_original { |connect, **o| full.shift || connect.call(**o) })
        end
      end)
      client, = serve(tls: context) { |m| m["type"] == "subscribe" ? [event(2), complete] : ack }
      expect(stream(client)).to eq([{ "data" => { "a" => 2 } }])

      client, = serve(tls: context, host: "127.0.0.1") { ack }
      expect { stream(client) }.to raise_error(GraphqlRbs::ConnectionError, /hostname mismatch/)
      expect(sockets.map(&:closed?)).to eq([true] * 4)
    end
  end

  it "rejects a URL of another scheme" do
    expect { described_class.new("https://example.com/graphql") }.to raise_error(ArgumentError, /not a ws or wss URL/)
  end
end
