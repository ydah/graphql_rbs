# typed: true
# frozen_string_literal: true

data = Api::GetUser.execute(FakeClient.new({}), detail: true, brief: true).data!
user = data.user or raise "user"
user.age + 1
org = data.org or raise "org"
org.owner.name
