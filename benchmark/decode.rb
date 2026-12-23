# frozen_string_literal: true

# Times turning a 100-issue response into generated objects, next to the JSON.parse every response needs first.
# Pass the lib directories of other checkouts to compare them with this one:
#
#   git worktree add tmp/before HEAD~1
#   bundle exec ruby benchmark/decode.rb tmp/before/lib lib
#
# Every round runs each lib once in a fresh process, so machine load and warmup favor none of them. The numbers are CPU
# time, and each process checks the decoded values before it reports.
require "json"
require "open3"
require "rbconfig"

ROUNDS = Integer(ENV.fetch("ROUNDS", 7))
SECONDS = Float(ENV.fetch("SECONDS", 1))

SCHEMA = <<~GRAPHQL
  scalar DateTime
  enum State { OPEN CLOSED }
  interface Actor { login: String! }
  type User implements Actor { login: String! name: String }
  type Bot implements Actor { login: String! }
  type Label { id: ID! name: String! }
  type Issue {
    id: ID! number: Int! title: String! state: State! createdAt: DateTime! closedAt: DateTime
    author: Actor labels: [Label!]! assignees: [User]
  }
  type Query { issues: [Issue!]! }
GRAPHQL
OPERATION = <<~GRAPHQL
  query Issues {
    issues {
      id number title state createdAt closedAt
      author { login ... on User { name } }
      labels { id name }
      assignees { login name }
    }
  }
GRAPHQL

def response
  issues = Array.new(100) do |i|
    author = i.even? ? { "__typename" => "User", "name" => "Name #{i}" } : { "__typename" => "Bot" }
    { "id" => "I#{i}", "number" => i, "title" => "Issue #{i}", "state" => "OPEN",
      "createdAt" => "2026-01-02T03:04:05Z", "closedAt" => nil, "author" => author.merge("login" => "u#{i}"),
      "labels" => Array.new(5) { |l| { "id" => "L#{l}", "name" => "label #{l}" } },
      "assignees" => Array.new(3) { |a| { "login" => "a#{a}", "name" => nil } } }
  end
  JSON.generate({ "data" => { "issues" => issues } })
end

def load_generated
  require "graphql_rbs/codegen"
  require "tmpdir"
  Dir.mktmpdir do |dir|
    File.write(File.join(dir, "schema.graphql"), SCHEMA)
    File.write(File.join(dir, "issues.graphql"), OPERATION)
    config = { "schema" => "schema.graphql", "documents" => ["issues.graphql"], "namespace" => "Bench",
               "output" => { "ruby" => "rb", "rbs" => "rbs" },
               "scalars" => { "DateTime" => { "coder" => "GraphqlRbs::Scalars::ISO8601Time", "type" => "Time" } } }
    File.write(File.join(dir, "graphql_rbs.yml"), config.to_yaml)
    config = GraphqlRbs::Codegen::Config.load(File.join(dir, "graphql_rbs.yml"))
    GraphqlRbs::Codegen::Writer.new(config).write(GraphqlRbs::Codegen.generate(config))
    require File.join(dir, "rb/index")
  end
end

def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)

# Returns microseconds of CPU and allocated objects per call.
def measure(&)
  50.times(&)
  count = 0
  objects = GC.stat(:total_allocated_objects)
  started = cpu
  while cpu - started < SECONDS
    20.times(&)
    count += 20
  end
  [(cpu - started) * 1_000_000 / count, (GC.stat(:total_allocated_objects) - objects) / count]
end

def child
  load_generated
  body = response
  data = JSON.parse(body)["data"]
  issue = Bench::Issues::Data.from_h(data).issues.fetch(99)
  ok = [issue.author.login, issue.labels.size, issue.assignees.last.login, issue.created_at.year]
  raise ok.inspect unless ok == ["u99", 5, "a2", 2026]

  puts JSON.generate({ "JSON.parse" => measure { JSON.parse(body) },
                       "from_h" => measure { Bench::Issues::Data.from_h(data) },
                       "case/in" => measure { issue in { number: Integer, state: Bench::Types::State } } })
end

def median(values) = values.sort[values.size / 2]

def run(lib)
  out, status = Open3.capture2(RbConfig.ruby, "-W0", *ENV.fetch("RUBYFLAGS", "").split, "-I", lib, __FILE__, "--child")
  abort "#{lib} failed" unless status.success?
  JSON.parse(out)
end

def main(libs)
  rounds = Array.new(ROUNDS) { libs.to_h { |lib| [lib, run(lib)] } }
  puts "Ruby #{RUBY_VERSION} #{ENV.fetch("RUBYFLAGS", "")}, #{ROUNDS} rounds"
  puts "| lib | step | median us | min us | max us | objects |", "|---|---|---:|---:|---:|---:|"
  libs.product(rounds.first.fetch(libs.first).keys).each do |lib, step|
    us = rounds.map { |round| round.dig(lib, step, 0) }
    puts "| #{lib} | #{step} | #{[median(us), *us.minmax].map { |v| v.round(2) }.join(" | ")} " \
         "| #{rounds.first.dig(lib, step, 1)} |"
  end
end

if ARGV == ["--child"]
  child
else
  main(ARGV.empty? ? ["lib"] : ARGV)
end
