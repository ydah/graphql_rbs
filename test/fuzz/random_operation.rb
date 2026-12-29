# frozen_string_literal: true

# A random schema with one valid operation on it, and random values for both directions.
class RandomOperation
  LEAVES = %w[String Int Float Boolean ID Color Pair JSON].freeze
  NAMES = %w[id name fooBar foo_baz class hash other links kind if self client end input data method errors].freeze
  # An input object of graphql-ruby breaks when an argument replaces its own `class`.
  INPUT_NAMES = NAMES - %w[class]
  DEFAULTS = { "Int" => "7", "Int!" => "7", "Color" => "RED", "[Int!]!" => "[1, 2]", "String" => '"d"' }.freeze
  NAMING = GraphqlRbs::Codegen::Naming.new(Struct.new(:namespace, :rbi_out, :scalars).new("Fuzz", nil, {}))

  Argument = Data.define(:type, :default) do
    def to_s = default ? "#{type} = #{default}" : type
  end

  def self.reader(key) = NAMING.method_name(key, "fuzz")

  attr_reader :schema, :document

  def initialize(random)
    @random = random
    @objects = %w[Aa Bb Cc Dd].first(2 + random.rand(3))
    @interfaces = %w[Ix Iy].first(random.rand(3))
    @unions = %w[Uu].first(random.rand(2))
    @implements = @objects.to_h { |object| [object, @interfaces.select { object == "Aa" || chance(0.6) }] }
    @members = @unions.to_h { |union| [union, @objects.sample(1 + random.rand(@objects.size), random:)] }
    @fields = output_fields
    @inputs = input_fields
    flag = Argument.new("Boolean!", nil)
    @variables = { "inc" => flag, "ski" => flag, **arguments_of(NAMES, -1) }
    @schema = definitions.join("\n")
    @document = valid_document
  end

  # Resolves fields and types with random values, instead of the application.
  def executable_schema
    operation = self
    GraphQL::Schema.from_definition(@schema, default_resolve: Class.new do
      define_method(:call) { |_type, field, *| operation.output(field.type) }
      define_method(:resolve_type) { |_type, object, context| context.schema.get_type(object.fetch(:type)) }
      def coerce_input(_type, value, _context) = value
      def coerce_result(_type, value, _context) = value
    end.new)
  end

  def output(type)
    return present_output(type.of_type) if type.non_null?

    present_output(type) unless chance(0.2)
  end

  def present_output(type)
    return Array.new(@random.rand(3)) { output(type.of_type) } if type.list?

    LEAVES.include?(type.graphql_name) ? leaf(type.graphql_name) : { type: pick(possible(type.graphql_name)) }
  end

  # [the keywords for execute, the variables they should send]
  def arguments(namespace) = fill(@variables, 0, namespace) { |name| NAMING.variable_name(name, "fuzz") }

  private

  def chance(probability) # rubocop:disable Naming/PredicateMethod
    @random.rand < probability
  end

  def pick(items) = items.sample(random: @random)

  def wrap(type)
    type = "#{type}!" if chance(0.5)
    return type unless chance(0.25)

    chance(0.5) ? "[#{type}]!" : "[#{type}]"
  end

  def composites = @objects + @interfaces + @unions
  def fields_of(names, count) = names.sample(count, random: @random).to_h { |name| [name, wrap(any_output)] }
  def any_output = chance(0.55) ? pick(LEAVES) : pick(composites)

  def output_fields
    fields = @interfaces.to_h { |name| [name, fields_of(NAMES, 3).transform_keys { |field| "#{field}#{name}" }] }
    @objects.each do |object|
      inherited = @implements[object].map { |interface| fields[interface] }.reduce({}, :merge)
      inherited = inherited.transform_values { |type| narrow(type) }
      fields[object] = fields_of(NAMES, 4).merge(inherited)
    end
    fields.merge("Query" => NAMES.first(4).to_h { |name| [name, wrap(pick(composites))] })
  end

  # An object may promise more than its interface.
  def narrow(type)
    type = "#{type}!" unless type.end_with?("!") || chance(0.6)
    return type if chance(0.5)

    type.sub(/\w+/) { |name| (@interfaces + @unions).include?(name) ? pick(possible(name)) : name }
  end

  # Every field of the @oneOf input is nullable, and id ends the nesting.
  def input_fields
    one = arguments_of(INPUT_NAMES, 1).transform_values { |argument| Argument.new(argument.type.chomp("!"), nil) }
    { "InA" => arguments_of(INPUT_NAMES, 0), "InB" => arguments_of(INPUT_NAMES, 1),
      "One" => one.merge("id" => Argument.new("ID", nil)) }
  end

  # Only a later input may be required inside an input, so that finite values exist.
  def arguments_of(names, level)
    names.sample(2 + @random.rand(4), random: @random).to_h do |name|
      type = argument_type(level)
      [name, Argument.new(type, (DEFAULTS[type] if chance(0.5)))]
    end
  end

  def argument_type(level)
    input = @random.rand(3) if chance(0.4)
    type = input ? %w[InA InB One][input] : pick(LEAVES)
    type = "#{type}!" if chance(0.5) && (input.nil? || input > level)
    return type unless chance(0.3)

    type = "[#{type}]#{"!" if chance(0.5)}"
    chance(0.2) ? "[#{type}]" : type
  end

  def definitions
    block = ->(fields) { "{ #{fields.map { |name, type| "#{name}: #{type}" }.join(" ")} }" }
    echo = @variables.transform_values(&:type).map { |name, type| "#{name}: #{type}" }.join(" ")
    ["enum Color { RED green _x }", "scalar Pair", "scalar JSON",
     *@inputs.map { |name, fields| "input #{name}#{" @oneOf" if name == "One"} #{block.call(fields)}" },
     *@interfaces.map { |name| "interface #{name} #{block.call(@fields[name])}" },
     *@objects.map { |name| "type #{name}#{implements(name)} #{block.call(@fields[name])}" },
     *@members.map { |name, members| "union #{name} = #{members.join(" | ")}" },
     "type Query { echo(#{echo}): String #{block.call(@fields["Query"]).delete_prefix("{")}"]
  end

  def implements(object)
    " implements #{@implements[object].join(" & ")}" if @implements[object].any?
  end

  def possible(type)
    return @objects.select { |object| @implements[object].include?(type) } if @interfaces.include?(type)

    @members[type] || [type]
  end

  def overlapping(types, type) = types.select { |name, on| possible(on || name).intersect?(possible(type)) }

  def valid_document
    schema = GraphQL::Schema.from_definition(@schema)
    100.times do
      text = random_document
      return text if schema.validate(text).empty?
    end
    raise "no valid operation"
  end

  def random_document
    fragments = {}
    texts = Array.new(@random.rand(4)) do |i|
      type = pick(composites)
      "fragment F#{i} on #{type} { #{selections(type, 2, fragments)} }".tap { fragments["F#{i}"] = type }
    end
    echo = @variables.keys.map { |name| "#{name}: $#{name}" }.join(" ")
    ["query Op(#{@variables.map { |name, type| "$#{name}: #{type}" }.join(" ")}) " \
     "{ echo(#{echo}) @include(if: $inc) @skip(if: $ski) #{selections("Query", 3, fragments)} }", *texts].join("\n")
  end

  def directive
    pick([" @include(if: $inc)", " @skip(if: $ski)"]) if chance(0.18)
  end

  def selections(type, depth, fragments)
    chosen = Array.new(1 + @random.rand(4)) { selection(type, depth, fragments) }.compact
    chosen.empty? ? "__typename" : chosen.join(" ")
  end

  def selection(type, depth, fragments)
    case @random.rand
    when 0...0.6 then field(type, depth, fragments)
    when 0.6...0.67 then "__typename#{directive}"
    when 0.67...0.85
      on = pick(overlapping(composites, type)) unless type == "Query"
      "...#{" on #{on}" if on}#{directive} { #{selections(on || type, depth - 1, fragments)} }" if depth.positive?
    else
      name, = pick(overlapping(fragments, type).to_a) if type != "Query"
      "...#{name}#{directive}" if name
    end
  end

  def field(type, depth, fragments)
    name, field_type = pick((@fields[type] || return).to_a)
    base = field_type.delete("[]!")
    # Fields of one type may share an alias.
    label = "al#{field_type.tr("[]!", "lrn")}: " if chance(0.2)
    return "#{label}#{name}#{directive}" if LEAVES.include?(base)

    "#{label}#{name}#{directive} { #{selections(base, depth - 1, fragments)} }" if depth.positive?
  end

  def leaf(type)
    case type
    when "String", "ID" then "é#{@random.rand(100)}"
    when "Int" then @random.rand(100)
    when "Float" then @random.rand(100) / 2.0
    when "Boolean" then chance(0.5)
    when "Color" then pick(%w[RED green _x])
    when "Pair" then "#{@random.rand(9)}:#{@random.rand(9)}"
    when "JSON" then pick([{ "k" => nil, "l" => [nil, 1] }, [1, nil], "s", {}])
    end
  end

  def fill(arguments, depth, namespace)
    given = {}
    sent = {}
    arguments.each do |name, argument|
      ruby, json = value(argument, depth, namespace)
      given[yield(name).to_sym] = ruby unless ruby == :omit
      sent[name] = json unless json == :omit
    end
    [given, sent]
  end

  # nil and a missing keyword both leave the argument out; NULL sends null.
  def value(argument, depth, namespace)
    omitted = [%i[omit omit], [nil, :omit]]
    nullable = !argument.type.end_with?("!")
    return pick([*omitted, [GraphqlRbs::NULL, nil]]) if nullable && (depth > 3 || chance(0.4))
    return pick(omitted) if argument.default && chance(0.4)

    present(argument.type.chomp("!"), depth, namespace)
  end

  def present(type, depth, namespace)
    return present_list(type[1..-2], depth, namespace) if type.start_with?("[")

    return present_one(depth, namespace) if type == "One"

    if @inputs.key?(type)
      given, sent = fill(@inputs[type], depth + 1, namespace) { |name| self.class.reader(name) }
      return [namespace::Types.const_get(type).new(**given), sent]
    end
    json = leaf(type)
    case type
    when "Color" then [namespace::Types::Color.decode(json), json]
    when "Pair" then [PairCoder.decode(json), json]
    else [json, json]
    end
  end

  def present_one(depth, namespace)
    name = depth > 3 ? "id" : pick(@inputs["One"].keys)
    ruby, json = present(@inputs["One"][name].type, depth + 1, namespace)
    [namespace::Types::One.new(self.class.reader(name).to_sym => ruby), { name => json }]
  end

  def present_list(item, depth, namespace)
    items = Array.new(depth > 3 ? 0 : @random.rand(3)) do
      !item.end_with?("!") && chance(0.3) ? [nil, nil] : present(item.chomp("!"), depth + 1, namespace)
    end
    [items.map(&:first), items.map(&:last)]
  end
end
