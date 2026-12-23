# typed: true
# frozen_string_literal: true

class FakeClient < GraphqlRbs::Client
  #: Hash[String, untyped]?
  attr_reader :last_variables

  #: (Hash[String, untyped] response) -> void
  def initialize(response)
    super()
    @response = response
    @last_variables = nil #: Hash[String, untyped]?
  end

  #: (String _document, String _operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
  def post(_document, _operation_name, variables)
    @last_variables = variables
    @response
  end

  #: (
  #|   String _document, String _operation_name, Hash[String, untyped] variables
  #| ) { (Hash[String, untyped]) -> void } -> void
  def stream(_document, _operation_name, variables, &block)
    @last_variables = variables
    block.call(@response)
  end
end
