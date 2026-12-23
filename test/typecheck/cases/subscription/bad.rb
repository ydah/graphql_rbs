# typed: true
# frozen_string_literal: true

Blog::PostUpdated.subscribe(FakeClient.new({}), id: 1) { |result| result.data }
Blog::PostUpdated.subscribe(FakeClient.new({}), id: "1") { |result| result.data!.post }
