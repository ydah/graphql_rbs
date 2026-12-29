# frozen_string_literal: true

require "graphql_rbs/codegen"

RSpec.describe GraphqlRbs::Codegen::Parser do
  it "counts characters, whatever the version of graphql-ruby does" do
    text = "# あいう\n\nquery A {\n  a(b: \"う\", c: 1)\n  d\n}\nfragment F on Query { e }\n"
    [described_class.new(text).parse, described_class.parse(text)].each do |document|
      a, d = document.definitions.first.selections
      nodes = [document.definitions.first, a, *a.arguments, d, document.definitions.last]
      expect(nodes.map(&:position)).to eq([[3, 1], [4, 3], [4, 5], [4, 13], [5, 3], [7, 1]])
    end
  end

  it "counts characters up to a syntax error" do
    { "}" => [1, 1], "# あ\n{ a }\n { a(b: \"い\") } }" => [3, 16] }.each do |text, place|
      expect { described_class.new(text).parse }.to raise_error(GraphQL::ParseError) { |e| expect([e.line, e.col]).to eq(place) }
    end
  end

  it "leaves it to the versions that count right" do
    allow(described_class).to receive(:new).and_call_original
    described_class.parse("{ a }")
    right = Gem::Version.new(GraphQL::VERSION) >= Gem::Version.new("2.6.12")
    expect(described_class).to have_received(:new).exactly(right ? 0 : 1).times
  end
end
