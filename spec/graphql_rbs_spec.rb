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
    end
  end

  describe ".map" do
    it "applies the block through lists and leaves nil and NULL alone" do
      expect(described_class.map([1, [2, nil]], &:to_s)).to eq(["1", ["2", nil]])
      expect(described_class.map(GraphqlRbs::NULL, &:to_s)).to be(GraphqlRbs::NULL)
    end
  end

  describe ".fetch" do
    it "raises DecodeError with the response path for a missing non-null field" do
      expect { described_class.fetch({ "name" => nil }, "name", "actor.owner") }
        .to raise_error(GraphqlRbs::DecodeError, /actor\.owner\.name/) { |e| expect(e.path).to eq("actor.owner.name") }
      expect(described_class.fetch({ "name" => false }, "name", "")).to be(false)
    end
  end

  describe GraphqlRbs::Enum do
    it "compares by value and marks values unknown at generation time" do
      unknown = color.new("BLUE", unknown: true)
      expect(color::RED).to eq(color.new("RED"))
      expect([color::RED.unknown?, unknown.unknown?, unknown.value]).to eq([false, true, "BLUE"])
      expect(color::RED).to be_frozen
      expect(color::RED.to_graphql).to eq("RED")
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
      expect(GraphqlRbs::Scalars::ISO8601Date.decode("2026-01-02").yday).to eq(2)
      expect(GraphqlRbs::Scalars::BigDecimal.encode(GraphqlRbs::Scalars::BigDecimal.decode("1.10"))).to eq("1.1")
      expect(GraphqlRbs::Scalars::Passthrough.decode({ "a" => 1 })).to eq({ "a" => 1 })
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
