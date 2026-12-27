# frozen_string_literal: true

require_relative "lib/graphql_rbs/version"

Gem::Specification.new do |spec|
  spec.name = "graphql_rbs-codegen"
  spec.version = GraphqlRbs::VERSION
  spec.authors = ["Yudai Takada"]
  spec.email = ["t.yudai92@gmail.com"]

  spec.summary = "Generate Steep- and Sorbet-checkable Ruby GraphQL clients from .graphql operations"
  spec.description = "Reads a GraphQL schema and .graphql operations and generates Ruby classes " \
                     "with Sorbet RBS comments plus .rbs signatures for Steep."
  spec.homepage = "https://github.com/ydah/graphql_rbs"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/master/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/graphql_rbs-codegen.rb", "lib/graphql_rbs/codegen.rb", "lib/graphql_rbs/codegen/**/*.rb",
                   "exe/graphql-rbs", "LICENSE.txt"]
  spec.bindir = "exe"
  spec.executables = ["graphql-rbs"]
  spec.require_paths = ["lib"]

  spec.add_dependency "graphql", ">= 2.5.3", "< 3" # older ones accept selections that cannot merge
  spec.add_dependency "graphql_rbs", "= #{GraphqlRbs::VERSION}"
  spec.add_dependency "prism", ">= 1.6" # not part of Ruby since 4.1
  spec.add_dependency "rbs", "~> 4.0"
end
