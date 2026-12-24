D = Steep::Diagnostic

target :runtime do
  signature "sig", "test/typecheck/support/websocket_driver.rbs"
  check "lib/graphql_rbs.rb", "lib/graphql_rbs"
  ignore "lib/graphql_rbs/codegen", "lib/graphql_rbs/codegen.rb"
  library "json", "net-http", "openssl", "socket", "uri", "time", "date", "bigdecimal"
  configure_code_diagnostics(D::Ruby.default)
end
