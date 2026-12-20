# typed: true
# frozen_string_literal: true

item = {
  "id" => "i1", "class" => "book", "hash" => "abc", "end" => 3, "then" => false, "tags" => %w[a b],
  "matrix" => [[1, 2], nil], "grid" => [[1, nil], nil], "statuses" => ["OPEN"], "dates" => ["2026-01-02"],
  "price" => "1.50", "ratio" => 2, "time" => { "hours" => 4 }, "related" => [[{ "id" => "i2" }, nil]],
  "status" => ["CLOSED"]
}
client = FakeClient.new({ "data" => { "data" => item, "items" => nil } })
result = Shop::Client::ItemQuery.execute(client, id: "i1", with_meta: false, status: GraphqlRbs::NULL, class_: "book")
data = result.data!.data

summary = [data.class_, data.hash_, data.end_, data.then_, data.tags&.join, data.matrix.map { |row| row&.sum },
           data.grid&.first&.first, data.statuses&.map(&:value), data.dates.first&.yday, data.price&.to_s("F"),
           data.meta, data.ratio, data.time&.hours, data.related.to_a.dig(0, 0)&.id,
           data.status&.first == Shop::Client::Types::Status::CLOSED]
expected = ["book", "abc", 3, false, "ab", [3, nil], 1.0, ["OPEN"], 2, "1.5", nil, 2.0, 4, "i2", true]
raise summary.inspect unless summary == expected
raise "ratio is a Float" unless data.ratio.is_a?(Float)
raise "items" unless result.data!.items.nil?
unless client.last_variables == { "id" => "i1", "withMeta" => false, "status" => nil, "class" => "book" }
  raise client.last_variables.inspect
end

begin
  Shop::Client::ItemQuery::Data.from_h({ "data" => item.merge("matrix" => [[1, nil]]), "items" => nil })
  raise "expected a DecodeError"
rescue GraphqlRbs::DecodeError => e
  raise e.path unless e.path == "data.matrix.0.1"
end

begin
  Shop::Client::Types::Status.decode("ARCHIVED")
  raise "expected UnknownEnumValue"
rescue GraphqlRbs::UnknownEnumValue
  nil
end
