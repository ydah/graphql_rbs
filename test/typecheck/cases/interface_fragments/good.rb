# typed: true
# frozen_string_literal: true

class Profile
  #: (GitHubClient::Fragments::UserSummary user) -> String
  def self.describe(user)
    friend = user.best_friend
    "#{user.name} @#{user.login}#{" + #{friend.name} (#{friend.login})" if friend}"
  end

  #: (GitHubClient::Fragments::NamedThing named) -> String
  def self.name_of(named) = named.name || "?"

  #: (GitHubClient::AccountsQuery::Accounts::User::Admin admin) -> String
  def self.admin(admin) = "#{admin.login}/#{admin.best_friend&.login}"

  #: (GitHubClient::AccountsQuery::Accounts::User::Recent::Repo node) -> String
  def self.title(node) = node.title
end

user = { "__typename" => "User", "id" => "u1", "login" => "matz", "name" => "Matz", "handle" => "matz",
         "bestFriend" => { "id" => "u2", "login" => "ko1", "name" => "Koichi" } }
client = FakeClient.new(
  {
    "data" => {
      "node" => user,
      "nodes" => [{ "__typename" => "Repo", "id" => "r1", "title" => "ruby", "owner" => { "name" => "Ruby" } },
                  nil, { "__typename" => "User", "id" => "u1" }],
      "me" => user.except("__typename", "handle")
    }
  }
)
data = GitHubClient::NodeQuery.execute(client, id: "u1", ids: %w[r1 x u1]).data!

node = data.node
described =
  case node
  when GitHubClient::NodeQuery::Node::User then "#{Profile.describe(node)} handle=#{node.handle}"
  when GitHubClient::NodeQuery::Node::Org then "org #{node.org_name} #{node.members.map(&:login).join(",")}"
  when GitHubClient::NodeQuery::Node::Other then "other #{node.id}"
  else "none"
  end
raise described unless described == "Matz @matz + Koichi (ko1) handle=matz"

titles = data.nodes.map do |n|
  case n
  when GitHubClient::NodeQuery::Nodes::Repo then "#{n.title} by #{Profile.name_of(n.owner)}"
  when GitHubClient::NodeQuery::Nodes::Other then n.id
  end
end
raise titles.inspect unless titles == ["ruby by Ruby", nil, "u1"]

me = data.me
raise "me" unless Profile.describe(me) == "Matz @matz + Koichi (ko1)" && me.best_friend&.login == "ko1"
raise "pattern" unless me in { login: "matz", best_friend: { name: "Koichi" } }
raise "variables" unless client.last_variables == { "id" => "u1", "ids" => %w[r1 x u1] }

account = { "admin" => { "login" => "matz", "bestFriend" => { "login" => "ko1" } },
            "recent" => [{ "__typename" => "Repo", "id" => "r1", "title" => "ruby" }] }
accounts = GitHubClient::AccountsQuery::Data.from_h(
  { "accounts" => [account.merge("__typename" => "Org", "members" => [{ "login" => "a" }]),
                   account.merge("__typename" => "User", "login" => "b")] }
).accounts
titles = accounts.flat_map do |found|
  raise "admin" unless Profile.admin(found.admin) == "matz/ko1"

  found.recent.map { |node| node.is_a?(GitHubClient::AccountsQuery::Accounts::User::Recent::Repo) ? Profile.title(node) : "?" }
end
raise "titles" unless titles == %w[ruby ruby]

held = { "id" => "1", "name" => "n", "login" => "l" }
held = GitHubClient::DeskQuery::Data.from_h({ "desk" => { "held" => held } }).desk.held
raise "held" unless held && [held.id, held.name, held.login].join == "1nl"

top = GitHubClient::RackQuery::Data.from_h({ "rack" => { "top" => { "name" => "n", "login" => "l" } } }).rack.top
raise "top" unless top && [top.name, top.login, top.id].inspect == '["n", "l", nil]'
