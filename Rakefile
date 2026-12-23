# frozen_string_literal: true

require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

require "rubocop/rake_task"

RuboCop::RakeTask.new

task default: %i[spec rubocop]

desc "Type-check generated code with Steep and Sorbet"
task :typecheck do
  ruby "test/typecheck/run.rb"
end

desc "Check generated clients for random schemas against graphql-ruby (SEEDS=1..200)"
task :fuzz do
  ruby "-W0", "-Ilib", "test/fuzz/run.rb"
end

desc "Generate and type-check operations against GitHub's public schema (downloads it)"
task :real_schema do
  ruby "-Ilib", "test/real_schema/run.rb"
end
