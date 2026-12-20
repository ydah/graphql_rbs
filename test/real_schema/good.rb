# typed: true
# frozen_string_literal: true

class Cards
  #: (GitHubClient::Fragments::RepositoryCard repo) -> String
  def self.line(repo) = "#{repo.owner.login}/#{repo.name_with_owner} #{repo.primary_language&.name}"
end

repository = { "nameWithOwner" => "ruby/ruby", "owner" => { "__typename" => "Organization", "login" => "ruby",
                                                            "url" => "https://github.com/ruby" },
               "description" => nil, "primaryLanguage" => { "name" => "Ruby" } }
client = FakeClient.new(
  {
    "data" => {
      "search" => {
        "issueCount" => 2,
        "nodes" => [
          { "__typename" => "Issue", "number" => 1, "title" => "Bug", "repository" => repository },
          { "__typename" => "PullRequest", "number" => 2, "title" => "Fix", "isDraft" => false,
            "mergedAt" => "2026-12-01T00:00:00Z" },
          { "__typename" => "Discussion" }
        ]
      }
    }
  }
)
search = GitHubClient::Search.execute(client, query: "is:open", first: 3).data!.search
lines = search.nodes.to_a.map do |node|
  case node
  when GitHubClient::Search::Search::Nodes::Issue then "##{node.number} #{Cards.line(node.repository)}"
  when GitHubClient::Search::Search::Nodes::PullRequest then "##{node.number} merged=#{node.merged_at&.year}"
  else "other"
  end
end
raise lines.inspect unless lines == ["#1 ruby/ruby/ruby Ruby", "#2 merged=2026", "other"]

star = FakeClient.new({ "data" => { "addStar" => nil } })
GitHubClient::AddStar.execute(star, input: GitHubClient::Types::AddStarInput.new(starrable_id: "R_1"))
raise star.last_variables.inspect unless star.last_variables == { "input" => { "starrableId" => "R_1" } }
