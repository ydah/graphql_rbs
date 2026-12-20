# typed: true
# frozen_string_literal: true

data = Shop::Client::ItemQuery.execute(FakeClient.new({}), id: "1", with_meta: true).data!.data
data.tags.size
data.matrix.first.first
data.dates.first.upcase
data.hash_ + 1
Shop::Client::ItemQuery.execute(FakeClient.new({}), id: "1", with_meta: true, status: "OPEN")
Shop::Client::ItemQuery.execute(FakeClient.new({}), id: "1", with_meta: nil)
