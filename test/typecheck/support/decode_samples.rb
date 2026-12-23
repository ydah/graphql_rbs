# frozen_string_literal: true

# Decodes the data GraphqlRbs::Testing.data builds for every registered operation: once with no overrides, and once per
# type of each union with every nullable object present and one element in every list.
module DecodeSamples
  module_function

  # Overrides that reach every part of the shape; pick chooses the type of each union by its number.
  def everything(shape, pick)
    return shape.transform_values { |inner| everything(inner, pick) } if shape.is_a?(Hash)

    kind, inner = shape
    case kind
    when :null then everything(inner, pick)
    when :list then [everything(inner, pick)]
    when :union
      name, fields = inner.to_a[pick % inner.size]
      { "__typename" => name, **everything(fields, pick) }
    else inner
    end
  end

  def run
    shapes = GraphqlRbs::Testing.instance_variable_get(:@shapes)
    raise "no operations" if shapes.empty?

    shapes.each do |name, shape|
      operation = Object.const_get(name)
      overrides = [{}] + Array.new(4) { |pick| everything(shape, pick) }
      overrides.each { |given| operation::Data.from_h(GraphqlRbs::Testing.data(operation, given)) }
    end
  end
end

DecodeSamples.run
