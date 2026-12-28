# frozen_string_literal: true

require "graphql_rbs/testing"

RSpec.describe GraphqlRbs::Testing::StubClient do
  let(:operation) do
    data_class = Class.new do
      def self.from_h(hash) = GraphqlRbs.fetch(hash, "name")
    end
    Module.new do
      const_set(:DOCUMENT, "query getUser { name }")
      const_set(:Data, data_class)
    end
  end
  let(:client) { described_class.new }

  def post(variables = {}) = client.post(operation::DOCUMENT, "getUser", variables)

  it "answers with the last registered response and records the variables" do
    client.stub(operation, data: { name: "a" })
    client.stub(operation, data: { name: "b" }, errors: [{ message: "partial" }], extensions: { cost: 1 })
    expect(client.calls(operation)).to eq([])
    expect(post({ "id" => "1" })).to eq({ "data" => { "name" => "b" }, "errors" => [{ "message" => "partial" }],
                                          "extensions" => { "cost" => 1 } })
    post({ "id" => "2" })
    expect(client.calls(operation)).to eq([{ "id" => "1" }, { "id" => "2" }])
  end

  it "answers each call with what a block makes of its variables" do
    client.stub(operation) { |variables| variables["id"] == "1" ? { data: { name: "a" } } : { data: { nom: "b" } } }
    expect(post({ "id" => "1" })).to eq({ "data" => { "name" => "a" } })
    expect { post({ "id" => "2" }) }.to raise_error(GraphqlRbs::DecodeError, /at name/)
    expect(client.calls(operation).size).to eq(2)
    client.stub(operation) { raise GraphqlRbs::ConnectionError }
    expect { post }.to raise_error(GraphqlRbs::ConnectionError)
  end

  it "yields the registered events of a subscription in order" do
    client.stub_events(operation, { data: { name: "a" } }, { errors: [{ message: "late" }] })
    events = []
    client.stream(operation::DOCUMENT, "getUser", { "id" => "1" }) { |response| events << response }
    expect(events).to eq([{ "data" => { "name" => "a" } }, { "errors" => [{ "message" => "late" }] }])
    expect(client.calls(operation)).to eq([{ "id" => "1" }])
    expect { client.stub_events(operation, { data: {} }) }.to raise_error(GraphqlRbs::DecodeError)
  end

  it "interrupts a subscription where an error is among its events, and asks a block for every subscription" do
    lost = GraphqlRbs::StreamInterrupted.new("lost", code: 1012)
    runs = [[{ data: { name: "a" } }, lost], [{ data: { name: "b" } }]]
    client.stub_events(operation) { |variables| variables == { "id" => "1" } ? runs.shift : [{ data: {} }] }
    names = []
    stream = lambda do |id|
      client.stream(operation::DOCUMENT, "getUser", { "id" => id }) { |response| names << response["data"]["name"] }
    end
    expect { stream.call("1") }.to raise_error(lost)
    stream.call("1")
    expect(names).to eq(%w[a b])
    expect { stream.call("2") }.to raise_error(GraphqlRbs::DecodeError)
    client.stub_events(operation, lost)
    expect { post }.to raise_error(lost)
  end

  it "rejects data and errors the operation cannot decode, and calls that have no response" do
    expect { client.stub(operation, data: { nom: "a" }) }.to raise_error(GraphqlRbs::DecodeError, /at name/)
    expect { client.stub(operation, errors: [{ path: ["name"] }]) }.to raise_error(KeyError, /message/)
    expect { post }.to raise_error(ArgumentError, "no response is stubbed for getUser")
  end
end
