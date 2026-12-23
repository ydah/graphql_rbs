# typed: true
# frozen_string_literal: true

client = FakeClient.new({ "data" => { "postUpdated" => { "post" => { "title" => "Hello" } } } })
titles = [] #: Array[String]
Blog::PostUpdated.subscribe(client, id: "1") do |result|
  titles << result.data!.post_updated.post.title
end

raise titles.inspect unless titles == ["Hello"]
raise client.last_variables.inspect unless client.last_variables == { "id" => "1" }
