# typed: true
# frozen_string_literal: true

actor = GitHubClient::ActorQuery.execute(FakeClient.new({}), id: "1").data!.actor
actor.name
GitHubClient::ActorQuery.execute(FakeClient.new({}), id: 1)
if actor.is_a?(GitHubClient::ActorQuery::Actor::User)
  actor.role.upcase
  actor.owner
end
actors = FakeClient.new({}).batch([1]) { |batch, id| GitHubClient::ActorQuery.execute(batch, id: id).data! }
actors.fetch(0).actors
