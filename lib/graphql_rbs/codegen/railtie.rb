# frozen_string_literal: true

module GraphqlRbs
  module Codegen
    class Railtie < Rails::Railtie
      rake_tasks { require "graphql_rbs/codegen/tasks" }
    end
  end
end
