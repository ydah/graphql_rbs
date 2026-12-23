# frozen_string_literal: true

# Rake tasks around the graphql-rbs command. A Rails app gets them from the Railtie.
namespace :graphql_rbs do
  run = lambda do |*args|
    require "graphql_rbs/codegen"
    config = ENV.fetch("CONFIG", "graphql_rbs.yml")
    status = GraphqlRbs::Codegen::CLI.new.run([*args, "-c", config])
    exit status unless status.zero?
  end

  desc "Generate the GraphQL client (CONFIG=graphql_rbs.yml)"
  task(:generate) { run.call("generate") }

  desc "Fail when the generated GraphQL client is out of date (CONFIG=graphql_rbs.yml)"
  task(:check) { run.call("check") }

  namespace :schema do
    desc "Download the schema into the config's schema file (HEADER=\"Name: value\", CONFIG=graphql_rbs.yml)"
    task(:fetch, [:url]) do |_, args|
      run.call("schema", "fetch", *args[:url], *(["-H", ENV["HEADER"]] if ENV["HEADER"]))
    end
  end
end
