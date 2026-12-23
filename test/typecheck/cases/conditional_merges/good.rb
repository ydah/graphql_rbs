# typed: true
# frozen_string_literal: true

require "graphql_rbs/testing"

raise Api::GetUser::OPERATION_NAME unless Api::GetUser::OPERATION_NAME == "getUser"

brief = FakeClient.new({ "data" => { "user" => { "name" => "n" }, "node" => { "__typename" => "User", "id" => "1",
                                                                              "age" => 3 } } })
data = Api::GetUser.execute(brief, detail: false, brief: true).data!
user = data.user
raise user.inspect unless user && [user.name, user.age, user.best] == ["n", nil, nil]

node = data.node
raise node.inspect unless node.is_a?(Api::GetUser::Node::User) && node.age == 3

best = { "name" => "b", "best" => { "age" => 5, "best" => { "id" => "2" } } }
stub = GraphqlRbs::Testing::StubClient.new
stub.stub(Api::GetUser, data: { user: { name: "n", age: 1, best: nil }, org: { id: "o", name: "org", owner: best } })
org = Api::GetUser.execute(stub, detail: true, brief: false).data!.org
raise stub.calls(Api::GetUser).inspect unless stub.calls(Api::GetUser) == [{ "detail" => true, "brief" => false }]
raise "org" unless org

badge = org.owner&.best
summary = [org.id.upcase, org.name.upcase, badge&.age, badge&.best&.id]
raise summary.inspect unless summary == ["O", "ORG", 5, "2"]
