# typed: strict
# frozen_string_literal: true

module GraphqlRbs
  # Transport boundary used by generated operations. Subclass it to send requests any way you like.
  class Client
    #: (String document, String operation_name, Hash[String, untyped] variables) -> Hash[String, untyped]
    def post(document, operation_name, variables)
      raise NotImplementedError, "#{self.class}#post"
    end
  end
end
