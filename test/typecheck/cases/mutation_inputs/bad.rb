# typed: true
# frozen_string_literal: true

Todo::Types::TaskInput.new(title: nil)
Todo::Types::TaskInput.new(title: "x", priority: "HIGH")
Todo::Types::TaskInput.new(title: "x", due: "2026-01-01")
Todo::Types::TaskInput.new(title: "x", tags: [GraphqlRbs::NULL])
Todo::CreateTask.execute(FakeClient.new({}), input: { "title" => "x" })
Todo::CreateTask.execute(FakeClient.new({}), input: Todo::Types::TaskInput.new(title: "x")).data!.create_task.task
Todo::Types::TaskInput.new(title: "x", files: ["a.txt"])
Todo::Types::AssigneeInput.new(email: GraphqlRbs::NULL)
Todo::Types::Priority.values.fetch(0).upcase
