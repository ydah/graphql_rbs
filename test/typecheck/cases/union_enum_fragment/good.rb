# typed: true
# frozen_string_literal: true

class Greeter
  #: (GitHubClient::Fragments::UserFields user) -> String
  def self.display_name(user) = "#{user.name} (#{user.id})"
end

client = FakeClient.new(
  {
    "data" => {
      "actor" => { "__typename" => "User", "id" => "1", "name" => "matz", "role" => "ADMIN",
                   "joinedAt" => "2026-01-01T00:00:00Z" }
    }
  }
)
result = GitHubClient::ActorQuery.execute(client, id: "1")
actor = result.data!.actor
summary =
  case actor
  when GitHubClient::ActorQuery::Actor::User
    "user #{Greeter.display_name(actor)} admin=#{actor.role == GitHubClient::Types::Role::ADMIN} " \
    "joined=#{actor.joined_at&.year}"
  when GitHubClient::ActorQuery::Actor::Bot
    "bot owned by #{actor.owner&.name}"
  when nil
    "not found"
  end
raise "summary: #{summary}" unless summary == "user matz (1) admin=true joined=2026"
raise "variables" unless client.last_variables == { "id" => "1" }

names = client.batch(%w[1 2]) { |batch, id| GitHubClient::ActorQuery.execute(batch, id: id).data!.actor }
              .map { |found| found.is_a?(GitHubClient::ActorQuery::Actor::User) ? found.name.upcase : "?" }
raise "batch" unless names == %w[MATZ MATZ]

bot = GitHubClient::ActorQuery::Data.from_h(
  { "actor" => { "__typename" => "Bot", "id" => "2", "name" => "ci", "owner" => { "id" => "1", "name" => "matz" } } }
).actor
owner = bot.is_a?(GitHubClient::ActorQuery::Actor::Bot) ? bot.owner : nil
raise "owner" unless owner && Greeter.display_name(owner) == "matz (1)"

begin
  GitHubClient::ActorQuery::Data.from_h({ "actor" => { "__typename" => "Ghost" } })
  raise "expected UnknownTypename"
rescue GraphqlRbs::UnknownTypename => e
  raise e.message unless e.message == 'actor: "Ghost"'
end
