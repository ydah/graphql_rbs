D = Steep::Diagnostic

target :runtime do
  signature "sig"
  check "lib/graphql_rbs.rb", "lib/graphql_rbs"
  ignore "lib/graphql_rbs/codegen", "lib/graphql_rbs/codegen.rb"
  library "json", "net-http", "uri", "time", "date", "bigdecimal"
  configure_code_diagnostics(D::Ruby.default)
end
