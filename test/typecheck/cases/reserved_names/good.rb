# typed: true
# frozen_string_literal: true

item = { "id" => "1", "name" => "n", "size" => 2, "seen" => %w[String now _old],
         "open" => true, "format" => "f" }
client = FakeClient.new({ "data" => { "item" => item } })
filter = Api::Types::Float_.new(array: [Api::Types::Date_::String_], string: "s")
item = Api::String_.execute(client, filter: filter).data!.item
raise "item" unless item

summary = [item.name.upcase, item.size&.succ, item.seen.map { |date| date.value.size }, item.open, item.format&.upcase]
raise summary.inspect unless summary == ["N", 3, [6, 3, 4], true, "F"]
raise client.last_variables.inspect unless client.last_variables == { "filter" => { "array" => ["String"],
                                                                                    "string" => "s" } }
