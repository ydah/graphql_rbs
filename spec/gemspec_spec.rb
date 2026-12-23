# frozen_string_literal: true

RSpec.describe "gemspecs" do
  root = File.expand_path("..", __dir__)
  runtime = Gem::Specification.load(File.join(root, "graphql_rbs.gemspec"))
  codegen = Gem::Specification.load(File.join(root, "graphql_rbs-codegen.gemspec"))

  it "ships disjoint file sets" do
    expect(runtime.files & codegen.files).to be_empty
    expect(codegen.files).to include("exe/graphql-rbs", "lib/graphql_rbs/codegen.rb")
    expect(runtime.files).to include("lib/graphql_rbs.rb", "lib/graphql_rbs/testing.rb", "sig/graphql_rbs.rbs",
                                     "sig/manifest.yaml", "rbi/graphql_rbs.rbi")
  end

  it "keeps the runtime free of dependencies and pins codegen to the same runtime version" do
    expect(runtime.runtime_dependencies).to be_empty
    expect(codegen.runtime_dependencies.find { |d| d.name == "graphql_rbs" }.requirement.to_s)
      .to eq("= #{runtime.version}")
  end
end
