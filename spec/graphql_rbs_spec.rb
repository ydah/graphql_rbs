# frozen_string_literal: true

require "json"

RSpec.describe GraphqlRbs do
  let(:color) do
    Class.new(GraphqlRbs::Enum) do
      const_set(:RED, new("RED"))
    end
  end

  let(:input) do
    Class.new(GraphqlRbs::Object) do
      def initialize(name:, note:)
        super()
        @name = name
        @note = note
        freeze
      end

      def to_graphql = GraphqlRbs.variables({ "name" => @name, "note" => @note })
    end
  end

  describe ".variables" do
    it "omits nil, sends NULL as an explicit null, and encodes enums and inputs" do
      variables = described_class.variables(
        { "a" => nil, "b" => GraphqlRbs::NULL, "c" => color::RED,
          "d" => [input.new(name: "x", note: GraphqlRbs::NULL), input.new(name: "y", note: nil)], "e" => [[1, nil]] }
      )
      expect(JSON.generate(variables))
        .to eq('{"b":null,"c":"RED","d":[{"name":"x","note":null},{"name":"y"}],"e":[[1,null]]}')
      expect(GraphqlRbs::NULL.inspect).to eq("GraphqlRbs::NULL")
    end
  end

  describe ".map" do
    it "applies the block to the scalars of nested lists and leaves nil and NULL alone" do
      expect(described_class.map([[1, nil], nil], 2, &:to_s)).to eq([["1", nil], nil])
      expect(described_class.map(GraphqlRbs::NULL, &:to_s)).to be(GraphqlRbs::NULL)
    end
  end

  describe "decoding" do
    def decode(hash, &)
      GraphqlRbs.required(hash, "actor") do |actor|
        GraphqlRbs.required(actor, "owners") do |owners|
          GraphqlRbs.list(owners) { |owner| GraphqlRbs.optional(owner, "at", &) }
        end
      end
    end

    def error(hash, &)
      decode(hash, &)
    rescue GraphqlRbs::DecodeError => e
      e
    end

    it "returns the decoded values, with nil only for nullable fields" do
      owners = [{ "at" => 1 }, {}, { "at" => false }]
      expect(decode({ "actor" => { "owners" => owners } }, &:to_s)).to eq(["1", nil, "false"])
      expect(GraphqlRbs.list([1, false]) { |value| GraphqlRbs.non_null(value) }).to eq([1, false])
    end

    it "raises DecodeError with the response path for a missing non-null value" do
      expect([error({}).path, error({ "actor" => {} }).path]).to eq(["actor", "actor.owners"])
      missing = error({ "actor" => { "owners" => [{}, { "at" => [1, nil] }] } }) do |v|
        GraphqlRbs.list(v) { |e| GraphqlRbs.non_null(e) }
      end
      expect(missing.message).to eq("missing value for non-null field at actor.owners.1.at.1")
    end

    it "raises DecodeError with the path and the cause when a coder rejects a value" do
      invalid = error({ "actor" => { "owners" => [{ "at" => "x" }] } }) do |v|
        GraphqlRbs::Scalars::ISO8601Time.decode(v)
      end
      expect(invalid.message).to match(/\Ainvalid value at actor\.owners\.0\.at: .*"x"/)
      expect(invalid.cause).to be_an(ArgumentError)
    end

    it "raises DecodeError when the response has another shape" do
      expect(error({ "actor" => { "owners" => 1 } }).path).to eq("actor.owners")
      expect(error({ "actor" => { "owners" => [1] } }).path).to eq("actor.owners.0")
    end

    it "keeps the class of unknown type and enum errors and adds the path" do
      hash = { "actor" => { "owners" => [{ "at" => "X" }] } }
      typename = error(hash) { |v| raise GraphqlRbs::UnknownTypename, v.inspect }
      enum = error(hash) { |v| raise GraphqlRbs::UnknownEnumValue, "Role: #{v}" }
      expect([typename.class, typename.message]).to eq([GraphqlRbs::UnknownTypename, 'actor.owners.0.at: "X"'])
      expect([enum.class, enum.message]).to eq([GraphqlRbs::UnknownEnumValue, "actor.owners.0.at: Role: X"])
      expect(GraphqlRbs::UnknownEnumValue.new("Role: X").message).to eq("Role: X")
    end
  end

  describe GraphqlRbs::Enum do
    it "compares by value and marks values unknown at generation time" do
      unknown = color.new("BLUE", unknown: true)
      expect(color::RED).to eq(color.new("RED"))
      expect([color::RED.unknown?, unknown.unknown?, unknown.value]).to eq([false, true, "BLUE"])
      expect(color::RED).to be_frozen
      expect([color::RED.to_graphql, "#{color::RED}"]).to eq(%w[RED RED]) # rubocop:disable Style/RedundantInterpolation
      expect([color::RED.inspect, unknown.inspect]).to match([/ RED>\z/, / BLUE \(unknown\)>\z/])
    end
  end

  describe GraphqlRbs::Object do
    it "is a frozen value object with to_h and pattern matching" do
      a = input.new(name: "x", note: nil)
      expect(a).to be_frozen
      expect(a).to eq(input.new(name: "x", note: nil))
      expect(a).not_to eq(input.new(name: "y", note: nil))
      expect(a.hash).to eq(input.new(name: "x", note: nil).hash)
      expect(a.to_h).to eq({ name: "x", note: nil })
      matched = case a
                in { name: String => name } then name
                end
      expect(matched).to eq("x")
      expect(a.deconstruct_keys(%i[name missing])).to eq({ name: "x" })
      expect(a.deconstruct_keys(nil)).to eq({ name: "x", note: nil })
    end
  end

  it "finds enums and objects in a Hash or a Set by their values, and tells classes apart" do
    [color, input].zip([["RED"], [{ name: "x", note: nil }]]) do |type, (value)|
      build = ->(from, with = value) { with.is_a?(Hash) ? from.new(**with) : from.new(with) }
      other = value.is_a?(Hash) ? { name: "y", note: nil } : "BLUE"
      found = { build.call(type) => 1 }
      expect([found[build.call(type)], found[build.call(type, other)], found[build.call(Class.new(type))]])
        .to eq([1, nil, nil])
      expect([Class.new(type), String].map { |any| build.call(type) == any.allocate }).to eq([false, false])
      expect(build.call(type)).not_to eq(build.call(Class.new(type)))
      expect([build.call(type), build.call(type), build.call(type, other)].uniq.size).to eq(2)
    end
  end

  describe "JSON" do
    let(:object) { input.new(name: color::RED, note: [input.new(name: "x", note: nil)]) }

    it "writes objects and enums as their values" do
      json = '{"name":"RED","note":[{"name":"x","note":null}]}'
      expect([object.to_json, JSON.generate(object), JSON.generate([object])]).to eq([json, json, "[#{json}]"])
    end

    it "gives ActiveSupport the value of an enum" do
      expect(color::RED.as_json({ only: :a })).to eq("RED")
    end
  end

  describe ".pages" do
    let(:page_info) { Struct.new(:has_next_page, :end_cursor) }
    let(:connection) { Struct.new(:page_info) }

    def page(*) = connection.new(page_info.new(*))

    it "loads every page after the cursor of the one before, and only as many as are asked for" do
      pages = { nil => page(true, "a"), "a" => page(true, "b"), "b" => page(false, "c") }
      cursors = []
      all = GraphqlRbs.pages { |after| pages.fetch(after).tap { cursors << after } }
      expect(all.first(1)).to eq([pages[nil]])
      expect(cursors).to eq([nil])
      expect(all.to_a).to eq(pages.values)
      expect(GraphqlRbs.pages { nil }.to_a).to eq([])
    end

    it "does not load the same page forever" do
      expect { GraphqlRbs.pages { page(true, "a") }.to_a }.to raise_error(ArgumentError, /same cursor/)
      expect { GraphqlRbs.pages { page(true, nil) }.to_a }.to raise_error(ArgumentError, /same cursor/)
    end
  end

  describe ".reconnect" do
    let(:waits) { [] }

    before { allow(GraphqlRbs).to receive(:sleep) { |seconds| waits << seconds } }

    it "runs the block again after a connection failed, and tells it why" do
      errors = [GraphqlRbs::StreamInterrupted.new("restart", code: 1012), GraphqlRbs::ConnectionError.new("refused"),
                GraphqlRbs::StreamInterrupted.new("lost"), GraphqlRbs::StreamInterrupted.new("slow", code: 4408),
                GraphqlRbs::HTTPError.new(500, "down"), GraphqlRbs::HTTPError.new(429, "too many")]
      seen = []
      result = GraphqlRbs.reconnect(max_wait: 10) do |error|
        seen << error
        raise errors[seen.size - 1] if seen.size <= errors.size

        "completed"
      end
      expect(result).to eq("completed")
      expect(seen).to eq([nil, *errors])
      expect(waits).to match([1, 2, 4, 8, 10, 10].map { |longest| be_between(longest / 2.0, longest) })
    end

    it "takes a timeout, and the codes that are not of HTTP's kind, for a failure of the moment" do
      errors = [GraphqlRbs::HTTPError.new(408, ""), GraphqlRbs::StreamInterrupted.new("", code: 4399),
                GraphqlRbs::StreamInterrupted.new("", code: 4500)]
      GraphqlRbs.reconnect { (error = errors.shift) && raise(error) }
      expect(waits.size).to eq(3)
    end

    it "waits between half of the time and all of it, and never longer than max_wait" do
      allow(GraphqlRbs).to receive(:rand).and_return(0.0, 1.0, 1.0)
      calls = 0
      GraphqlRbs.reconnect { raise GraphqlRbs::ConnectionError if (calls += 1) < 3 }
      calls = 0
      GraphqlRbs.reconnect(max_wait: 0.5) { raise GraphqlRbs::ConnectionError if (calls += 1) < 2 }
      expect(waits).to eq([0.5, 2.0, 0.5])
    end

    it "raises what would only come again" do
      [GraphqlRbs::StreamInterrupted.new("Forbidden", code: 4403), GraphqlRbs::HTTPError.new(401, ""),
       GraphqlRbs::HTTPError.new(407, ""), GraphqlRbs::HTTPError.new(409, ""), GraphqlRbs::HTTPError.new(499, ""),
       GraphqlRbs::StreamInterrupted.new("", code: 4400), GraphqlRbs::StreamInterrupted.new("", code: 4499),
       GraphqlRbs::ResponseError.new([]), EOFError.new].each do |error|
        expect { GraphqlRbs.reconnect { raise error } }.to raise_error(error)
      end
      expect(waits).to be_empty
    end

    it "waits for a short time again after a connection that lasted" do
      allow(Process).to receive(:clock_gettime).and_return(0, 1, 0, 1, 0, 30, 0, 31, 0)
      calls = 0
      GraphqlRbs.reconnect { raise GraphqlRbs::ConnectionError if (calls += 1) < 5 }
      expect(waits).to match([1, 2, 4, 1].map { |longest| be_between(longest / 2.0, longest) })
    end

    it "ends with break" do
      expect(GraphqlRbs.reconnect { break 1 }).to eq(1)
    end
  end

  describe GraphqlRbs::Error do
    it "builds the list from the response errors" do
      errors = GraphqlRbs::Error.list([{ "message" => "boom", "path" => ["a", 0], "extensions" => { "code" => "X" } }])
      expect(errors.map { |e| [e.message, e.path, e.extensions] }).to eq([["boom", ["a", 0], { "code" => "X" }]])
      expect(GraphqlRbs::Error.list(nil)).to eq([])
    end
  end

  describe GraphqlRbs::Scalars do
    it "decodes and encodes the bundled scalars" do
      time = GraphqlRbs::Scalars::ISO8601Time.decode("2026-01-02T03:04:05Z")
      expect([time.year, GraphqlRbs::Scalars::ISO8601Time.encode(time)]).to eq([2026, "2026-01-02T03:04:05Z"])
      ["2026-01-02T03:04:05.100Z", "2026-01-02T03:04:05.120Z", "2026-01-02T03:04:05.123456+09:00",
       "2026-01-02T03:04:05.000000001Z"].each do |text|
        expect(GraphqlRbs::Scalars::ISO8601Time.encode(GraphqlRbs::Scalars::ISO8601Time.decode(text))).to eq(text)
      end
      date = GraphqlRbs::Scalars::ISO8601Date.decode("2026-01-02")
      expect([date.yday, GraphqlRbs::Scalars::ISO8601Date.encode(date)]).to eq([2, "2026-01-02"])
      expect(GraphqlRbs::Scalars::BigDecimal.encode(GraphqlRbs::Scalars::BigDecimal.decode("1.10"))).to eq("1.1")
      expect(GraphqlRbs::Scalars::Passthrough.decode({ "a" => 1 })).to eq({ "a" => 1 })
      expect(GraphqlRbs::Scalars::Passthrough.encode({ "a" => 1 })).to eq({ "a" => 1 })
    end

    it "decodes times as Time.iso8601 does" do
      random = Random.new(1)
      describe = ->(time) { [time.to_r, time.utc?, time.utc_offset, time.zone, time.iso8601(9)] }
      attempt = lambda do |&block|
        describe.call(block.call)
      rescue ArgumentError
        :invalid
      end
      texts = Array.new(5000) do
        month, day, hour, min, sec = [14, 33, 26, 61, 62].map { |max| random.rand(max).to_s.rjust(2, "0") }
        fraction = ["", ".5", ".123456", ".123456789", ".1234567891", "."].sample(random: random)
        zone = ["Z", "Z", "Z", "+09:00", "-00:00", ""].sample(random: random)
        "#{1950 + random.rand(150)}-#{month}-#{day}T#{hour}:#{min}:#{sec}#{fraction}#{zone}"
      end
      texts.push("", "2026", "2026-01-02", "2026-01-02 03:04:05Z", "2026-01-02T03:04:05Z\n").each do |text|
        actual = attempt.call { GraphqlRbs::Scalars::ISO8601Time.decode(text) }
        expect(actual).to eq(attempt.call { Time.iso8601(text) }), text
      end
    end

    it "loads each coder's library on first use only" do
      script = 'require "graphql_rbs"; a = defined?(::BigDecimal); ' \
               'GraphqlRbs::Scalars::ISO8601Time.decode("2026-01-02T03:04:05Z"); ' \
               "print [a.inspect, Time.now.iso8601.size > 0]"
      out = IO.popen([RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script], &:read)
      expect(out).to eq('["nil", true]')
    end
  end
end
