# typed: true
# frozen_string_literal: true

data = GitHubClient::NodeQuery.execute(FakeClient.new({}), id: "1", ids: []).data!
data.node.id
node = data.node
node.handle if node.is_a?(GitHubClient::NodeQuery::Node::Other)
node.members if node.is_a?(GitHubClient::NodeQuery::Node::User)
data.me.best_friend.name
data.me.best_friend&.title
GitHubClient::NodeQuery.execute(FakeClient.new({}), id: "1")
account = GitHubClient::AccountsQuery.execute(FakeClient.new({})).data!.accounts.fetch(0)
account.admin.name
