# frozen_string_literal: true

# What Bundler.require loads. It adds the Rake tasks to a Rails app and leaves the generator unloaded until one runs.
require "graphql_rbs/codegen/railtie" if defined?(Rails::Railtie)
