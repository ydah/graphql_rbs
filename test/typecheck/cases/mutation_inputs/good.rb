# typed: true
# frozen_string_literal: true

client = FakeClient.new(
  {
    "data" => {
      "createTask" => {
        "task" => { "id" => "t1", "title" => "Ship", "note" => nil, "due" => "2026-12-24T09:00:00Z",
                    "priority" => "URGENT" },
        "errors" => ["none"]
      }
    }
  }
)
file = GraphqlRbs::Upload.new($stdin, filename: "a.txt")
input = Todo::Types::TaskInput.new(
  title: "Ship", note: GraphqlRbs::NULL, due: Time.utc(2026, 12, 24, 9), tags: %w[a b], files: [file],
  priority: Todo::Types::Priority::HIGH, meta: Todo::Types::MetaInput.new(source: "cli"),
  assignee: Todo::Types::AssigneeInput.new(email: "a@example.com"),
  subtasks: [Todo::Types::TaskInput.new(title: "Test")]
)
payload = Todo::CreateTask.execute(client, input:).data!.create_task

sent = {
  "input" => {
    "title" => "Ship", "note" => nil, "due" => "2026-12-24T09:00:00Z", "tags" => %w[a b], "files" => [file],
    "priority" => "HIGH", "meta" => { "source" => "cli" },
    "assignee" => { "email" => "a@example.com" }, "subtasks" => [{ "title" => "Test" }]
  }
}
raise client.last_variables.inspect unless client.last_variables == sent

task = payload&.task
priority = task&.priority
raise "unknown enum value" unless priority&.unknown? && priority.value == "URGENT"
raise "values" unless Todo::Types::Priority.values.map(&:value) == %w[LOW HIGH]
raise "due" unless task&.due == Time.utc(2026, 12, 24, 9)
raise "value equality" unless Todo::Types::MetaInput.new(source: "cli") == input.meta
